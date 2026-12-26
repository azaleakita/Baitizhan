using System.Text.Json.Serialization;
using Microsoft.UI;
using Microsoft.UI.Xaml;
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

    [JsonIgnore]
    public bool IsChoiceQuestion => (Type == "单选题" || Type == "多选题") && Options.Count > 0;

    /// <summary>归一化考频等级（"高频" / "中频" / "低频" / null），兼容 "低频·易错" 等复合标签</summary>
    [JsonIgnore]
    public string? FrequencyLevel
    {
        get
        {
            if (string.IsNullOrEmpty(Tag)) return null;
            if (Tag.Contains("高频", StringComparison.Ordinal)) return "高频";
            if (Tag.Contains("中频", StringComparison.Ordinal)) return "中频";
            if (Tag.Contains("低频", StringComparison.Ordinal)) return "低频";
            return null;
        }
    }

    /// <summary>判断是否匹配考频筛选项（"全部" / "ALL" / "高频" / "高中频" / "中频" / "低频"）</summary>
    public bool MatchesFrequency(string filter)
    {
        if (string.IsNullOrEmpty(filter) || filter == "全部" || filter == "ALL") return true;
        var lvl = FrequencyLevel;
        if (lvl is null) return false;
        return filter == "高中频" ? (lvl == "高频" || lvl == "中频") : lvl == filter;
    }

    /// <summary>全简答题模式下的标准答案：提取正确选项的实际文本内容（多选用「；」拼接）</summary>
    [JsonIgnore]
    public string ShortAnswerText
    {
        get
        {
            if (!IsChoiceQuestion) return Answer;
            var normAns = (Answer ?? "").Trim().ToUpperInvariant();
            if (Type == "单选题")
            {
                var matched = Options.FirstOrDefault(o => (o.Key ?? "").Trim().ToUpperInvariant() == normAns);
                if (matched is not null) return matched.Text;
            }
            else if (Type == "多选题")
            {
                var texts = Options
                    .Where(o =>
                    {
                        var k = (o.Key ?? "").Trim().ToUpperInvariant();
                        return !string.IsNullOrEmpty(k) && normAns.Contains(k, StringComparison.Ordinal);
                    })
                    .Select(o => o.Text)
                    .ToList();
                if (texts.Count > 0) return string.Join("；", texts);
            }
            return Answer;
        }
    }

    public string EffectiveType(bool allShortAnswer) =>
        allShortAnswer && IsChoiceQuestion ? "简答题" : Type;

    public string EffectiveAnswer(bool allShortAnswer) =>
        allShortAnswer && IsChoiceQuestion ? ShortAnswerText : Answer;
}

public sealed class StudyRecord
{
    [JsonPropertyName("attempts")] public int Attempts { get; set; }
    [JsonPropertyName("wrongs")] public int Wrongs { get; set; }
    [JsonPropertyName("lastWrongChoice")] public string LastWrongChoice { get; set; } = "";
}

public sealed class WrongTierBucket
{
    public int Attempts { get; init; }
    public int Wrongs { get; init; }
    public int Count { get; init; }

    public string Key => $"{Attempts}:{Wrongs}";
    public string Label => Attempts == 0 ? "重点未刷" : $"做 {Attempts} 错 {Wrongs}";
    public int Severity
    {
        get
        {
            if (Attempts == 0) return 0;
            if (Wrongs >= 3 || (Wrongs >= 2 && Wrongs == Attempts)) return 3;
            if (Wrongs >= 2 || (Attempts == 1 && Wrongs == 1)) return 2;
            return 1;
        }
    }

    public static int CompareSeverity(WrongTierBucket a, WrongTierBucket b)
    {
        var aHas = a.Attempts > 0;
        var bHas = b.Attempts > 0;
        if (aHas != bHas) return aHas ? -1 : 1;
        var leftRate = a.Wrongs * b.Attempts;
        var rightRate = b.Wrongs * a.Attempts;
        if (leftRate != rightRate) return rightRate.CompareTo(leftRate);
        if (a.Wrongs != b.Wrongs) return b.Wrongs.CompareTo(a.Wrongs);
        return b.Attempts.CompareTo(a.Attempts);
    }
}

