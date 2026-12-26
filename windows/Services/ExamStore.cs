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
    public event Action? CloudSyncApplied;

    public AppPreferences Prefs { get; private set; } = new();
    public List<CourseBank> Banks { get; private set; } = new();
    public List<Question> AllQuestions { get; private set; } = new();
    public PerBankState BankState { get; private set; } = new();
    public List<ExamSessionRecord> ExamRecords { get; private set; } = new();

    public bool IsAutoDiagnosing { get; private set; }
    public bool HasUnreadAiReport { get; set; }
    public string LastAutoAiError { get; set; } = "";
    public int WrongsSinceLastAi { get; private set; }
    public Dictionary<int, string> SingleMistakeCache { get; } = new();
    public Dictionary<int, List<CoachMessage>> QuestionChats { get; } = new();

    // 跨端云盘同步运行态
    public bool IsCloudSyncing { get; private set; }
    public string CloudSyncStatus { get; private set; } = "";
    public string CloudSyncError { get; private set; } = "";
    public bool IsCloudSyncConfigured => !string.IsNullOrWhiteSpace(Prefs.CloudSyncFolderPath);

    private Dictionary<string, PracticeCheckpoint> _checkpoints = new();
    private Dictionary<string, double> _deletedBanks = new();
    private FileSystemWatcher? _cloudWatcher;
    private CancellationTokenSource? _cloudPollCts;
    private CancellationTokenSource? _cloudDebounceCts;
    private DateTime? _lastObservedCloudWriteUtc;
    private DateTime _lastSelfWriteUtc = DateTime.MinValue;
    private bool _pendingCloudResync;
    private bool _isApplyingCloudSync;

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
    private string CheckpointsPath => Path.Combine(DataDir, "practice_checkpoints.json");
    private string DeletedBanksPath => Path.Combine(DataDir, "deleted_banks.json");
    private string BankQuestionsPath(string bankId) => Path.Combine(DataDir, $"bank_{bankId}.json");
    private string BankStatePath(string bankId) => Path.Combine(DataDir, $"state_{bankId}.json");
    private string ExamRecordsPath(string bankId) => Path.Combine(DataDir, $"exam_records_{bankId}.json");

    public double? AverageExamPercentage =>
        ExamRecords.Count == 0 ? null : ExamRecords.Average(r => r.Percentage);

    public List<ExamSessionRecord> LoadExamRecordsForBank(string bankId)
    {
        if (string.IsNullOrEmpty(bankId)) return new();
        var path = ExamRecordsPath(bankId);
        if (File.Exists(path))
        {
            try
            {
                var list = JsonSerializer.Deserialize<List<ExamSessionRecord>>(File.ReadAllText(path), JsonOpts) ?? new();
                return list.OrderBy(r => r.FinishedAt).ToList();
            }
            catch { }
        }
        return new();
    }

    public void SaveExamRecord(ExamSessionRecord record)
    {
        if (string.IsNullOrEmpty(record.BankId)) return;
        var list = record.BankId == Prefs.ActiveBankId ? new List<ExamSessionRecord>(ExamRecords) : LoadExamRecordsForBank(record.BankId);
        var idx = list.FindIndex(r => r.Id == record.Id);
        if (idx >= 0) list[idx] = record;
        else list.Add(record);
        list = list.OrderBy(r => r.FinishedAt).ToList();
        try { File.WriteAllText(ExamRecordsPath(record.BankId), JsonSerializer.Serialize(list, JsonOpts)); } catch { }
        if (record.BankId == Prefs.ActiveBankId)
        {
            ExamRecords = list;
            SaveCurrentBankState(touchTimestamp: true);
        }
        else
        {
            ScheduleCloudSyncPush();
        }
        NotifyChanged();
    }

    public void UpdateExamAiAnalysis(string recordId, string bankId, string analysis)
    {
        var list = bankId == Prefs.ActiveBankId ? new List<ExamSessionRecord>(ExamRecords) : LoadExamRecordsForBank(bankId);
        var idx = list.FindIndex(r => r.Id == recordId);
        if (idx < 0) return;
        list[idx].AiWeaknessAnalysis = analysis;
        try { File.WriteAllText(ExamRecordsPath(bankId), JsonSerializer.Serialize(list, JsonOpts)); } catch { }
        if (bankId == Prefs.ActiveBankId)
        {
            ExamRecords = list;
            SaveCurrentBankState(touchTimestamp: true);
        }
        else
        {
            ScheduleCloudSyncPush();
        }
        NotifyChanged();
    }

    public void DeleteExamRecord(string id)
    {
        if (string.IsNullOrEmpty(Prefs.ActiveBankId)) return;
        ExamRecords.RemoveAll(r => r.Id == id);
        try { File.WriteAllText(ExamRecordsPath(Prefs.ActiveBankId), JsonSerializer.Serialize(ExamRecords, JsonOpts)); } catch { }
        SaveCurrentBankState(touchTimestamp: true);
        NotifyChanged();
    }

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

    public string GetWrongTierKey(int questionId)
    {
        if (!BankState.History.TryGetValue(questionId, out var r) || r.Attempts <= 0) return "0:0";
        return $"{r.Attempts}:{r.Wrongs}";
    }

    public string FormatWrongTierLabel(string key)
    {
        if (string.IsNullOrEmpty(key) || key == "ALL") return "全部错题";
        if (key == "0:0") return "重点未刷";
        var parts = key.Split(':');
        return parts.Length == 2 ? $"做 {parts[0]} 错 {parts[1]}" : key;
    }

    public int GetWrongTierSeverity(int questionId)
    {
        if (!BankState.History.TryGetValue(questionId, out var r) || r.Attempts <= 0) return 0;
        if (r.Wrongs >= 3 || (r.Wrongs >= 2 && r.Wrongs == r.Attempts)) return 3;
        if (r.Wrongs >= 2 || (r.Attempts == 1 && r.Wrongs == 1)) return 2;
        return 1;
    }

    public bool MatchesWrongTier(int questionId, string tierKey)
    {
        if (string.IsNullOrEmpty(tierKey) || tierKey == "ALL") return true;
        return GetWrongTierKey(questionId) == tierKey;
    }

    public IReadOnlyList<WrongTierBucket> GetWrongTierBuckets(IEnumerable<Question> questions)
    {
        var counts = new Dictionary<string, (int Attempts, int Wrongs, int Count)>();
        foreach (var q in questions)
        {
            var has = BankState.History.TryGetValue(q.Id, out var r) && r.Attempts > 0;
            var a = has ? r!.Attempts : 0;
            var w = has ? r!.Wrongs : 0;
            var key = $"{a}:{w}";
            if (counts.TryGetValue(key, out var existing))
                counts[key] = (a, w, existing.Count + 1);
            else
                counts[key] = (a, w, 1);
        }
        var list = counts.Values
            .Select(v => new WrongTierBucket { Attempts = v.Attempts, Wrongs = v.Wrongs, Count = v.Count })
            .ToList();
        list.Sort(WrongTierBucket.CompareSeverity);
        return list;
    }

    public int WrongTierCount => GetWrongTierBuckets(WrongQuestions).Count;

    public int CompareWrongSeverity(Question a, Question b)
    {
        var hasA = BankState.History.TryGetValue(a.Id, out var ra) && ra.Attempts > 0;
        var hasB = BankState.History.TryGetValue(b.Id, out var rb) && rb.Attempts > 0;
        var aa = hasA ? ra!.Attempts : 0;
        var aw = hasA ? ra!.Wrongs : 0;
        var ba = hasB ? rb!.Attempts : 0;
        var bw = hasB ? rb!.Wrongs : 0;
        if ((aa > 0) != (ba > 0)) return aa > 0 ? -1 : 1;
        var leftRate = aw * ba;
        var rightRate = bw * aa;
        if (leftRate != rightRate) return rightRate.CompareTo(leftRate);
        if (aw != bw) return bw.CompareTo(aw);
        if (aa != ba) return ba.CompareTo(aa);
        return a.Id.CompareTo(b.Id);
    }

    public IReadOnlyList<Question> FavoriteQuestions =>
        AllQuestions.Where(q => BankState.Favorites.Contains(q.Id)).ToList();

    public IReadOnlyList<Question> NotedQuestions =>
        AllQuestions.Where(q => HasNote(q.Id)).ToList();

    public int TotalAttempts => BankState.History.Values.Sum(r => r.Attempts);

    public ExamStore()
    {
        LoadPrefs();
        LoadCheckpoints();
        LoadDeletedBanks();
        LoadBanksCatalog();
        SelectBank(Prefs.ActiveBankId);
    }

    public void NotifyChanged() => StateChanged?.Invoke();

    private static double UnixNow() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;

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

    public void SavePrefs(bool notify = true)
    {
        try { File.WriteAllText(PrefsPath, JsonSerializer.Serialize(Prefs, JsonOpts)); } catch { }
        if (notify) NotifyChanged();
    }

    private void LoadCheckpoints()
    {
        if (File.Exists(CheckpointsPath))
        {
            try
            {
                _checkpoints = JsonSerializer.Deserialize<Dictionary<string, PracticeCheckpoint>>(File.ReadAllText(CheckpointsPath), JsonOpts) ?? new();
            }
            catch { _checkpoints = new(); }
        }
    }

    private void SaveCheckpointsToDisk()
    {
        try { File.WriteAllText(CheckpointsPath, JsonSerializer.Serialize(_checkpoints, JsonOpts)); } catch { }
    }

    public PracticeCheckpoint? GetPracticeCheckpoint(string scopeKey) =>
        _checkpoints.TryGetValue(scopeKey, out var cp) ? cp : null;

    public void SavePracticeCheckpoint(string scopeKey, PracticeCheckpoint cp)
    {
        cp.UpdatedAt = UnixNow();
        _checkpoints[scopeKey] = cp;
        SaveCheckpointsToDisk();
        ScheduleCloudSyncPush();
    }

    public void ClearPracticeCheckpoint(string scopeKey)
    {
        if (_checkpoints.Remove(scopeKey))
        {
            SaveCheckpointsToDisk();
            ScheduleCloudSyncPush();
        }
    }

    private void RemovePracticeCheckpointsForBank(string bankId)
    {
        var prefix = $"{bankId}|";
        var keys = _checkpoints.Keys.Where(k => k.StartsWith(prefix, StringComparison.Ordinal)).ToList();
        if (keys.Count == 0) return;
        foreach (var k in keys) _checkpoints.Remove(k);
        SaveCheckpointsToDisk();
    }

    private void LoadDeletedBanks()
    {
        if (File.Exists(DeletedBanksPath))
        {
            try
            {
                _deletedBanks = JsonSerializer.Deserialize<Dictionary<string, double>>(File.ReadAllText(DeletedBanksPath), JsonOpts) ?? new();
            }
            catch { _deletedBanks = new(); }
        }
    }

    private void SaveDeletedBanks()
    {
        try { File.WriteAllText(DeletedBanksPath, JsonSerializer.Serialize(_deletedBanks, JsonOpts)); } catch { }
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

    private void SaveCurrentBankState(bool touchTimestamp = true)
    {
        if (string.IsNullOrEmpty(Prefs.ActiveBankId)) return;
        if (touchTimestamp) BankState.UpdatedAt = UnixNow();
        try { File.WriteAllText(BankStatePath(Prefs.ActiveBankId), JsonSerializer.Serialize(BankState, JsonOpts)); } catch { }
        if (touchTimestamp) ScheduleCloudSyncPush();
    }

    public void SelectBank(string bankId)
    {
#if BLANK_EDITION
        if (Banks.Count == 0)
        {
            Prefs.ActiveBankId = "";
            AllQuestions = new();
            BankState = new();
            ExamRecords = new();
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
        SavePrefs(notify: false);

        AllQuestions = LoadQuestionsForBank(targetId);
        var bankMeta = Banks.FirstOrDefault(b => b.Id == targetId);
        if (bankMeta is not null && bankMeta.QuestionCount != AllQuestions.Count)
        {
            bankMeta.QuestionCount = AllQuestions.Count;
            SaveBanksCatalog();
        }

        BankState = LoadStateForBank(targetId);
        BankState.Notes ??= new Dictionary<int, string>();
        BankState.RemovedFromWrong ??= new HashSet<int>();
        ExamRecords = LoadExamRecordsForBank(targetId);
        SingleMistakeCache.Clear();
        QuestionChats.Clear();
        WrongsSinceLastAi = 0;
        HasUnreadAiReport = false;
        LastAutoAiError = "";
        NotifyChanged();
    }

    public List<Question> LoadQuestionsForBank(string bankId)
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
                var st = JsonSerializer.Deserialize<PerBankState>(File.ReadAllText(path), JsonOpts) ?? new();
                st.Notes ??= new Dictionary<int, string>();
                st.RemovedFromWrong ??= new HashSet<int>();
                return st;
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
        if (_deletedBanks.Remove(bank.Id)) SaveDeletedBanks();

        var st = LoadStateForBank(bank.Id);
        st.UpdatedAt = UnixNow();
        try { File.WriteAllText(BankStatePath(bank.Id), JsonSerializer.Serialize(st, JsonOpts)); } catch { }

        if (switchToIt) SelectBank(bank.Id);
        else NotifyChanged();
        ScheduleCloudSyncPush();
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
        if (Prefs.ActiveBankId == bankId)
        {
            AllQuestions = existing;
            SaveCurrentBankState(touchTimestamp: true);
        }
        else
        {
            var st = LoadStateForBank(bankId);
            st.UpdatedAt = UnixNow();
            try { File.WriteAllText(BankStatePath(bankId), JsonSerializer.Serialize(st, JsonOpts)); } catch { }
            ScheduleCloudSyncPush();
        }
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
        try { File.Delete(ExamRecordsPath(bankId)); } catch { }
        RemovePracticeCheckpointsForBank(bankId);
        _deletedBanks[bankId] = UnixNow();
        SaveDeletedBanks();

        if (Prefs.ActiveBankId == bankId)
        {
#if BLANK_EDITION
            SelectBank(Banks.FirstOrDefault()?.Id ?? "");
#else
            SelectBank(CourseBank.BuiltInAiIntro.Id);
#endif
        }
        else NotifyChanged();
        ScheduleCloudSyncPush();
    }

    public bool IsWrongOrKey(Question q)
    {
        if (BankState.RemovedFromWrong.Contains(q.Id)) return false;
        return q.IsKey || (BankState.History.TryGetValue(q.Id, out var r) && r.Wrongs > 0);
    }

    /// <summary>将单道错题移出错题本（保留题库与历史答题次数，再次答错会自动重新收录）</summary>
    public void RemoveFromWrong(int qid)
    {
        if (string.IsNullOrEmpty(Prefs.ActiveBankId)) return;
        BankState.RemovedFromWrong.Add(qid);
        SaveCurrentBankState(touchTimestamp: true);
        NotifyChanged();
    }

    /// <summary>重置当前科目的错题本（将当前全部错题移出错题本，保留题库与历史答题统计）</summary>
    public void ResetWrongBook()
    {
        if (string.IsNullOrEmpty(Prefs.ActiveBankId)) return;
        foreach (var q in AllQuestions)
        {
            if (q.IsKey || (BankState.History.TryGetValue(q.Id, out var r) && r.Wrongs > 0))
                BankState.RemovedFromWrong.Add(q.Id);
        }
        ClearPracticeCheckpoint($"{Prefs.ActiveBankId}|{ActiveBank.Name} · 错题本");
        SaveCurrentBankState(touchTimestamp: true);
        NotifyChanged();
    }

    public int RemainingCountForChapter(string chId) =>
        ActivePracticeQuestions.Count(q => q.ChapterId == chId);

    public bool HasFrequencyTags =>
        AllQuestions.Any(q => q.FrequencyLevel is not null);

    public int TotalCountForFrequency(string freq) =>
        AllQuestions.Count(q => q.MatchesFrequency(freq));

    public int RemainingCountForFrequency(string freq) =>
        ActivePracticeQuestions.Count(q => q.MatchesFrequency(freq));

    public List<Question> PracticeQuestionsForFrequency(string freq) =>
        ActivePracticeQuestions.Where(q => q.MatchesFrequency(freq)).ToList();

    // MARK: - Per-Question Notes

    public string GetNote(int qid) =>
        BankState.Notes.TryGetValue(qid, out var text) ? text : "";

    public bool HasNote(int qid) =>
        BankState.Notes.TryGetValue(qid, out var text) && !string.IsNullOrWhiteSpace(text);

    public void SaveNote(int qid, string text)
    {
        var trimmed = (text ?? "").Trim();
        if (string.IsNullOrEmpty(trimmed))
        {
            if (!BankState.Notes.Remove(qid)) return;
        }
        else
        {
            if (BankState.Notes.TryGetValue(qid, out var old) && old == text) return;
            BankState.Notes[qid] = text;
        }
        SaveCurrentBankState(touchTimestamp: true);
        NotifyChanged();
    }

    // MARK: - Study Actions

    public void ToggleFavorite(int qid)
    {
        if (!BankState.Favorites.Add(qid)) BankState.Favorites.Remove(qid);
        SaveCurrentBankState(touchTimestamp: true);
        NotifyChanged();
    }

    public void MarkMastered(int qid)
    {
        BankState.Mastered.Add(qid);
        SaveCurrentBankState(touchTimestamp: true);
        NotifyChanged();
    }

    public void UnmarkMastered(int qid)
    {
        BankState.Mastered.Remove(qid);
        SaveCurrentBankState(touchTimestamp: true);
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
            BankState.RemovedFromWrong.Remove(q.Id);
        }
        SaveCurrentBankState(touchTimestamp: true);
        NotifyChanged();

        if (!isRight && Prefs.AiProactiveEnabled && HasValidApiKey && WrongsSinceLastAi >= 3 && !IsAutoDiagnosing)
        {
            _ = RunDiagnosisInBackgroundAsync(markUnread: true);
        }
    }

    public void ClearCurrentBankHistory()
    {
        var preservedNotes = new Dictionary<int, string>(BankState.Notes);
        var now = UnixNow();
        BankState = new PerBankState
        {
            Notes = preservedNotes,
            UpdatedAt = now,
            ClearedAt = now
        };
        SingleMistakeCache.Clear();
        QuestionChats.Clear();
        WrongsSinceLastAi = 0;
        HasUnreadAiReport = false;
        RemovePracticeCheckpointsForBank(Prefs.ActiveBankId);
        SaveCurrentBankState(touchTimestamp: false);
        ScheduleCloudSyncPush();
        NotifyChanged();
    }

    // MARK: - Cloud Drive Bidirectional Sync (iCloud Drive / OneDrive / Shared Folder)

    public void BindCloudSyncFolder(string folderPath)
    {
        if (string.IsNullOrWhiteSpace(folderPath) || !Directory.Exists(folderPath))
        {
            CloudSyncError = "选中的同步目录不存在。";
            NotifyChanged();
            return;
        }
        Prefs.CloudSyncFolderPath = folderPath;
        Prefs.CloudSyncFolderName = Path.GetFileName(folderPath.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
        if (string.IsNullOrWhiteSpace(Prefs.CloudSyncFolderName)) Prefs.CloudSyncFolderName = folderPath;
        SavePrefs(notify: false);

        CloudSyncError = "";
        _lastObservedCloudWriteUtc = null;
        CloudSyncStatus = $"已绑定目录「{Prefs.CloudSyncFolderName}」，正在首次双向同步…";
        NotifyChanged();

        StartCloudSyncMonitoring();
        _ = SyncWithCloudDriveAsync("bind");
    }

    public void UnbindCloudSyncFolder()
    {
        StopCloudSyncMonitoring();
        _cloudDebounceCts?.Cancel();
        Prefs.CloudSyncFolderPath = "";
        Prefs.CloudSyncFolderName = "";
        SavePrefs(notify: false);
        CloudSyncStatus = "";
        CloudSyncError = "";
        _lastObservedCloudWriteUtc = null;
        NotifyChanged();
    }

    public void StartCloudSyncMonitoring()
    {
        StopCloudSyncMonitoring();
        if (!IsCloudSyncConfigured || !Prefs.CloudAutoSyncEnabled) return;
        if (!Directory.Exists(Prefs.CloudSyncFolderPath)) return;

        try
        {
            var watcher = new FileSystemWatcher(Prefs.CloudSyncFolderPath, CloudDriveSyncService.SyncFileName)
            {
                NotifyFilter = NotifyFilters.LastWrite | NotifyFilters.FileName | NotifyFilters.CreationTime | NotifyFilters.Size,
                EnableRaisingEvents = true
            };
            FileSystemEventHandler handler = (_, _) => OnExternalCloudChangeDetected();
            RenamedEventHandler renameHandler = (_, _) => OnExternalCloudChangeDetected();
            watcher.Changed += handler;
            watcher.Created += handler;
            watcher.Renamed += renameHandler;
            _cloudWatcher = watcher;
        }
        catch { }

        // 18 秒低频兜底检查 mtime，无变更不读写
        _cloudPollCts = new CancellationTokenSource();
        var ct = _cloudPollCts.Token;
        _ = Task.Run(async () =>
        {
            while (!ct.IsCancellationRequested)
            {
                try { await Task.Delay(18_000, ct); } catch { break; }
                if (ct.IsCancellationRequested) break;
                if (!IsCloudSyncConfigured || !Prefs.CloudAutoSyncEnabled || IsCloudSyncing) continue;
                if ((DateTime.UtcNow - _lastSelfWriteUtc).TotalSeconds < 3.0) continue;

                var filePath = Path.Combine(Prefs.CloudSyncFolderPath, CloudDriveSyncService.SyncFileName);
                if (!File.Exists(filePath)) continue;
                var writeUtc = File.GetLastWriteTimeUtc(filePath);
                if (_lastObservedCloudWriteUtc is null || (writeUtc - _lastObservedCloudWriteUtc.Value).TotalSeconds > 0.5)
                {
                    _ = SyncWithCloudDriveAsync("poll");
                }
            }
        }, ct);
    }

    public void StopCloudSyncMonitoring()
    {
        if (_cloudWatcher is not null)
        {
            try { _cloudWatcher.EnableRaisingEvents = false; _cloudWatcher.Dispose(); } catch { }
            _cloudWatcher = null;
        }
        _cloudPollCts?.Cancel();
        _cloudPollCts = null;
    }

    private void OnExternalCloudChangeDetected()
    {
        if ((DateTime.UtcNow - _lastSelfWriteUtc).TotalSeconds < 2.5) return;
        if (!IsCloudSyncConfigured || !Prefs.CloudAutoSyncEnabled || IsCloudSyncing) return;
        _ = SyncWithCloudDriveAsync("cloud-change");
    }

    public void ScheduleCloudSyncPush()
    {
        if (!IsCloudSyncConfigured || !Prefs.CloudAutoSyncEnabled || _isApplyingCloudSync) return;
        _cloudDebounceCts?.Cancel();
        _cloudDebounceCts = new CancellationTokenSource();
        var ct = _cloudDebounceCts.Token;
        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(2000, ct);
                if (!ct.IsCancellationRequested)
                    await SyncWithCloudDriveAsync("auto-push");
            }
            catch { }
        }, ct);
    }

    public async Task SyncWithCloudDriveAsync(string trigger = "manual")
    {
        if (!IsCloudSyncConfigured) return;
        if (IsCloudSyncing)
        {
            _pendingCloudResync = true;
            return;
        }

        IsCloudSyncing = true;
        CloudSyncError = "";
        if (trigger == "manual") CloudSyncStatus = "正在与云盘目录同步…";
        NotifyChanged();

        var folder = Prefs.CloudSyncFolderPath;
        var localSnapshot = BuildLocalCloudSnapshot();

        try
        {
            var outcome = await Task.Run(() => CloudDriveSyncService.PerformSync(folder, localSnapshot));

            if (outcome.DidWriteCloud) _lastSelfWriteUtc = DateTime.UtcNow;
            if (outcome.FinalWriteUtc is not null) _lastObservedCloudWriteUtc = outcome.FinalWriteUtc;

            ApplyMergedCloudSnapshot(outcome.Merged, outcome.LocalIdRemap, outcome.HadRemoteChanges);
            IsCloudSyncing = false;

            var nowStr = DateTime.Now.ToString("HH:mm:ss");
            var myDev = Environment.MachineName;
            if (!string.IsNullOrWhiteSpace(outcome.RemoteDevice) && outcome.RemoteDevice != myDev)
                CloudSyncStatus = $"同步完成 · {nowStr}（已与 {outcome.RemoteDevice} 合并，共 {outcome.Merged.Banks.Count} 个科目）";
            else
                CloudSyncStatus = $"同步完成 · {nowStr}（共 {outcome.Merged.Banks.Count} 个科目）";
            NotifyChanged();

            if (_pendingCloudResync)
            {
                _pendingCloudResync = false;
                _ = SyncWithCloudDriveAsync("pending");
            }
        }
        catch (Exception ex)
        {
            IsCloudSyncing = false;
            _pendingCloudResync = false;
            CloudSyncError = $"同步失败：{ex.Message}";
            NotifyChanged();
        }
    }

    private CloudSyncSnapshotDto BuildLocalCloudSnapshot()
    {
        var qsMap = new Dictionary<string, List<Question>>();
        var stateMap = new Dictionary<string, CloudBankStateDto>();
        var examMap = new Dictionary<string, List<ExamSessionRecord>>();

        foreach (var b in Banks)
        {
            var qs = (b.Id == Prefs.ActiveBankId && AllQuestions.Count > 0) ? AllQuestions : LoadQuestionsForBank(b.Id);
            qsMap[b.Id] = qs;
            var recs = b.Id == Prefs.ActiveBankId ? new List<ExamSessionRecord>(ExamRecords) : LoadExamRecordsForBank(b.Id);
            if (recs.Count > 0) examMap[b.Id] = recs;
            var st = b.Id == Prefs.ActiveBankId ? BankState : LoadStateForBank(b.Id);
            stateMap[b.Id] = new CloudBankStateDto
            {
                History = new Dictionary<int, StudyRecord>(st.History),
                Favorites = st.Favorites.OrderBy(x => x).ToList(),
                Mastered = st.Mastered.OrderBy(x => x).ToList(),
                RemovedFromWrong = (st.RemovedFromWrong ?? new HashSet<int>()).OrderBy(x => x).ToList(),
                Notes = new Dictionary<int, string>(st.Notes ?? new Dictionary<int, string>()),
                LastAiReport = st.LastAiReport,
                LastAiTime = st.LastAiTime,
                UpdatedAt = st.UpdatedAt,
                ClearedAt = st.ClearedAt
            };
        }

        return new CloudSyncSnapshotDto
        {
            SchemaVersion = 1,
            UpdatedAt = UnixNow(),
            DeviceName = Environment.MachineName,
            Banks = Banks.Select(CloudBankDto.FromLocal).ToList(),
            BankQuestions = qsMap,
            BankStates = stateMap,
            Checkpoints = new Dictionary<string, PracticeCheckpoint>(_checkpoints),
            ExamRecords = examMap.Count > 0 ? examMap : null,
            DeletedBanks = _deletedBanks.Count > 0 ? new Dictionary<string, double>(_deletedBanks) : null,
            AllShortAnswerMode = Prefs.AllShortAnswerMode,
            ShuffleOrder = Prefs.ShuffleOrder
        };
    }

    private void ApplyMergedCloudSnapshot(
        CloudSyncSnapshotDto merged,
        Dictionary<string, string> localIdRemap,
        bool remoteUpdated)
    {
        if (!remoteUpdated) return;
        _isApplyingCloudSync = true;
        try
        {
            var oldIds = new HashSet<string>(Banks.Select(b => b.Id));
            var newBanks = merged.Banks.Select(b => b.ToLocal()).ToList();
            var newIds = new HashSet<string>(newBanks.Select(b => b.Id));

            if (merged.DeletedBanks is not null)
            {
                _deletedBanks = new Dictionary<string, double>(merged.DeletedBanks);
                SaveDeletedBanks();
            }

            foreach (var obsoleteId in oldIds.Except(newIds))
            {
                try { File.Delete(BankQuestionsPath(obsoleteId)); } catch { }
                try { File.Delete(BankStatePath(obsoleteId)); } catch { }
                try { File.Delete(ExamRecordsPath(obsoleteId)); } catch { }
            }

            Banks = newBanks;
            SaveBanksCatalog();

            foreach (var (bid, qs) in merged.BankQuestions)
            {
                try { File.WriteAllText(BankQuestionsPath(bid), JsonSerializer.Serialize(qs, JsonOpts)); } catch { }
            }

            foreach (var (bid, dto) in merged.BankStates)
            {
                var st = new PerBankState
                {
                    History = new Dictionary<int, StudyRecord>(dto.History),
                    Favorites = new HashSet<int>(dto.Favorites),
                    Mastered = new HashSet<int>(dto.Mastered),
                    RemovedFromWrong = new HashSet<int>(dto.RemovedFromWrong ?? new List<int>()),
                    Notes = new Dictionary<int, string>(dto.Notes ?? new Dictionary<int, string>()),
                    LastAiReport = dto.LastAiReport,
                    LastAiTime = dto.LastAiTime,
                    UpdatedAt = dto.UpdatedAt,
                    ClearedAt = dto.ClearedAt
                };
                try { File.WriteAllText(BankStatePath(bid), JsonSerializer.Serialize(st, JsonOpts)); } catch { }
            }

            _checkpoints = new Dictionary<string, PracticeCheckpoint>(merged.Checkpoints);
            SaveCheckpointsToDisk();

            foreach (var b in newBanks)
            {
                if (merged.ExamRecords is not null && merged.ExamRecords.TryGetValue(b.Id, out var recs) && recs.Count > 0)
                {
                    try { File.WriteAllText(ExamRecordsPath(b.Id), JsonSerializer.Serialize(recs, JsonOpts)); } catch { }
                }
            }

            var remappedActive = localIdRemap.GetValueOrDefault(Prefs.ActiveBankId, Prefs.ActiveBankId);
            var targetId = Banks.Any(b => b.Id == remappedActive) ? remappedActive : (Banks.FirstOrDefault()?.Id ?? "");
            SelectBank(targetId);
            CloudSyncApplied?.Invoke();
        }
        finally
        {
            _isApplyingCloudSync = false;
        }
    }

    // MARK: - AI Diagnosis & Single Mistake Coach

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
                SaveCurrentBankState(touchTimestamp: true);
            }
            else
            {
                var st = LoadStateForBank(targetBankId);
                st.LastAiReport = finalText;
                st.LastAiTime = ts;
                st.UpdatedAt = UnixNow();
                File.WriteAllText(BankStatePath(targetBankId), JsonSerializer.Serialize(st, JsonOpts));
                ScheduleCloudSyncPush();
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
题目（{q.ChapterLabel} · {q.EffectiveType(Prefs.AllShortAnswerMode)}）：{q.Stem}
{(string.IsNullOrEmpty(optsText) ? "" : $"选项：{optsText}")}
学生作答：{chosen}
正确答案：{q.EffectiveAnswer(Prefs.AllShortAnswerMode)}
请用2～3句简短中文直接点破：1）为什么会掉进这个错选/漏答坑；2）一句话记忆口诀。禁止寒暄和长篇大论。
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
