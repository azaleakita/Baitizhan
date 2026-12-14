using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace AIExamSlash.Services;

public static class AiService
{
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(180) };

    public sealed record ChatMessage(
        [property: JsonPropertyName("role")] string Role,
        [property: JsonPropertyName("content")] string Content);

    private sealed class ChatRequest
    {
        [JsonPropertyName("model")] public string Model { get; set; } = "";
        [JsonPropertyName("temperature")] public double Temperature { get; set; } = 0.4;
        [JsonPropertyName("max_tokens")] public int? MaxTokens { get; set; }
        [JsonPropertyName("stream")] public bool Stream { get; set; }
        [JsonPropertyName("messages")] public List<ChatMessage> Messages { get; set; } = new();
    }

    private sealed class ChatResponse
    {
        [JsonPropertyName("choices")] public List<Choice>? Choices { get; set; }
        public sealed class Choice
        {
            [JsonPropertyName("message")] public Msg? Message { get; set; }
            public sealed class Msg
            {
                [JsonPropertyName("content")] public string? Content { get; set; }
                [JsonPropertyName("reasoning_content")] public string? ReasoningContent { get; set; }
            }
        }
    }

    private sealed class StreamChunk
    {
        [JsonPropertyName("choices")] public List<Choice>? Choices { get; set; }
        public sealed class Choice
        {
            [JsonPropertyName("delta")] public DeltaMsg? Delta { get; set; }
            public sealed class DeltaMsg
            {
                [JsonPropertyName("content")] public string? Content { get; set; }
                [JsonPropertyName("reasoning_content")] public string? ReasoningContent { get; set; }
            }
        }
    }

    public static string NormalizeEndpoint(string raw)
    {
        var trimmed = (raw ?? "").Trim().TrimEnd('/');
        if (string.IsNullOrEmpty(trimmed)) return "";
        if (!trimmed.EndsWith("/chat/completions", StringComparison.OrdinalIgnoreCase) &&
            !trimmed.EndsWith("/completions", StringComparison.OrdinalIgnoreCase))
        {
            trimmed += "/chat/completions";
        }
        return trimmed;
    }

    private static HttpRequestMessage BuildRequest(
        string endpoint,
        string apiKey,
        string model,
        List<ChatMessage> messages,
        double temperature,
        int? maxTokens,
        bool stream)
    {
        if (!Uri.TryCreate(endpoint, UriKind.Absolute, out var uri))
            throw new InvalidOperationException("无效的 API 地址");

        var req = new HttpRequestMessage(HttpMethod.Post, uri);
        if (stream) req.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("text/event-stream"));
        if (!string.IsNullOrWhiteSpace(apiKey))
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey.Trim());

        var payload = new ChatRequest
        {
            Model = model.Trim(),
            Temperature = temperature,
            MaxTokens = maxTokens,
            Stream = stream,
            Messages = messages
        };
        var json = JsonSerializer.Serialize(payload, new JsonSerializerOptions
        {
            DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull
        });
        req.Content = new StringContent(json, Encoding.UTF8, "application/json");
        return req;
    }

    public static async Task<string> SendAsync(
        string urlString,
        string apiKey,
        string model,
        string systemPrompt,
        string userPrompt,
        double temperature = 0.4,
        int? maxTokens = 1200,
        CancellationToken ct = default)
    {
        var endpoint = NormalizeEndpoint(urlString);
        var msgs = new List<ChatMessage>();
        if (!string.IsNullOrWhiteSpace(systemPrompt)) msgs.Add(new("system", systemPrompt));
        msgs.Add(new("user", userPrompt));

        using var req = BuildRequest(endpoint, apiKey, model, msgs, temperature, maxTokens, stream: false);
        using var resp = await Http.SendAsync(req, ct);
        var body = await resp.Content.ReadAsStringAsync(ct);
        if (!resp.IsSuccessStatusCode)
        {
            var preview = body.Length > 240 ? body[..240] : body;
            throw new InvalidOperationException($"HTTP {(int)resp.StatusCode} ({endpoint}): {preview}");
        }

        var decoded = JsonSerializer.Deserialize<ChatResponse>(body);
        var msg = decoded?.Choices?.FirstOrDefault()?.Message;
        var text = !string.IsNullOrEmpty(msg?.Content) ? msg!.Content! : (msg?.ReasoningContent ?? "");
        if (string.IsNullOrEmpty(text))
            throw new InvalidOperationException("返回数据中未包含回答内容");
        return text;
    }

    public static async Task<string> StreamChatAsync(
        string urlString,
        string apiKey,
        string model,
        List<ChatMessage> messages,
        Action<string> onChunk,
        int? maxTokens = 1800,
        CancellationToken ct = default)
    {
        var endpoint = NormalizeEndpoint(urlString);
        using var req = BuildRequest(endpoint, apiKey, model, messages, 0.4, maxTokens, stream: true);
        using var resp = await Http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct);

        if (!resp.IsSuccessStatusCode)
        {
            var errBody = await resp.Content.ReadAsStringAsync(ct);
            var preview = errBody.Length > 240 ? errBody[..240] : errBody;
            throw new InvalidOperationException($"HTTP {(int)resp.StatusCode} ({endpoint}): {preview}");
        }

        await using var stream = await resp.Content.ReadAsStreamAsync(ct);
        using var reader = new StreamReader(stream, Encoding.UTF8);

        var full = new StringBuilder();
        var rawFallback = new StringBuilder();

        while (!reader.EndOfStream && !ct.IsCancellationRequested)
        {
            var line = await reader.ReadLineAsync(ct);
            if (line is null) break;
            var trimmed = line.Trim();
            if (trimmed.Length == 0) continue;

            if (trimmed.StartsWith("data:", StringComparison.OrdinalIgnoreCase))
            {
                var payload = trimmed[5..].Trim();
                if (payload == "[DONE]") break;
                try
                {
                    var chunk = JsonSerializer.Deserialize<StreamChunk>(payload);
                    var piece = chunk?.Choices?.FirstOrDefault()?.Delta?.Content;
                    if (!string.IsNullOrEmpty(piece))
                    {
                        full.Append(piece);
                        onChunk(piece);
                    }
                }
                catch { /* ignore keepalive or malformed partial chunks */ }
            }
            else
            {
                rawFallback.AppendLine(trimmed);
            }
        }

        // 若代理忽略 stream 参数而直接返回完整 JSON，则自动降级解析
        if (full.Length == 0 && rawFallback.Length > 0)
        {
            try
            {
                var decoded = JsonSerializer.Deserialize<ChatResponse>(rawFallback.ToString());
                var msg = decoded?.Choices?.FirstOrDefault()?.Message;
                var text = !string.IsNullOrEmpty(msg?.Content) ? msg!.Content! : (msg?.ReasoningContent ?? "");
                if (!string.IsNullOrEmpty(text))
                {
                    full.Append(text);
                    onChunk(text);
                }
            }
            catch { }
        }

        return full.ToString();
    }

    public static Task<string> StreamAsync(
        string urlString,
        string apiKey,
        string model,
        string systemPrompt,
        string userPrompt,
        Action<string> onChunk,
        int? maxTokens = 1800,
        CancellationToken ct = default)
    {
        var msgs = new List<ChatMessage>();
        if (!string.IsNullOrWhiteSpace(systemPrompt)) msgs.Add(new("system", systemPrompt));
        msgs.Add(new("user", userPrompt));
        return StreamChatAsync(urlString, apiKey, model, msgs, onChunk, maxTokens, ct);
    }

    public static string? ExtractJsonSlice(string text, char open, char close)
    {
        var start = text.IndexOf(open);
        var end = text.LastIndexOf(close);
        if (start < 0 || end <= start) return null;
        return text[start..(end + 1)];
    }
}