public sealed class PracticeCheckpoint
{
    [JsonPropertyName("queueIds")] public List<int> QueueIds { get; set; } = new();
    [JsonPropertyName("currentQuestionId")] public int CurrentQuestionId { get; set; }
    [JsonPropertyName("currentIndex")] public int CurrentIndex { get; set; }
    [JsonPropertyName("selectedType")] public string SelectedType { get; set; } = "全部";
    [JsonPropertyName("selectedFrequency")] public string? SelectedFrequency { get; set; }
    [JsonPropertyName("selectedWrongTier")] public string? SelectedWrongTier { get; set; }
    [JsonPropertyName("sessionResult")] public Dictionary<int, bool> SessionResult { get; set; } = new();
    [JsonPropertyName("sessionChosen")] public Dictionary<int, string> SessionChosen { get; set; } = new();
    [JsonPropertyName("sessionRevealed")] public List<int> SessionRevealed { get; set; } = new();
    [JsonPropertyName("combo")] public int Combo { get; set; }
    [JsonPropertyName("maxCombo")] public int MaxCombo { get; set; }
    [JsonPropertyName("updatedAt")] public double? UpdatedAt { get; set; }
}

public sealed class ExamAnswerRecord
{
    [JsonPropertyName("questionId")] public int QuestionId { get; set; }
    [JsonPropertyName("questionType")] public string QuestionType { get; set; } = "单选题";
    [JsonPropertyName("chapterId")] public string ChapterId { get; set; } = "";
    [JsonPropertyName("chapterLabel")] public string ChapterLabel { get; set; } = "";
    [JsonPropertyName("knowledgePoint")] public string KnowledgePoint { get; set; } = "";
    [JsonPropertyName("stem")] public string Stem { get; set; } = "";
    [JsonPropertyName("options")] public List<QuestionOption> Options { get; set; } = new();
    [JsonPropertyName("correctAnswer")] public string CorrectAnswer { get; set; } = "";
    [JsonPropertyName("userAnswer")] public string UserAnswer { get; set; } = "";
    [JsonPropertyName("explanation")] public string Explanation { get; set; } = "";
    [JsonPropertyName("isCorrect")] public bool IsCorrect { get; set; }
    [JsonPropertyName("scoreEarned")] public double ScoreEarned { get; set; }
    [JsonPropertyName("maxScore")] public double MaxScore { get; set; }
}

public sealed class ExamSessionRecord
{
    [JsonPropertyName("id")] public string Id { get; set; } = Guid.NewGuid().ToString();
    [JsonPropertyName("bankId")] public string BankId { get; set; } = "";
    [JsonPropertyName("bankName")] public string BankName { get; set; } = "";
    [JsonPropertyName("startedAt")] public double StartedAt { get; set; }
    [JsonPropertyName("finishedAt")] public double FinishedAt { get; set; }
    [JsonPropertyName("durationSeconds")] public int DurationSeconds { get; set; }
    [JsonPropertyName("totalScore")] public double TotalScore { get; set; }
    [JsonPropertyName("earnedScore")] public double EarnedScore { get; set; }
    [JsonPropertyName("percentage")] public double Percentage { get; set; }
    [JsonPropertyName("correctCount")] public int CorrectCount { get; set; }
    [JsonPropertyName("wrongCount")] public int WrongCount { get; set; }
    [JsonPropertyName("totalCount")] public int TotalCount { get; set; }
    [JsonPropertyName("typeConfig")] public Dictionary<string, int> TypeConfig { get; set; } = new();
    [JsonPropertyName("answers")] public List<ExamAnswerRecord> Answers { get; set; } = new();
    [JsonPropertyName("aiWeaknessAnalysis")] public string? AiWeaknessAnalysis { get; set; }
}

public sealed class ChapterMeta
{
    public string Id { get; set; } = "";
    public string Label { get; set; } = "";
    public int Count { get; set; }
    public string Glyph { get; set; } = "\uE8F1";
}

