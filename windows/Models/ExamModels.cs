using System.Text.Json.Serialization;
using Microsoft.UI;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace AIExamSlash.Models;

public sealed class QuestionOption
{
    [JsonPropertyName("key")] public string Key { get; set; } = "";
    [JsonPropertyName("text")] public string Text { get; set; } = "";
}

public sealed class Question
{
    [JsonPropertyName("id")] public int Id { get; set; }
    [JsonPropertyName("chapterId")] public string ChapterId { get; set; } = "";
    [JsonPropertyName("chapterLabel")] public string ChapterLabel { get; set; } = "";
    [JsonPropertyName("source")] public string Source { get; set; } = "";
    [JsonPropertyName("num")] public int Num { get; set; }
    [JsonPropertyName("type")] public string Type { get; set; } = "单选题";
    [JsonPropertyName("stem")] public string Stem { get; set; } = "";
    [JsonPropertyName("options")] public List<QuestionOption> Options { get; set; } = new();
    [JsonPropertyName("answer")] public string Answer { get; set; } = "";
    [JsonPropertyName("explanation")] public string Explanation { get; set; } = "";
    [JsonPropertyName("knowledgePoint")] public string KnowledgePoint { get; set; } = "";
    [JsonPropertyName("isKey")] public bool IsKey { get; set; }
    [JsonPropertyName("tag")] public string Tag { get; set; } = "";
}

public sealed class StudyRecord
{
    public int Attempts { get; set; }
    public int Wrongs { get; set; }
    public string LastWrongChoice { get; set; } = "";
}

public sealed class ChapterMeta
{
    public string Id { get; set; } = "";
    public string Label { get; set; } = "";
    public int Count { get; set; }
    public string Glyph { get; set; } = "\uE8F1";
}

public sealed class CourseBank
{
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
    public string Glyph { get; set; } = "\uE82D";
    public string DomainDescription { get; set; } = "";
    public List<string> ErrorTaxonomy { get; set; } = new();
    public string FocusDimensions { get; set; } = "";
    public bool IsBuiltIn { get; set; }
    public int QuestionCount { get; set; }

    public static CourseBank EmptyPlaceholder => new()
    {
        Id = "empty_placeholder",
        Name = "未导入题库",
        Glyph = "\uE896",
        DomainDescription = "尚未导入任何科目题库，请先前往「导入题库」",
        ErrorTaxonomy = new() { "概念理解偏差", "细节与条件遗漏", "公式/方法误用", "审题与表达疏漏" },
        FocusDimensions = "核心概念辨析、高频考点与典型错题复盘",
        IsBuiltIn = false,
        QuestionCount = 0
    };

    public static CourseBank BuiltInAiIntro => new()
    {
        Id = "ai_intro",
        Name = "人工智能导论",
        Glyph = "\uE950",
        DomainDescription = "计算机与AI基础、Python语法与数据结构、机器学习、深度学习、计算机视觉与大语言模型",
        ErrorTaxonomy = new() { "概念边界混淆", "术语与语法陷阱", "公式与算法细节", "审题与要点遗漏" },
        FocusDimensions = "精准区分易混术语与模型结构、熟记核心公式（损失函数/召回率/IoU等）以及简答题得分关键词",
        IsBuiltIn = true,
        QuestionCount = 570
    };
}

public enum AppThemeMode
{
    Dark,
    Light,
    Beige
}

public sealed class CoachMessage
{
    public string Id { get; } = Guid.NewGuid().ToString("N");
    public string Role { get; set; } = "user"; // "user" or "assistant"
    public string Content { get; set; } = "";
}

public sealed record ApiPreset(string Name, string Url, string Model)
{
    public static readonly IReadOnlyList<ApiPreset> All = new List<ApiPreset>
    {
        new("DeepSeek", "https://api.deepseek.com/v1/chat/completions", "deepseek-chat"),
        new("通义千问", "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions", "qwen-plus"),
        new("Kimi", "https://api.moonshot.cn/v1/chat/completions", "moonshot-v1-8k"),
        new("硅基流动", "https://api.siliconflow.cn/v1/chat/completions", "deepseek-ai/DeepSeek-V3"),
        new("OpenAI", "https://api.openai.com/v1/chat/completions", "gpt-4o-mini"),
    };
}

