using System.IO.Compression;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using System.Xml.Linq;
using AIExamSlash.Models;

namespace AIExamSlash.Services;

public static class BankRecognitionEngine
{
    private sealed class AiProfileDto
    {
        [JsonPropertyName("name")] public string? Name { get; set; }
        [JsonPropertyName("domainDescription")] public string? DomainDescription { get; set; }
        [JsonPropertyName("errorTaxonomy")] public List<string>? ErrorTaxonomy { get; set; }
        [JsonPropertyName("focusDimensions")] public string? FocusDimensions { get; set; }
    }

    private sealed class AiOptionDto
    {
        [JsonPropertyName("key")] public string? Key { get; set; }
        [JsonPropertyName("text")] public string? Text { get; set; }
    }

    public sealed class AiQuestionDto
    {
        [JsonPropertyName("type")] public string? Type { get; set; }
        [JsonPropertyName("chapterLabel")] public string? ChapterLabel { get; set; }
        [JsonPropertyName("stem")] public string? Stem { get; set; }
        [JsonPropertyName("options")] public List<AiOptionDto>? Options { get; set; }
        [JsonPropertyName("answer")] public string? Answer { get; set; }
        [JsonPropertyName("explanation")] public string? Explanation { get; set; }
        [JsonPropertyName("knowledgePoint")] public string? KnowledgePoint { get; set; }
    }

    /// <summary>
    /// 提取本地多格式文档文本（JSON / DOCX / HTML / MHTML / TXT / MD / CSV / RTF）
    /// </summary>
    public static (string Text, List<Question>? PrebuiltQuestions) ExtractText(string filePath)
    {
        var ext = Path.GetExtension(filePath).ToLowerInvariant();
        if (ext == ".json")
        {
            var raw = File.ReadAllText(filePath, Encoding.UTF8);
            try
            {
                var qs = JsonSerializer.Deserialize<List<Question>>(raw, new JsonSerializerOptions { PropertyNameCaseInsensitive = true });
                if (qs is { Count: > 0 } && !string.IsNullOrWhiteSpace(qs[0].Stem))
                {
                    var sample = string.Join("\n", qs.Take(20).Select(q => $"[{q.ChapterLabel}|{q.Type}] {q.Stem} 答：{q.Answer}"));
                    return (sample, qs);
                }
            }
            catch { }
            return (raw, null);
        }

        if (ext == ".docx")
        {
            using var zip = ZipFile.OpenRead(filePath);
            var entry = zip.GetEntry("word/document.xml")
                ?? throw new InvalidOperationException("无效的 DOCX 文档结构");
            using var s = entry.Open();
            var doc = XDocument.Load(s);
            XNamespace w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main";
            var paragraphs = doc.Descendants(w + "p")
                .Select(p => string.Concat(p.Descendants(w + "t").Select(t => t.Value)))
                .Where(t => !string.IsNullOrWhiteSpace(t));
            return (string.Join("\n", paragraphs), null);
        }

        if (ext is ".html" or ".htm" or ".mhtml" or ".mht")
        {
            var raw = File.ReadAllText(filePath, Encoding.UTF8);
            raw = raw.Replace("=\r\n", "").Replace("=\n", "");
            var stripped = Regex.Replace(raw, "<script[\\s\\S]*?</script>", " ", RegexOptions.IgnoreCase);
            stripped = Regex.Replace(stripped, "<style[\\s\\S]*?</style>", " ", RegexOptions.IgnoreCase);
            stripped = Regex.Replace(stripped, "<[^>]+>", "\n");
            stripped = System.Net.WebUtility.HtmlDecode(stripped);
            stripped = Regex.Replace(stripped, "\n{2,}", "\n");
            return (stripped.Trim(), null);
        }

        if (ext == ".rtf")
        {
            var raw = File.ReadAllText(filePath, Encoding.UTF8);
            var stripped = Regex.Replace(raw, @"\\[a-z]+\d*\s?|[{}]", " ");
            return (Regex.Replace(stripped, @"\s+", " ").Trim(), null);
        }

        return (File.ReadAllText(filePath, Encoding.UTF8), null);
    }