public static class BankIconMapper
{
    private static readonly Dictionary<string, string> SfToGlyph = new(StringComparer.OrdinalIgnoreCase)
    {
        ["brain.head.profile"] = "\uE950",
        ["cpu"] = "\uE950",
        ["book.closed"] = "\uE82D",
        ["books.vertical"] = "\uE8F1",
        ["doc.text"] = "\uE8A5",
        ["function"] = "\uE94C",
        ["atom"] = "\uE9D9",
        ["globe"] = "\uE774",
        ["eye"] = "\uE7B3",
        ["sparkles"] = "\uE734",
        ["graduationcap"] = "\uE7BE",
        ["laptopcomputer"] = "\uE7F8",
        ["folder.badge.plus"] = "\uE896"
    };

    private static readonly Dictionary<string, string> GlyphToSf = new()
    {
        ["\uE950"] = "brain.head.profile",
        ["\uE82D"] = "book.closed",
        ["\uE8F1"] = "books.vertical",
        ["\uE8A5"] = "doc.text",
        ["\uE94C"] = "function",
        ["\uE9D9"] = "atom",
        ["\uE774"] = "globe",
        ["\uE7B3"] = "eye",
        ["\uE734"] = "sparkles",
        ["\uE7BE"] = "graduationcap",
        ["\uE7F8"] = "laptopcomputer",
        ["\uE896"] = "folder.badge.plus"
    };

    public static string ToGlyph(string? sfSymbolOrGlyph)
    {
        if (string.IsNullOrWhiteSpace(sfSymbolOrGlyph)) return "\uE82D";
        if (sfSymbolOrGlyph.Length == 1 && sfSymbolOrGlyph[0] >= 0xE000) return sfSymbolOrGlyph;
        return SfToGlyph.TryGetValue(sfSymbolOrGlyph.Trim(), out var glyph) ? glyph : "\uE82D";
    }

    public static string ToSfSymbol(string? glyphOrSf)
    {
        if (string.IsNullOrWhiteSpace(glyphOrSf)) return "book.closed";
        if (GlyphToSf.TryGetValue(glyphOrSf, out var sf)) return sf;
        if (glyphOrSf.Length == 1 && glyphOrSf[0] >= 0xE000) return "book.closed";
        return glyphOrSf;
    }
}

public sealed class CourseBank
{
    [JsonPropertyName("id")] public string Id { get; set; } = "";
    [JsonPropertyName("name")] public string Name { get; set; } = "";
    [JsonPropertyName("glyph")] public string Glyph { get; set; } = "\uE82D";
    [JsonPropertyName("icon")] public string? SfIcon { get; set; }
    [JsonPropertyName("domainDescription")] public string DomainDescription { get; set; } = "";
    [JsonPropertyName("errorTaxonomy")] public List<string> ErrorTaxonomy { get; set; } = new();
    [JsonPropertyName("focusDimensions")] public string FocusDimensions { get; set; } = "";
    [JsonPropertyName("isBuiltIn")] public bool IsBuiltIn { get; set; }
    [JsonPropertyName("questionCount")] public int QuestionCount { get; set; }

    [JsonIgnore]
    public string DisplayGlyph =>
        !string.IsNullOrEmpty(Glyph) && Glyph.Length == 1 && Glyph[0] >= 0xE000
            ? Glyph
            : BankIconMapper.ToGlyph(SfIcon ?? Glyph);

    public static CourseBank EmptyPlaceholder => new()
    {
        Id = "empty_placeholder",
        Name = "未导入题库",
        Glyph = "\uE896",
        SfIcon = "folder.badge.plus",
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
        SfIcon = "brain.head.profile",
        DomainDescription = "计算机与AI基础、Python语法与数据结构、机器学习、深度学习、计算机视觉与大语言模型",
        ErrorTaxonomy = new() { "概念边界混淆", "术语与语法陷阱", "公式与算法细节", "审题与要点遗漏" },
        FocusDimensions = "精准区分易混术语与模型结构、熟记核心公式（损失函数/召回率/IoU等）以及简答题得分关键词",
        IsBuiltIn = true,
        QuestionCount = 570
    };
}

