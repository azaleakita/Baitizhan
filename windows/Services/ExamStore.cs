using System.Text.Json;
using AIExamSlash.Models;

namespace AIExamSlash.Services;

public sealed class ExamStore
{
    private static readonly JsonSerializerOptions JsonOpts = new()
    {
        WriteIndented = true,
        PropertyNameCaseInsensitive = true
    };

    public event Action? StateChanged;

    public AppPreferences Prefs { get; private set; } = new();
    public List<CourseBank> Banks { get; private set; } = new();
    public List<Question> AllQuestions { get; private set; } = new();
    public PerBankState BankState { get; private set; } = new();

    public bool IsAutoDiagnosing { get; private set; }
    public bool HasUnreadAiReport { get; set; }
    public string LastAutoAiError { get; set; } = "";
    public int WrongsSinceLastAi { get; private set; }
    public Dictionary<int, string> SingleMistakeCache { get; } = new();
    public Dictionary<int, List<CoachMessage>> QuestionChats { get; } = new();

    private string DataDir
    {
        get
        {
            var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
#if BLANK_EDITION
            var folder = "AIExamSlashBlank";
#else
            var folder = "AIExamSlash";
#endif
            var dir = Path.Combine(local, folder);
            Directory.CreateDirectory(dir);
            return dir;
        }
    }

    private string PrefsPath => Path.Combine(DataDir, "prefs.json");
    private string BanksPath => Path.Combine(DataDir, "banks.json");
    private string BankQuestionsPath(string bankId) => Path.Combine(DataDir, $"bank_{bankId}.json");
    private string BankStatePath(string bankId) => Path.Combine(DataDir, $"state_{bankId}.json");

    public bool HasValidApiKey => !string.IsNullOrWhiteSpace(Prefs.ApiKey);

    public CourseBank ActiveBank
    {
        get
        {
            var found = Banks.FirstOrDefault(b => b.Id == Prefs.ActiveBankId);
            if (found is not null) return found;
            if (Banks.Count > 0) return Banks[0];
#if BLANK_EDITION
            return CourseBank.EmptyPlaceholder;
#else
            return CourseBank.BuiltInAiIntro;
#endif
        }
    }

    public string RenderedSystemPrompt =>
        PromptTemplateEngine.Render(
            string.IsNullOrWhiteSpace(Prefs.SystemPrompt) ? PromptTemplateEngine.DefaultTemplate : Prefs.SystemPrompt,
            ActiveBank,
            ActiveChapters);

    public IReadOnlyList<ChapterMeta> ActiveChapters
    {
        get
        {
            var order = new List<string>();
            var labels = new Dictionary<string, string>();
            var counts = new Dictionary<string, int>();
            foreach (var q in AllQuestions)
            {
                var cid = string.IsNullOrWhiteSpace(q.ChapterId) ? "default" : q.ChapterId;
                if (!counts.ContainsKey(cid))
                {
                    order.Add(cid);
                    labels[cid] = string.IsNullOrWhiteSpace(q.ChapterLabel) ? "综合章节" : q.ChapterLabel;
                }
                counts[cid] = counts.GetValueOrDefault(cid) + 1;
            }
            string[] glyphs = { "\uE950", "\uE9D9", "\uE7B3", "\uE734", "\uE8EF", "\uE82D", "\uE968", "\uE8A5" };
            return order.Select((cid, idx) => new ChapterMeta
            {
                Id = cid,
                Label = labels[cid],
                Count = counts[cid],
                Glyph = glyphs[idx % glyphs.Length]
            }).ToList();
        }
    }

    public IReadOnlyList<Question> ActivePracticeQuestions =>
        AllQuestions.Where(q => !BankState.Mastered.Contains(q.Id)).ToList();

    public IReadOnlyList<Question> MasteredQuestions =>
        AllQuestions.Where(q => BankState.Mastered.Contains(q.Id)).ToList();

    public IReadOnlyList<Question> WrongQuestions =>
        AllQuestions.Where(q => IsWrongOrKey(q) && !BankState.Mastered.Contains(q.Id)).ToList();

    public IReadOnlyList<Question> FavoriteQuestions =>
        AllQuestions.Where(q => BankState.Favorites.Contains(q.Id)).ToList();

    public int TotalAttempts => BankState.History.Values.Sum(r => r.Attempts);

    public ExamStore()
    {
        LoadPrefs();
        LoadBanksCatalog();
        SelectBank(Prefs.ActiveBankId);
    }

    public void NotifyChanged() => StateChanged?.Invoke();

    private void LoadPrefs()
    {
        if (File.Exists(PrefsPath))
        {
            try
            {
                var loaded = JsonSerializer.Deserialize<AppPreferences>(File.ReadAllText(PrefsPath), JsonOpts);
                if (loaded is not null) Prefs = loaded;
            }
            catch { }
        }
        if (string.IsNullOrWhiteSpace(Prefs.SystemPrompt) || !Prefs.SystemPrompt.Contains("{{SUBJECT_NAME}}"))
        {
            Prefs.SystemPrompt = PromptTemplateEngine.DefaultTemplate;
        }
    }