    public static async Task<CourseBank> RecognizeProfileAsync(
        string sampleText,
        string hintName,
        string urlString,
        string apiKey,
        string model,
        CancellationToken ct = default)
    {
        var clipped = sampleText.Length > 2400 ? sampleText[..2400] : sampleText;
        const string sys = """
你是教育学科结构化建模专家。根据用户提供的题库样本文本，推断这门学科的信息，并严格只输出一个 JSON 对象（禁止任何解释或 Markdown 围栏）：
{
  "name": "简洁标准的科目名称（2-12字，如：高等数学、计算机网络、大学物理）",
  "domainDescription": "一句话概括该题库涵盖的核心知识模块（20-45字）",
  "errorTaxonomy": ["错因维度1（4-8字）", "错因维度2（4-8字）", "错因维度3（4-8字）", "错因维度4（4-8字）"],
  "focusDimensions": "一句话总结该学科考试最关键的提分侧重点与评分要点（20-45字）"
}
""";
        var user = $"用户参考科目名（可能为空）：{hintName}\n题库样本文本：\n{clipped}";
        var reply = await AiService.SendAsync(urlString, apiKey, model, sys, user, temperature: 0.2, maxTokens: 500, ct: ct);

        var name = hintName.Trim();
        var scope = "全册综合知识点与核心考点";
        var taxonomy = new List<string> { "概念理解偏差", "细节与条件遗漏", "公式/方法误用", "审题与表达疏漏" };
        var focus = "精准掌握核心定义、高频易混点与典型题解法";

        var slice = AiService.ExtractJsonSlice(reply, '{', '}');
        if (slice is not null)
        {
            try
            {
                var dto = JsonSerializer.Deserialize<AiProfileDto>(slice);
                if (dto is not null)
                {
                    if (string.IsNullOrEmpty(name) && !string.IsNullOrWhiteSpace(dto.Name)) name = dto.Name.Trim();
                    if (!string.IsNullOrWhiteSpace(dto.DomainDescription)) scope = dto.DomainDescription.Trim();
                    if (dto.ErrorTaxonomy is { Count: >= 3 }) taxonomy = dto.ErrorTaxonomy.Take(4).ToList();
                    if (!string.IsNullOrWhiteSpace(dto.FocusDimensions)) focus = dto.FocusDimensions.Trim();
                }
            }
            catch { }
        }

        if (string.IsNullOrEmpty(name)) name = "自定义题库";
        return new CourseBank
        {
            Id = "custom_" + Guid.NewGuid().ToString("N")[..8],
            Name = name,
            Glyph = "\uE82D",
            DomainDescription = scope,
            ErrorTaxonomy = taxonomy,
            FocusDimensions = focus,
            IsBuiltIn = false,
            QuestionCount = 0
        };
    }

    public static List<string> SplitIntoChunks(string text, int maxChars = 4200)
    {
        var lines = text.Replace("\r\n", "\n").Split('\n');
        var chunks = new List<string>();
        var cur = new StringBuilder();
        foreach (var line in lines)
        {
            if (cur.Length + line.Length + 1 > maxChars && cur.Length > 0)
            {
                chunks.Add(cur.ToString());
                cur.Clear();
            }
            if (cur.Length > 0) cur.Append('\n');
            cur.Append(line);
        }
        if (cur.Length > 0 && !string.IsNullOrWhiteSpace(cur.ToString())) chunks.Add(cur.ToString());
        return chunks;
    }