public enum AppThemeMode
{
    System,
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
    public AppThemeMode ThemeMode { get; set; } = AppThemeMode.System;
    public bool AutoNext { get; set; } = true;
    public double DelaySeconds { get; set; } = 1.0;
    public bool ShuffleOrder { get; set; } = false;
    public bool AllShortAnswerMode { get; set; } = false;
    public string ApiUrl { get; set; } = "https://api.deepseek.com/v1/chat/completions";
    public string ApiKey { get; set; } = "";
    public string ApiModel { get; set; } = "deepseek-chat";
    public string SystemPrompt { get; set; } = "";
    public bool AiProactiveEnabled { get; set; } = true;
    public string ActiveBankId { get; set; } = "ai_intro";
    public string CloudSyncFolderPath { get; set; } = "";
    public string CloudSyncFolderName { get; set; } = "";
    public bool CloudAutoSyncEnabled { get; set; } = true;
}

public sealed class PerBankState
{
    public Dictionary<int, StudyRecord> History { get; set; } = new();
    public HashSet<int> Favorites { get; set; } = new();
    public HashSet<int> Mastered { get; set; } = new();
    public HashSet<int> RemovedFromWrong { get; set; } = new();
    public Dictionary<int, string> Notes { get; set; } = new();
    public string LastAiReport { get; set; } = "";
    public string LastAiTime { get; set; } = "";
    public double UpdatedAt { get; set; }
    public double? ClearedAt { get; set; }
}

// MARK: - Cloud Drive Sync Wire Models (100% compatible with macOS / iPadOS baitizhan_sync_v1.json)

public sealed class CloudBankDto
{
    [JsonPropertyName("id")] public string Id { get; set; } = "";
    [JsonPropertyName("name")] public string Name { get; set; } = "";
    [JsonPropertyName("icon")] public string Icon { get; set; } = "book.closed";
    [JsonPropertyName("domainDescription")] public string DomainDescription { get; set; } = "";
    [JsonPropertyName("errorTaxonomy")] public List<string> ErrorTaxonomy { get; set; } = new();
    [JsonPropertyName("focusDimensions")] public string FocusDimensions { get; set; } = "";
    [JsonPropertyName("isBuiltIn")] public bool IsBuiltIn { get; set; }
    [JsonPropertyName("questionCount")] public int QuestionCount { get; set; }

    public static CloudBankDto FromLocal(CourseBank b) => new()
    {
        Id = b.Id,
        Name = b.Name,
        Icon = !string.IsNullOrWhiteSpace(b.SfIcon) ? b.SfIcon! : BankIconMapper.ToSfSymbol(b.Glyph),
        DomainDescription = b.DomainDescription,
        ErrorTaxonomy = new List<string>(b.ErrorTaxonomy),
        FocusDimensions = b.FocusDimensions,
        IsBuiltIn = b.IsBuiltIn,
        QuestionCount = b.QuestionCount
    };

    public CourseBank ToLocal() => new()
    {
        Id = Id,
        Name = Name,
        SfIcon = Icon,
        Glyph = BankIconMapper.ToGlyph(Icon),
        DomainDescription = DomainDescription,
        ErrorTaxonomy = new List<string>(ErrorTaxonomy),
        FocusDimensions = FocusDimensions,
        IsBuiltIn = IsBuiltIn,
        QuestionCount = QuestionCount
    };
}

public sealed class CloudBankStateDto
{
    [JsonPropertyName("history")] public Dictionary<int, StudyRecord> History { get; set; } = new();
    [JsonPropertyName("favorites")] public List<int> Favorites { get; set; } = new();
    [JsonPropertyName("mastered")] public List<int> Mastered { get; set; } = new();
    [JsonPropertyName("removedFromWrong")] public List<int>? RemovedFromWrong { get; set; }
    [JsonPropertyName("notes")] public Dictionary<int, string>? Notes { get; set; }
    [JsonPropertyName("lastAiReport")] public string LastAiReport { get; set; } = "";
    [JsonPropertyName("lastAiTime")] public string LastAiTime { get; set; } = "";
    [JsonPropertyName("updatedAt")] public double UpdatedAt { get; set; }
    [JsonPropertyName("clearedAt")] public double? ClearedAt { get; set; }
}