public sealed class AppPreferences
{
    public AppThemeMode ThemeMode { get; set; } = AppThemeMode.Dark;
    public bool AutoNext { get; set; } = true;
    public double DelaySeconds { get; set; } = 1.0;
    public bool ShuffleOrder { get; set; } = false;
    public string ApiUrl { get; set; } = "https://api.deepseek.com/v1/chat/completions";
    public string ApiKey { get; set; } = "";
    public string ApiModel { get; set; } = "deepseek-chat";
    public string SystemPrompt { get; set; } = "";
    public bool AiProactiveEnabled { get; set; } = true;
    public string ActiveBankId { get; set; } = "ai_intro";
}

public sealed class PerBankState
{
    public Dictionary<int, StudyRecord> History { get; set; } = new();
    public HashSet<int> Favorites { get; set; } = new();
    public HashSet<int> Mastered { get; set; } = new();
    public string LastAiReport { get; set; } = "";
    public string LastAiTime { get; set; } = "";
}

// MARK: - Streaming Skill Protocol Parser (100% aligned with macOS version)

public sealed class ParsedDiagnosisReport
{
    public sealed record PieSlice(string Name, double Percent, string Detail);
    public sealed record ChapterRisk(string Chapter, string Level, string Detail);
    public sealed record ConfusionPair(string Left, string Right, string Tip);
    public sealed record ActionStep(string Priority, string Title, string Detail);

    public string SummaryLine { get; set; } = "";
    public string RatingBadge { get; set; } = "";
    public List<PieSlice> PieSlices { get; } = new();
    public List<ChapterRisk> ChapterRisks { get; } = new();
    public List<ConfusionPair> Confusions { get; } = new();
    public List<ActionStep> Actions { get; } = new();

    public bool HasStructuredData =>
        !string.IsNullOrEmpty(SummaryLine) ||
        PieSlices.Count > 0 ||
        ChapterRisks.Count > 0 ||
        Confusions.Count > 0 ||
        Actions.Count > 0;

    public static ParsedDiagnosisReport Parse(string raw)
    {
        var report = new ParsedDiagnosisReport();
        if (string.IsNullOrWhiteSpace(raw)) return report;

        var section = "";
        var lines = raw.Replace("\r\n", "\n").Split('\n');
        foreach (var rawLine in lines)
        {
            var line = rawLine.Trim();
            if (string.IsNullOrEmpty(line) || line.StartsWith("```") || line.StartsWith("---")) continue;

            var upper = line.ToUpperInvariant();
            if (upper.Contains("[SUMMARY]")) { section = "SUMMARY"; continue; }
            if (upper.Contains("[ERROR_PIE]")) { section = "ERROR_PIE"; continue; }
            if (upper.Contains("[CHAPTER_RISK]")) { section = "CHAPTER_RISK"; continue; }
            if (upper.Contains("[CONFUSION]")) { section = "CONFUSION"; continue; }
            if (upper.Contains("[ACTION_PLAN]")) { section = "ACTION_PLAN"; continue; }

            var clean = line;
            if (clean.StartsWith("- ") || clean.StartsWith("* ") || clean.StartsWith("• "))
                clean = clean[2..].Trim();

            switch (section)
            {
                case "SUMMARY":
                    if (string.IsNullOrEmpty(report.SummaryLine))
                        report.SummaryLine = clean.Replace("一句话总体诊断：", "").Replace("总体诊断：", "");
                    else if (string.IsNullOrEmpty(report.RatingBadge))
                        report.RatingBadge = clean.Replace("备考阶段评级：", "").Replace("备考评级：", "");
                    break;

                case "ERROR_PIE":
                {
                    var parts = SplitColumns(clean);
                    if (parts.Count >= 2)
                    {
                        var digits = new string(parts[1].Where(c => char.IsDigit(c) || c == '.').ToArray());
                        if (double.TryParse(digits, out var val) && val > 0)
                            report.PieSlices.Add(new PieSlice(parts[0], val, parts.Count >= 3 ? parts[2] : ""));
                    }
                    break;
                }

                case "CHAPTER_RISK":
                {
                    var parts = SplitColumns(clean);
                    if (parts.Count >= 3)
                        report.ChapterRisks.Add(new ChapterRisk(parts[0], parts[1], parts[2]));
                    else if (parts.Count == 2)
                        report.ChapterRisks.Add(new ChapterRisk(parts[0], "中危", parts[1]));
                    break;
                }

                case "CONFUSION":
                {
                    var parts = SplitColumns(clean);
                    if (parts.Count >= 3)
                        report.Confusions.Add(new ConfusionPair(parts[0], parts[1], parts[2]));
                    break;
                }

                case "ACTION_PLAN":
                {
                    var parts = SplitColumns(clean);
                    if (parts.Count >= 3)
                        report.Actions.Add(new ActionStep(parts[0], parts[1], parts[2]));
                    else if (parts.Count == 2)
                        report.Actions.Add(new ActionStep("P1", parts[0], parts[1]));
                    break;
                }
            }
        }
        return report;
    }