    public void SavePrefs()
    {
        try { File.WriteAllText(PrefsPath, JsonSerializer.Serialize(Prefs, JsonOpts)); } catch { }
        NotifyChanged();
    }

    private void LoadBanksCatalog()
    {
        var loaded = new List<CourseBank>();
        if (File.Exists(BanksPath))
        {
            try
            {
                loaded = JsonSerializer.Deserialize<List<CourseBank>>(File.ReadAllText(BanksPath), JsonOpts) ?? new();
            }
            catch { }
        }
#if !BLANK_EDITION
        if (!loaded.Any(b => b.Id == CourseBank.BuiltInAiIntro.Id))
            loaded.Insert(0, CourseBank.BuiltInAiIntro);
#endif
        Banks = loaded;
        SaveBanksCatalog();
    }

    private void SaveBanksCatalog()
    {
        try { File.WriteAllText(BanksPath, JsonSerializer.Serialize(Banks, JsonOpts)); } catch { }
    }

    private void SaveCurrentBankState()
    {
        if (string.IsNullOrEmpty(Prefs.ActiveBankId)) return;
        try { File.WriteAllText(BankStatePath(Prefs.ActiveBankId), JsonSerializer.Serialize(BankState, JsonOpts)); } catch { }
    }

    public void SelectBank(string bankId)
    {
#if BLANK_EDITION
        if (Banks.Count == 0)
        {
            Prefs.ActiveBankId = "";
            AllQuestions = new();
            BankState = new();
            SingleMistakeCache.Clear();
            QuestionChats.Clear();
            WrongsSinceLastAi = 0;
            HasUnreadAiReport = false;
            LastAutoAiError = "";
            NotifyChanged();
            return;
        }
        var targetId = Banks.Any(b => b.Id == bankId) ? bankId : Banks[0].Id;
#else
        var targetId = Banks.Any(b => b.Id == bankId) ? bankId : CourseBank.BuiltInAiIntro.Id;
#endif
        Prefs.ActiveBankId = targetId;
        SavePrefs();

        AllQuestions = LoadQuestionsForBank(targetId);
        var bankMeta = Banks.FirstOrDefault(b => b.Id == targetId);
        if (bankMeta is not null && bankMeta.QuestionCount != AllQuestions.Count)
        {
            bankMeta.QuestionCount = AllQuestions.Count;
            SaveBanksCatalog();
        }

        BankState = LoadStateForBank(targetId);
        SingleMistakeCache.Clear();
        QuestionChats.Clear();
        WrongsSinceLastAi = 0;
        HasUnreadAiReport = false;
        LastAutoAiError = "";
        NotifyChanged();
    }

    private List<Question> LoadQuestionsForBank(string bankId)
    {
        var customPath = BankQuestionsPath(bankId);
        if (File.Exists(customPath))
        {
            try
            {
                return JsonSerializer.Deserialize<List<Question>>(File.ReadAllText(customPath), JsonOpts) ?? new();
            }
            catch { }
        }

        if (bankId == CourseBank.BuiltInAiIntro.Id)
        {
            var bundled = Path.Combine(AppContext.BaseDirectory, "Assets", "questions.json");
            if (File.Exists(bundled))
            {
                try
                {
                    return JsonSerializer.Deserialize<List<Question>>(File.ReadAllText(bundled), JsonOpts) ?? new();
                }
                catch { }
            }
        }
        return new();
    }

    private PerBankState LoadStateForBank(string bankId)
    {
        var path = BankStatePath(bankId);
        if (File.Exists(path))
        {
            try
            {
                return JsonSerializer.Deserialize<PerBankState>(File.ReadAllText(path), JsonOpts) ?? new();
            }
            catch { }
        }
        return new();
    }

    public void AddImportedBank(CourseBank bank, List<Question> questions, bool switchToIt = true)
    {
        bank.QuestionCount = questions.Count;
        File.WriteAllText(BankQuestionsPath(bank.Id), JsonSerializer.Serialize(questions, JsonOpts));
        Banks.Add(bank);
        SaveBanksCatalog();
        if (switchToIt) SelectBank(bank.Id);
        else NotifyChanged();
    }