    public static async Task<List<AiQuestionDto>> ExtractQuestionsFromChunkAsync(
        string chunk,
        string subjectName,
        string urlString,
        string apiKey,
        string model,
        CancellationToken ct = default)
    {
        var sys = $"""
你是高精度题库结构化抽取引擎（科目：《{subjectName}》）。
请从用户提供的原始文本中识别并提取所有题目，严格只输出一个 JSON 数组（禁止任何解释或代码块标记），每道题格式如下：
[
  {{
    "type": "单选题/多选题/判断题/填空题/简答题（五选一）",
    "chapterLabel": "所属章节或主题名（尽量简短统一）",
    "stem": "完整清晰的题干（去掉前导题号）",
    "options": [{{"key":"A","text":"选项内容"}},{{"key":"B","text":"选项内容"}}],
    "answer": "标准答案（单选A-D；多选如ABC；判断填对或错；填空/简答填标准答案；若原文无答案请准确推算）",
    "explanation": "简明准确的答案解析（20-80字）",
    "knowledgePoint": "该题考查的核心知识点（4-12字）"
  }}
]
注意：判断题 options 固定为 [{{"key":"对","text":"正确"}},{{"key":"错","text":"错误"}}]，填空/简答题 options 为 []；若原文是纯笔记，自动转化为高质量自测题。
""";
        var reply = await AiService.SendAsync(urlString, apiKey, model, sys, chunk, temperature: 0.15, maxTokens: 3200, ct: ct);
        var slice = AiService.ExtractJsonSlice(reply, '[', ']');
        if (slice is null) return new();
        try
        {
            return JsonSerializer.Deserialize<List<AiQuestionDto>>(slice) ?? new();
        }
        catch
        {
            return new();
        }
    }

    public static List<Question> ConvertToQuestions(List<AiQuestionDto> dtos, string sourceLabel)
    {
        var validTypes = new HashSet<string> { "单选题", "多选题", "判断题", "填空题", "简答题" };
        var chapterIds = new Dictionary<string, string>();
        var nextCh = 1;
        var seen = new HashSet<string>();
        var result = new List<Question>();

        foreach (var dto in dtos)
        {
            var stem = (dto.Stem ?? "").Trim();
            if (string.IsNullOrEmpty(stem) || !seen.Add(stem)) continue;

            var qType = validTypes.Contains((dto.Type ?? "").Trim()) ? dto.Type!.Trim() : "单选题";
            var chLabel = string.IsNullOrWhiteSpace(dto.ChapterLabel) ? "综合章节" : dto.ChapterLabel!.Trim();
            if (!chapterIds.TryGetValue(chLabel, out var chId))
            {
                chId = $"ch_{nextCh++}";
                chapterIds[chLabel] = chId;
            }

            var opts = (dto.Options ?? new())
                .Where(o => !string.IsNullOrWhiteSpace(o.Key))
                .Select(o => new QuestionOption
                {
                    Key = o.Key!.Trim(),
                    Text = string.IsNullOrWhiteSpace(o.Text) ? o.Key!.Trim() : o.Text!.Trim()
                })
                .ToList();

            var ans = (dto.Answer ?? "").Trim();
            if (qType == "判断题")
            {
                if (opts.Count == 0)
                    opts = new() { new() { Key = "对", Text = "正确" }, new() { Key = "错", Text = "错误" } };
                if (ans.Equals("true", StringComparison.OrdinalIgnoreCase) || ans is "正确" or "√" or "T") ans = "对";
                if (ans.Equals("false", StringComparison.OrdinalIgnoreCase) || ans is "错误" or "×" or "F") ans = "错";
            }

            var kp = string.IsNullOrWhiteSpace(dto.KnowledgePoint) ? chLabel : dto.KnowledgePoint!.Trim();
            var exp = string.IsNullOrWhiteSpace(dto.Explanation) ? $"请结合「{kp}」核心知识点巩固。" : dto.Explanation!.Trim();
            var idx = result.Count + 1;

            result.Add(new Question
            {
                Id = idx,
                ChapterId = chId,
                ChapterLabel = chLabel,
                Source = sourceLabel,
                Num = idx,
                Type = qType,
                Stem = stem,
                Options = opts,
                Answer = string.IsNullOrEmpty(ans) ? "见解析" : ans,
                Explanation = exp,
                KnowledgePoint = kp,
                IsKey = false,
                Tag = ""
            });
        }
        return result;
    }
}