public sealed class CloudSyncSnapshotDto
{
    [JsonPropertyName("schemaVersion")] public int SchemaVersion { get; set; } = 1;
    [JsonPropertyName("updatedAt")] public double UpdatedAt { get; set; }
    [JsonPropertyName("deviceName")] public string DeviceName { get; set; } = "";
    [JsonPropertyName("banks")] public List<CloudBankDto> Banks { get; set; } = new();
    [JsonPropertyName("bankQuestions")] public Dictionary<string, List<Question>> BankQuestions { get; set; } = new();
    [JsonPropertyName("bankStates")] public Dictionary<string, CloudBankStateDto> BankStates { get; set; } = new();
    [JsonPropertyName("checkpoints")] public Dictionary<string, PracticeCheckpoint> Checkpoints { get; set; } = new();
    [JsonPropertyName("examRecords")] public Dictionary<string, List<ExamSessionRecord>>? ExamRecords { get; set; }
    [JsonPropertyName("deletedBanks")] public Dictionary<string, double>? DeletedBanks { get; set; }
    [JsonPropertyName("allShortAnswerMode")] public bool? AllShortAnswerMode { get; set; }
    [JsonPropertyName("shuffleOrder")] public bool? ShuffleOrder { get; set; }
}

// MARK: - Streaming Skill Protocol Parser (100% aligned with macOS / iPadOS version)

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

// MARK: - Fluent Design Adaptive Surface Palette (System / Dark / Light / Warm Beige Paper)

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
    public SolidColorBrush NoteFill { get; init; } = null!;
    public SolidColorBrush NoteBorder { get; init; } = null!;
    public SolidColorBrush NoteAccent { get; init; } = null!;

    private static SolidColorBrush B(byte a, byte r, byte g, byte b) => new(Color.FromArgb(a, r, g, b));

    public static AppThemeMode ResolveEffectiveMode(AppThemeMode mode)
    {
        if (mode != AppThemeMode.System) return mode;
        try
        {
            var uiSettings = new Windows.UI.ViewManagement.UISettings();
            var bg = uiSettings.GetColorValue(Windows.UI.ViewManagement.UIColorType.Background);
            var luminance = (0.299 * bg.R) + (0.587 * bg.G) + (0.114 * bg.B);
            return luminance < 128 ? AppThemeMode.Dark : AppThemeMode.Light;
        }
        catch
        {
            return Application.Current?.RequestedTheme == ApplicationTheme.Dark
                ? AppThemeMode.Dark
                : AppThemeMode.Light;
        }
    }

    public static ElementTheme ResolveElementTheme(AppThemeMode mode) => mode switch
    {
        AppThemeMode.System => ElementTheme.Default,
        AppThemeMode.Dark => ElementTheme.Dark,
        _ => ElementTheme.Light
    };

    public static SurfacePalette ForMode(AppThemeMode mode) => ResolveEffectiveMode(mode) switch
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
            OrangeText = B(255, 251, 146, 60),
            NoteFill = B(42, 245, 158, 11),
            NoteBorder = B(120, 245, 158, 11),
            NoteAccent = B(255, 251, 191, 36)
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
            OrangeText = B(255, 217, 119, 6),
            NoteFill = B(255, 254, 249, 231),
            NoteBorder = B(140, 217, 119, 6),
            NoteAccent = B(255, 180, 83, 9)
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
            OrangeText = B(255, 194, 102, 18),
            NoteFill = B(255, 250, 240, 208),
            NoteBorder = B(150, 194, 102, 18),
            NoteAccent = B(255, 166, 84, 12)
        }
    };
}