    public void AppendQuestions(string bankId, List<Question> newQuestions)
    {
        var existing = LoadQuestionsForBank(bankId);
        var nextId = existing.Count > 0 ? existing.Max(q => q.Id) + 1 : 1;
        var seen = new HashSet<string>(existing.Select(q => q.Stem.Trim()));

        foreach (var q in newQuestions)
        {
            var stem = q.Stem.Trim();
            if (string.IsNullOrEmpty(stem) || !seen.Add(stem)) continue;
            q.Id = nextId;
            q.Num = nextId;
            existing.Add(q);
            nextId++;
        }

        File.WriteAllText(BankQuestionsPath(bankId), JsonSerializer.Serialize(existing, JsonOpts));
        var meta = Banks.FirstOrDefault(b => b.Id == bankId);
        if (meta is not null)
        {
            meta.QuestionCount = existing.Count;
            SaveBanksCatalog();
        }
        if (Prefs.ActiveBankId == bankId) AllQuestions = existing;
        NotifyChanged();
    }

    public void DeleteBank(string bankId)
    {
        var idx = Banks.FindIndex(b => b.Id == bankId);
        if (idx < 0 || Banks[idx].IsBuiltIn) return;
        Banks.RemoveAt(idx);
        SaveBanksCatalog();
        try { File.Delete(BankQuestionsPath(bankId)); } catch { }
        try { File.Delete(BankStatePath(bankId)); } catch { }

        if (Prefs.ActiveBankId == bankId)
        {
#if BLANK_EDITION
            SelectBank(Banks.FirstOrDefault()?.Id ?? "");
#else
            SelectBank(CourseBank.BuiltInAiIntro.Id);
#endif
        }
        else NotifyChanged();
    }

    public bool IsWrongOrKey(Question q) =>
        q.IsKey || (BankState.History.TryGetValue(q.Id, out var r) && r.Wrongs > 0);

    public int RemainingCountForChapter(string chId) =>
        ActivePracticeQuestions.Count(q => q.ChapterId == chId);

    public void ToggleFavorite(int qid)
    {
        if (!BankState.Favorites.Add(qid)) BankState.Favorites.Remove(qid);
        SaveCurrentBankState();
        NotifyChanged();
    }

    public void MarkMastered(int qid)
    {
        BankState.Mastered.Add(qid);
        SaveCurrentBankState();
        NotifyChanged();
    }

    public void UnmarkMastered(int qid)
    {
        BankState.Mastered.Remove(qid);
        SaveCurrentBankState();
        NotifyChanged();
    }

    public void RecordAttempt(Question q, bool isRight, string chosen)
    {
        if (!BankState.History.TryGetValue(q.Id, out var rec))
        {
            rec = new StudyRecord();
            BankState.History[q.Id] = rec;
        }
        rec.Attempts++;
        if (!isRight)
        {
            rec.Wrongs++;
            rec.LastWrongChoice = chosen;
            WrongsSinceLastAi++;
        }
        SaveCurrentBankState();
        NotifyChanged();

        if (!isRight && Prefs.AiProactiveEnabled && HasValidApiKey && WrongsSinceLastAi >= 3 && !IsAutoDiagnosing)
        {
            _ = RunDiagnosisInBackgroundAsync(markUnread: true);
        }
    }

    public void ClearCurrentBankHistory()
    {
        BankState = new PerBankState();
        SingleMistakeCache.Clear();
        QuestionChats.Clear();
        WrongsSinceLastAi = 0;
        HasUnreadAiReport = false;
        SaveCurrentBankState();
        NotifyChanged();
    }

    public string BuildDiagnosisPrompt()
    {
        var bank = ActiveBank;
        var chapters = ActiveChapters;
        var wrongs = WrongQuestions
            .OrderByDescending(q => BankState.History.TryGetValue(q.Id, out var r) ? r.Wrongs : 0)
            .ToList();

        var lines = new List<string>
        {
            "【科目与刷题概况】",
            $"- 科目名称：《{bank.Name}》",
            $"- 题库总题量：{AllQuestions.Count} 题",
            $"- 本机累计刷题次数：{TotalAttempts} 次",
            $"- 当前错题/薄弱标记总数：{wrongs.Count} 题",
            "",
            "【各章节错题分布】"
        };

        foreach (var ch in chapters)
        {
            var chQs = AllQuestions.Where(q => q.ChapterId == ch.Id).ToList();
            var chWr = chQs.Count(IsWrongOrKey);
            var pct = chQs.Count == 0 ? 0 : (int)Math.Round(chWr * 100.0 / chQs.Count);
            lines.Add($"- {ch.Label}：错题/重点 {chWr} / {chQs.Count} 题（{pct}%）");
        }

        var kpCounts = wrongs
            .GroupBy(q => string.IsNullOrWhiteSpace(q.KnowledgePoint) ? q.ChapterLabel : q.KnowledgePoint)
            .OrderByDescending(g => g.Count())
            .Take(8)
            .ToList();

        if (kpCounts.Count > 0)
        {
            lines.Add("");
            lines.Add("【高频错题知识点 Top】");
            foreach (var g in kpCounts) lines.Add($"- {g.Key}：{g.Count()} 题");
        }

        var sample = (wrongs.Count > 0 ? wrongs : AllQuestions).Take(15).ToList();
        lines.Add("");
        lines.Add(wrongs.Count == 0
            ? $"【题库抽样题目（当前尚未产生错题，共 {sample.Count} 题）】"
            : $"【最高频/最新错题样本（精选 {sample.Count} 题）】");

        for (var i = 0; i < sample.Count; i++)
        {
            var q = sample[i];
            var extra = BankState.History.TryGetValue(q.Id, out var r) && r.Wrongs > 0
                ? $"错{r.Wrongs}次，错选：{r.LastWrongChoice}"
                : (string.IsNullOrEmpty(q.Tag) ? "重点抽样" : q.Tag);
            var shortStem = q.Stem.Length > 72 ? q.Stem[..72] + "…" : q.Stem;
            lines.Add($"{i + 1}. [{q.ChapterLabel}|{q.KnowledgePoint}] {shortStem} -> 答：{q.Answer}（{extra}）");
        }

        lines.Add("");
        lines.Add("请严格按照 Skill 模板的 5 个标签块（[SUMMARY] / [ERROR_PIE] / [CHAPTER_RISK] / [CONFUSION] / [ACTION_PLAN]）流式输出结构化诊断数据，禁止输出 Markdown 表格和多余寒暄。");
        return string.Join("\n", lines);
    }