    private static List<string> SplitColumns(string line)
    {
        var s = line.Trim().Trim('|');
        return s.Replace('｜', '|')
            .Split('|')
            .Select(p => p.Trim())
            .Where(p => p.Length > 0)
            .ToList();
    }
}

// MARK: - Fluent Design Adaptive Surface Palette (Dark / Light / Warm Beige Paper)

public sealed class SurfacePalette
{
    public SolidColorBrush Canvas { get; init; } = null!;
    public SolidColorBrush CardFill { get; init; } = null!;
    public SolidColorBrush CardHover { get; init; } = null!;
    public SolidColorBrush CardBorder { get; init; } = null!;
    public SolidColorBrush SelectedFill { get; init; } = null!;
    public SolidColorBrush SelectedBorder { get; init; } = null!;
    public SolidColorBrush TextPrimary { get; init; } = null!;
    public SolidColorBrush TextSecondary { get; init; } = null!;
    public SolidColorBrush Accent { get; init; } = null!;
    public SolidColorBrush CorrectFill { get; init; } = null!;
    public SolidColorBrush CorrectBorder { get; init; } = null!;
    public SolidColorBrush WrongFill { get; init; } = null!;
    public SolidColorBrush WrongBorder { get; init; } = null!;
    public SolidColorBrush GreenText { get; init; } = null!;
    public SolidColorBrush RedText { get; init; } = null!;
    public SolidColorBrush OrangeText { get; init; } = null!;

    private static SolidColorBrush B(byte a, byte r, byte g, byte b) => new(Color.FromArgb(a, r, g, b));

    public static SurfacePalette ForMode(AppThemeMode mode) => mode switch
    {
        AppThemeMode.Dark => new SurfacePalette
        {
            Canvas = B(255, 28, 28, 30),
            CardFill = B(255, 39, 39, 42),
            CardHover = B(255, 50, 50, 55),
            CardBorder = B(40, 255, 255, 255),
            SelectedFill = B(55, 96, 165, 250),
            SelectedBorder = B(160, 96, 165, 250),
            TextPrimary = B(255, 243, 244, 246),
            TextSecondary = B(255, 161, 161, 170),
            Accent = B(255, 96, 165, 250),
            CorrectFill = B(66, 34, 197, 94),
            CorrectBorder = B(220, 34, 197, 94),
            WrongFill = B(66, 239, 68, 68),
            WrongBorder = B(220, 239, 68, 68),
            GreenText = B(255, 74, 222, 128),
            RedText = B(255, 248, 113, 113),
            OrangeText = B(255, 251, 146, 60)
        },
        AppThemeMode.Light => new SurfacePalette
        {
            Canvas = B(255, 247, 248, 250),
            CardFill = B(255, 255, 255, 255),
            CardHover = B(255, 241, 245, 249),
            CardBorder = B(32, 15, 23, 42),
            SelectedFill = B(36, 0, 103, 192),
            SelectedBorder = B(150, 0, 103, 192),
            TextPrimary = B(255, 24, 24, 27),
            TextSecondary = B(255, 100, 116, 139),
            Accent = B(255, 0, 103, 192),
            CorrectFill = B(48, 22, 163, 74),
            CorrectBorder = B(210, 22, 163, 74),
            WrongFill = B(46, 220, 38, 38),
            WrongBorder = B(210, 220, 38, 38),
            GreenText = B(255, 21, 128, 61),
            RedText = B(255, 185, 28, 28),
            OrangeText = B(255, 217, 119, 6)
        },
        _ => new SurfacePalette // Warm Beige Paper
        {
            Canvas = B(255, 245, 239, 226),
            CardFill = B(255, 236, 227, 209),
            CardHover = B(255, 228, 217, 196),
            CardBorder = B(255, 207, 193, 168),
            SelectedFill = B(42, 43, 91, 132),
            SelectedBorder = B(150, 43, 91, 132),
            TextPrimary = B(255, 44, 36, 27),
            TextSecondary = B(255, 107, 93, 77),
            Accent = B(255, 43, 91, 132),
            CorrectFill = B(56, 26, 133, 64),
            CorrectBorder = B(210, 26, 133, 64),
            WrongFill = B(54, 199, 41, 38),
            WrongBorder = B(210, 199, 41, 38),
            GreenText = B(255, 22, 115, 55),
            RedText = B(255, 185, 34, 32),
            OrangeText = B(255, 194, 102, 18)
        }
    };
}