    public async Task RunDiagnosisInBackgroundAsync(bool markUnread = true)
    {
        if (IsAutoDiagnosing || !HasValidApiKey || AllQuestions.Count == 0) return;

        IsAutoDiagnosing = true;
        LastAutoAiError = "";
        NotifyChanged();

        var targetBankId = Prefs.ActiveBankId;
        var prompt = BuildDiagnosisPrompt();
        var sys = RenderedSystemPrompt;
        var url = Prefs.ApiUrl;
        var key = Prefs.ApiKey;
        var model = Prefs.ApiModel;

        var acc = new System.Text.StringBuilder();
        var lastPush = DateTime.MinValue;

        try
        {
            var finalResult = await AiService.StreamAsync(url, key, model, sys, prompt, chunk =>
            {
                acc.Append(chunk);
                var now = DateTime.UtcNow;
                if ((now - lastPush).TotalMilliseconds >= 85)
                {
                    lastPush = now;
                    if (Prefs.ActiveBankId == targetBankId)
                    {
                        BankState.LastAiReport = acc.ToString();
                        NotifyChanged();
                    }
                }
            }, maxTokens: 1800);

            var ts = DateTime.Now.ToString("yyyy-MM-dd HH:mm");
            var finalText = string.IsNullOrEmpty(finalResult) ? acc.ToString() : finalResult;

            if (Prefs.ActiveBankId == targetBankId)
            {
                BankState.LastAiReport = finalText;
                BankState.LastAiTime = ts;
                WrongsSinceLastAi = 0;
                HasUnreadAiReport = markUnread;
                SaveCurrentBankState();
            }
            else
            {
                var st = LoadStateForBank(targetBankId);
                st.LastAiReport = finalText;
                st.LastAiTime = ts;
                File.WriteAllText(BankStatePath(targetBankId), JsonSerializer.Serialize(st, JsonOpts));
            }
        }
        catch (Exception ex)
        {
            LastAutoAiError = $"AI 诊断失败：{ex.Message}";
        }
        finally
        {
            IsAutoDiagnosing = false;
            NotifyChanged();
        }
    }

    public async Task<string?> FetchSingleMistakeCoachAsync(Question q, string chosen, CancellationToken ct = default)
    {
        if (SingleMistakeCache.TryGetValue(q.Id, out var cached)) return cached;
        if (!Prefs.AiProactiveEnabled || !HasValidApiKey) return null;

        var optsText = string.Join(" | ", q.Options.Select(o => $"{o.Key}. {o.Text}"));
        var userMsg = $"""
题目（{q.ChapterLabel} · {q.Type}）：{q.Stem}
{(string.IsNullOrEmpty(optsText) ? "" : $"选项：{optsText}")}
学生误选：{chosen}
正确答案：{q.Answer}
请用2～3句简短中文直接点破：1）为什么会掉进这个错选坑；2）一句话记忆口诀。禁止寒暄和长篇大论。
""";
        try
        {
            var reply = await AiService.SendAsync(
                Prefs.ApiUrl, Prefs.ApiKey, Prefs.ApiModel,
                PromptTemplateEngine.RenderSingleCoachSystem(ActiveBank),
                userMsg, temperature: 0.3, maxTokens: 240, ct: ct);
            var cleaned = reply.Trim();
            if (!string.IsNullOrEmpty(cleaned))
            {
                SingleMistakeCache[q.Id] = cleaned;
                return cleaned;
            }
        }
        catch { }
        return null;
    }
}
