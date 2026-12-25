using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Navigation;
using Windows.UI;
using AIExamSlash.Models;
using AIExamSlash.Services;

namespace AIExamSlash.Pages;

public sealed partial class ExamModePage : Page
{
    private static readonly string[] AllTypeOrder = { "单选题", "多选题", "判断题", "填空题", "简答题" };
    private static readonly Dictionary<string, double> DefaultPoints = new()
    {
        ["单选题"] = 2.0, ["多选题"] = 3.0, ["判断题"] = 1.0, ["填空题"] = 2.0, ["简答题"] = 5.0
    };

    private string _selectedChapterId = "ALL";
    private string _selectedFrequency = "ALL";
    private bool _suppressFreqEvents;
    private readonly HashSet<string> _enabledTypes = new() { "单选题", "多选题", "判断题" };
    private readonly Dictionary<string, int> _typeCounts = new();
    private readonly Dictionary<string, double> _typePoints = new(DefaultPoints);

    private List<Question> _examQuestions = new();
    private Dictionary<int, double> _examQuestionScores = new();
    private bool _autoBalance100 = true;
    private int _currentIdx;
    private readonly Dictionary<int, string> _singleAnswers = new();
    private readonly Dictionary<int, HashSet<string>> _multiAnswers = new();
    private readonly Dictionary<int, string> _textAnswers = new();
    private Dictionary<string, int> _pendingTypeConfig = new();
    private List<ExamAnswerRecord> _pendingAnswers = new();
    private DateTimeOffset _examStartedAt;
    private DateTimeOffset _pendingFinishedAt;
    private int _timeLimitMinutes;
    private DispatcherTimer? _timer;
    private bool _suppressTextEvents;
    private (int Qid, string Key, DateTime At)? _lastSingleTap;

    private ExamSessionRecord? _activeResult;
    private bool _openedFromHistory;
    private string _reviewFilter = "ALL";
    private bool _aiRunning;

    private SurfacePalette Palette => SurfacePalette.ForMode(App.Store.Prefs.ThemeMode);

    public ExamModePage()
    {
        this.InitializeComponent();
        TimeLimitCombo.SelectedIndex = 0;
    }

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        if (e.Parameter is ExamSessionRecord historical)
        {
            _openedFromHistory = true;
            _activeResult = historical;
            ShowPhase("result");
            RenderResultReview();
            return;
        }
        _openedFromHistory = false;
        ShowPhase("setup");
        InitSetupUI();
    }

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        base.OnNavigatedFrom(e);
        StopTimer();
    }

    private void ShowPhase(string phase)
    {
        PageRoot.Background = Palette.Canvas;
        SetupView.Visibility = phase == "setup" ? Visibility.Visible : Visibility.Collapsed;
        TakingView.Visibility = phase == "taking" ? Visibility.Visible : Visibility.Collapsed;
        SubjectiveView.Visibility = phase == "subjective" ? Visibility.Visible : Visibility.Collapsed;
        ResultReviewView.Visibility = phase == "result" ? Visibility.Visible : Visibility.Collapsed;
    }

    private List<Question> ChapterPoolQuestions() =>
        _selectedChapterId == "ALL"
            ? App.Store.AllQuestions
            : App.Store.AllQuestions.Where(q => q.ChapterId == _selectedChapterId).ToList();

    private List<Question> PoolQuestions()
    {
        var baseList = ChapterPoolQuestions();
        if (_selectedFrequency == "ALL" || !App.Store.HasFrequencyTags) return baseList;
        return baseList.Where(q => q.MatchesFrequency(_selectedFrequency)).ToList();
    }

    private int AvailableCount(string type) => PoolQuestions().Count(q => q.Type == type);
    private List<string> AvailableTypes() => AllTypeOrder.Where(t => AvailableCount(t) > 0).ToList();

    // MARK: - Phase 1: Setup

    private void InitSetupUI()
    {
        var store = App.Store;
        var pal = Palette;
        PageRoot.Background = pal.Canvas;
        foreach (var card in new[] { PresetCard, TypeConfigCard, OptionsCard, SummaryStartCard })
        {
            card.Background = pal.CardFill;
            card.BorderBrush = pal.CardBorder;
        }

        ChapterScopeCombo.Items.Clear();
        ChapterScopeCombo.Items.Add(new ComboBoxItem { Content = $"全部章节（{store.AllQuestions.Count} 题）", Tag = "ALL" });
        foreach (var ch in store.ActiveChapters)
            ChapterScopeCombo.Items.Add(new ComboBoxItem { Content = $"{ch.Label}（{ch.Count} 题）", Tag = ch.Id });
        ChapterScopeCombo.SelectedIndex = 0;
        _selectedChapterId = "ALL";
        _selectedFrequency = "ALL";
        RefreshFrequencyCombo();

        var avail = AvailableTypes();
        if (!_enabledTypes.Any(avail.Contains))
        {
            _enabledTypes.Clear();
            foreach (var t in avail) _enabledTypes.Add(t);
        }
        if (ConfiguredTotalCount() == 0)
            ApplyPreset(Math.Min(30, PoolQuestions().Count));

        RenderSetupRows();
    }

    private void RenderSetupRows()
    {
        var store = App.Store;
        var pal = Palette;
        var pool = PoolQuestions();
        SetupSubtitleText.Text = $"当前科目：《{store.ActiveBank.Name}》 · 可用题池 {pool.Count} 题 · 考试期间隐藏答案与解析";
        GoHistoryTopBtn.Content = store.ExamRecords.Count > 0 ? $"考试记录（{store.ExamRecords.Count}）" : "考试记录与折线图";

        TypeRowsPanel.Children.Clear();
        var availTypes = AvailableTypes();
        if (availTypes.Count == 0)
        {
            TypeRowsPanel.Children.Add(new TextBlock { Text = "当前题库为空，请先前往「导入题库」。", Foreground = pal.TextSecondary });
        }
        else
        {
            foreach (var t in availTypes)
            {
                var capturedType = t;
                var avail = AvailableCount(t);
                var isOn = _enabledTypes.Contains(t);
                var cnt = Math.Min(_typeCounts.GetValueOrDefault(t), avail);
                _typeCounts[t] = cnt;
                var pts = _typePoints.GetValueOrDefault(t, DefaultPoints.GetValueOrDefault(t, 2.0));

                var row = new Grid { ColumnSpacing = 12, Padding = new Thickness(12, 8, 12, 8) };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(160) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var cb = new CheckBox
                {
                    Content = $"{t}（共 {avail} 题）",
                    IsChecked = isOn,
                    VerticalAlignment = VerticalAlignment.Center
                };
                cb.Checked += (_, _) =>
                {
                    _enabledTypes.Add(capturedType);
                    if (_typeCounts.GetValueOrDefault(capturedType) == 0)
                        _typeCounts[capturedType] = Math.Min(avail, capturedType == "单选题" ? 15 : 5);
                    RenderSetupRows();
                };
                cb.Unchecked += (_, _) =>
                {
                    _enabledTypes.Remove(capturedType);
                    RenderSetupRows();
                };
                row.Children.Add(cb);

                var countBox = new NumberBox
                {
                    Value = cnt,
                    Minimum = 0,
                    Maximum = avail,
                    SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline,
                    SmallChange = 1,
                    Width = 132,
                    IsEnabled = isOn,
                    VerticalAlignment = VerticalAlignment.Center
                };
                countBox.ValueChanged += (_, args) =>
                {
                    if (double.IsNaN(args.NewValue)) return;
                    _typeCounts[capturedType] = Math.Clamp((int)Math.Round(args.NewValue), 0, avail);
                    if (_autoBalance100) RenderSetupRows();
                    else UpdateSummaryText();
                };
                Grid.SetColumn(countBox, 2);
                row.Children.Add(countBox);

                var ptsCombo = new ComboBox { Width = 100, IsEnabled = isOn, VerticalAlignment = VerticalAlignment.Center };
                if (_autoBalance100)
                {
                    double[] weightChoices = { 1, 2, 3, 4, 5 };
                    foreach (var v in weightChoices)
                        ptsCombo.Items.Add(new ComboBoxItem { Content = $"权重 {(int)v}×", Tag = v });
                    var selIdx = Array.IndexOf(weightChoices, pts);
                    ptsCombo.SelectedIndex = selIdx >= 0 ? selIdx : 1;

                    var unit = EffectiveUnitScore(t);
                    var sub = unit * cnt;
                    var scoreInfo = new TextBlock
                    {
                        Text = (isOn && cnt > 0) ? $"约 {FormatScore(unit)} 分/题 · 共 {FormatScore(sub)} 分" : "—",
                        FontSize = 12,
                        Foreground = (isOn && cnt > 0) ? pal.Accent : pal.TextSecondary,
                        VerticalAlignment = VerticalAlignment.Center,
                        HorizontalAlignment = HorizontalAlignment.Right,
                        Margin = new Thickness(0, 0, 8, 0)
                    };
                    Grid.SetColumn(scoreInfo, 1);
                    row.Children.Add(scoreInfo);
                }
                else
                {
                    double[] scoreChoices = { 1, 2, 3, 4, 5, 10 };
                    foreach (var v in scoreChoices)
                        ptsCombo.Items.Add(new ComboBoxItem { Content = $"每题 {(int)v} 分", Tag = v });
                    var selIdx = Array.IndexOf(scoreChoices, pts);
                    ptsCombo.SelectedIndex = selIdx >= 0 ? selIdx : 1;
                }
                ptsCombo.SelectionChanged += (_, _) =>
                {
                    if (ptsCombo.SelectedItem is ComboBoxItem ci && ci.Tag is double d)
                    {
                        _typePoints[capturedType] = d;
                        if (_autoBalance100) RenderSetupRows();
                        else UpdateSummaryText();
                    }
                };
                Grid.SetColumn(ptsCombo, 3);
                row.Children.Add(ptsCombo);

                TypeRowsPanel.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = pal.Canvas,
                    Child = row
                });
            }
        }
        UpdateSummaryText();
    }

    private int ConfiguredTotalCount()
    {
        var total = 0;
        foreach (var t in AvailableTypes())
        {
            if (!_enabledTypes.Contains(t)) continue;
            total += Math.Min(_typeCounts.GetValueOrDefault(t), AvailableCount(t));
        }
        return total;
    }

    private double RawWeightTotal()
    {
        var total = 0.0;
        foreach (var t in AvailableTypes())
        {
            if (!_enabledTypes.Contains(t)) continue;
            var cnt = Math.Min(_typeCounts.GetValueOrDefault(t), AvailableCount(t));
            total += cnt * _typePoints.GetValueOrDefault(t, DefaultPoints.GetValueOrDefault(t, 2.0));
        }
        return total;
    }

    private double ConfiguredTotalScore() =>
        _autoBalance100 ? (ConfiguredTotalCount() > 0 ? 100.0 : 0.0) : RawWeightTotal();

    private double EffectiveUnitScore(string type)
    {
        var w = _typePoints.GetValueOrDefault(type, DefaultPoints.GetValueOrDefault(type, 2.0));
        if (!_autoBalance100) return w;
        var sumW = RawWeightTotal();
        return sumW > 0 ? 100.0 * w / sumW : 0.0;
    }

    private Dictionary<int, double> ComputeBalancedScores(List<Question> questions)
    {
        var map = new Dictionary<int, double>();
        if (questions.Count == 0) return map;
        if (!_autoBalance100)
        {
            foreach (var q in questions)
                map[q.Id] = _typePoints.GetValueOrDefault(q.Type, DefaultPoints.GetValueOrDefault(q.Type, 2.0));
            return map;
        }

        var weights = questions.Select(q => _typePoints.GetValueOrDefault(q.Type, DefaultPoints.GetValueOrDefault(q.Type, 2.0))).ToList();
        var sumW = weights.Sum();
        if (sumW <= 0) return map;

        var tenths = weights.Select(w => Math.Max(1, (int)Math.Round(1000.0 * w / sumW))).ToList();
        var diff = 1000 - tenths.Sum();
        var order = Enumerable.Range(0, questions.Count)
            .OrderByDescending(i => weights[i])
            .ThenByDescending(i => i)
            .ToList();
        var cursor = 0;
        while (diff != 0 && order.Count > 0)
        {
            var idx = order[cursor % order.Count];
            if (diff > 0) { tenths[idx]++; diff--; }
            else if (tenths[idx] > 1) { tenths[idx]--; diff++; }
            cursor++;
            if (cursor > order.Count * 20) break;
        }

        for (var i = 0; i < questions.Count; i++)
            map[questions[i].Id] = tenths[i] / 10.0;
        return map;
    }

    private void AutoBalance100Toggle_Toggled(object sender, RoutedEventArgs e)
    {
        if (AutoBalance100Toggle is null || TypeRowsPanel is null) return;
        _autoBalance100 = AutoBalance100Toggle.IsOn;
        if (IsLoaded) RenderSetupRows();
    }

    private void UpdateSummaryText()
    {
        var cnt = ConfiguredTotalCount();
        var score = ConfiguredTotalScore();
        var suffix = (_autoBalance100 && cnt > 0) ? "（百分制已自动配平）" : "";
        ConfigSummaryText.Text = $"本次试卷：共 {cnt} 题 · 满分 {FormatScore(score)} 分{suffix}";
        StartExamBtn.IsEnabled = cnt > 0;
    }

    private void ApplyPreset(int targetCount)
    {
        var avail = AvailableTypes();
        if (avail.Count == 0) return;
        var chosen = avail.Where(_enabledTypes.Contains).ToList();
        if (chosen.Count == 0)
        {
            chosen = avail;
            foreach (var t in chosen) _enabledTypes.Add(t);
        }

        var totalAvail = chosen.Sum(AvailableCount);
        if (totalAvail == 0) return;
        var goal = Math.Min(targetCount, totalAvail);

        var alloc = new Dictionary<string, int>();
        var assigned = 0;
        foreach (var t in chosen)
        {
            var maxC = AvailableCount(t);
            var share = Math.Max(1, (int)Math.Round(goal * (double)maxC / totalAvail));
            var clamped = Math.Min(maxC, share);
            alloc[t] = clamped;
            assigned += clamped;
        }
        while (assigned > goal)
        {
            var top = chosen.OrderByDescending(t => alloc[t]).First();
            if (alloc[top] <= 1) break;
            alloc[top]--;
            assigned--;
        }
        while (assigned < goal)
        {
            var cand = chosen.FirstOrDefault(t => alloc[t] < AvailableCount(t));
            if (cand is null) break;
            alloc[cand]++;
            assigned++;
        }
        foreach (var t in AllTypeOrder)
            _typeCounts[t] = alloc.GetValueOrDefault(t);
    }

    private void Preset20_Click(object sender, RoutedEventArgs e) { ApplyPreset(20); RenderSetupRows(); }
    private void Preset50_Click(object sender, RoutedEventArgs e) { ApplyPreset(50); RenderSetupRows(); }
    private void Preset100_Click(object sender, RoutedEventArgs e) { ApplyPreset(100); RenderSetupRows(); }
    private void PresetAll_Click(object sender, RoutedEventArgs e) { ApplyPreset(PoolQuestions().Count); RenderSetupRows(); }

    private void RefreshFrequencyCombo()
    {
        var store = App.Store;
        if (!store.HasFrequencyTags)
        {
            FreqScopeRow.Visibility = Visibility.Collapsed;
            _selectedFrequency = "ALL";
            return;
        }
        FreqScopeRow.Visibility = Visibility.Visible;
        var baseList = ChapterPoolQuestions();
        _suppressFreqEvents = true;
        FreqScopeCombo.Items.Clear();
        (string Tag, string Text)[] items =
        {
            ("ALL", $"全部考频（{baseList.Count} 题）"),
            ("高频", $"仅高频题（{baseList.Count(q => q.MatchesFrequency("高频"))} 题）"),
            ("高中频", $"高频 + 中频（{baseList.Count(q => q.MatchesFrequency("高中频"))} 题）"),
            ("中频", $"仅中频题（{baseList.Count(q => q.MatchesFrequency("中频"))} 题）"),
            ("低频", $"仅低频题（{baseList.Count(q => q.MatchesFrequency("低频"))} 题）"),
        };
        var selIdx = 0;
        for (var i = 0; i < items.Length; i++)
        {
            FreqScopeCombo.Items.Add(new ComboBoxItem { Content = items[i].Text, Tag = items[i].Tag });
            if (items[i].Tag == _selectedFrequency) selIdx = i;
        }
        FreqScopeCombo.SelectedIndex = selIdx;
        _suppressFreqEvents = false;
    }

    private void ChapterScopeCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (ChapterScopeCombo.SelectedItem is ComboBoxItem ci && ci.Tag is string cid)
        {
            _selectedChapterId = cid;
            RefreshFrequencyCombo();
            RenderSetupRows();
        }
    }

    private void FreqScopeCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressFreqEvents) return;
        if (FreqScopeCombo.SelectedItem is ComboBoxItem ci && ci.Tag is string freq)
        {
            _selectedFrequency = freq;
            _typeCounts.Clear();
            _enabledTypes.Clear();
            foreach (var t in AvailableTypes()) _enabledTypes.Add(t);
            ApplyPreset(Math.Min(30, PoolQuestions().Count));
            RenderSetupRows();
        }
    }

    // MARK: - Phase 2: Taking Exam (ZERO Explanations Shown)

    private void StartExamBtn_Click(object sender, RoutedEventArgs e)
    {
        var drawn = new List<Question>();
        var cfg = new Dictionary<string, int>();
        var pool = PoolQuestions();
        var rng = Random.Shared;

        foreach (var t in AvailableTypes())
        {
            if (!_enabledTypes.Contains(t)) continue;
            var want = Math.Min(_typeCounts.GetValueOrDefault(t), AvailableCount(t));
            if (want <= 0) continue;
            var subset = pool.Where(q => q.Type == t).OrderBy(_ => rng.Next()).Take(want).ToList();
            drawn.AddRange(subset);
            cfg[t] = subset.Count;
        }
        if (drawn.Count == 0) return;

        _examQuestions = drawn;
        _examQuestionScores = ComputeBalancedScores(drawn);
        _pendingTypeConfig = cfg;
        _currentIdx = 0;
        _singleAnswers.Clear();
        _multiAnswers.Clear();
        _textAnswers.Clear();
        _examStartedAt = DateTimeOffset.UtcNow;

        _timeLimitMinutes = 0;
        if (TimeLimitCombo.SelectedItem is ComboBoxItem ti && ti.Tag is string ts && int.TryParse(ts, out var mins))
            _timeLimitMinutes = mins;

        ShowPhase("taking");
        StartTimer();
        RenderExamQuestion();
    }

    private void StartTimer()
    {
        StopTimer();
        _timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _timer.Tick += (_, _) => UpdateTimerTick();
        _timer.Start();
        UpdateTimerTick();
    }

    private void StopTimer()
    {
        if (_timer is not null)
        {
            _timer.Stop();
            _timer = null;
        }
    }

    private void UpdateTimerTick()
    {
        var elapsed = Math.Max(0, (int)(DateTimeOffset.UtcNow - _examStartedAt).TotalSeconds);
        int displaySecs = _timeLimitMinutes > 0 ? Math.Max(0, _timeLimitMinutes * 60 - elapsed) : elapsed;
        TimerText.Text = $"{displaySecs / 60:00}:{displaySecs % 60:00}";
        TimerText.Foreground = (_timeLimitMinutes > 0 && displaySecs <= 180) ? Palette.RedText : Palette.Accent;

        if (_timeLimitMinutes > 0 && elapsed >= _timeLimitMinutes * 60)
            FinishExamNow();
    }

    private bool IsAnswered(Question q)
    {
        if (q.Type is "单选题" or "判断题") return !string.IsNullOrEmpty(_singleAnswers.GetValueOrDefault(q.Id));
        if (q.Type == "多选题") return (_multiAnswers.GetValueOrDefault(q.Id)?.Count ?? 0) > 0;
        return !string.IsNullOrWhiteSpace(_textAnswers.GetValueOrDefault(q.Id));
    }

    private void RenderExamQuestion()
    {
        if (_examQuestions.Count == 0) return;
        var pal = Palette;
        var q = _examQuestions[_currentIdx];
        var answered = _examQuestions.Count(IsAnswered);

        ExamProgressBar.Maximum = Math.Max(1, _examQuestions.Count);
        ExamProgressBar.Value = answered;
        AnswerSheetBtn.Content = $"答题卡（{answered}/{_examQuestions.Count}）";

        var pts = _examQuestionScores.GetValueOrDefault(q.Id, _typePoints.GetValueOrDefault(q.Type, 2.0));
        ExamMetaText.Text = $"第 {_currentIdx + 1} / {_examQuestions.Count} 题  ·  {q.ChapterLabel}  ·  {q.Type}（{FormatScore(pts)} 分）";
        ExamStemText.Text = MathTextFormatter.Format(q.Stem);
        ExamStemText.Foreground = pal.TextPrimary;

        ExamOptionsPanel.Children.Clear();
        ExamTextInput.Visibility = Visibility.Collapsed;

        if (q.Type is "单选题" or "判断题")
        {
            var picked = _singleAnswers.GetValueOrDefault(q.Id) ?? "";
            foreach (var opt in q.Options)
            {
                var optKey = opt.Key;
                var isSel = picked == optKey;
                var grid = new Grid { ColumnSpacing = 12 };
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                grid.Children.Add(new TextBlock
                {
                    Text = q.Type == "判断题" ? opt.Text : $"{opt.Key}.",
                    FontSize = 18,
                    FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                    Foreground = isSel ? pal.Accent : pal.TextSecondary
                });
                if (q.Type != "判断题")
                {
                    var body = new TextBlock { Text = MathTextFormatter.Format(opt.Text), FontSize = 18, TextWrapping = TextWrapping.Wrap, Foreground = pal.TextPrimary };
                    Grid.SetColumn(body, 1);
                    grid.Children.Add(body);
                }
                if (isSel)
                {
                    var ic = new FontIcon { Glyph = "\uE73E", FontSize = 16, Foreground = pal.Accent };
                    Grid.SetColumn(ic, 2);
                    grid.Children.Add(ic);
                }

                var card = new Border
                {
                    CornerRadius = new CornerRadius(13),
                    Padding = new Thickness(20, 16, 20, 16),
                    Background = isSel ? pal.SelectedFill : pal.CardFill,
                    BorderBrush = isSel ? pal.SelectedBorder : pal.CardBorder,
                    BorderThickness = new Thickness(isSel ? 1.5 : 1),
                    Child = grid
                };
                card.PointerPressed += (_, _) =>
                {
                    var now = DateTime.UtcNow;
                    var isDoubleTap = _lastSingleTap is { } prev
                        && prev.Qid == q.Id
                        && prev.Key == optKey
                        && (now - prev.At).TotalMilliseconds <= 450;
                    _singleAnswers[q.Id] = optKey;
                    if (isDoubleTap)
                    {
                        _lastSingleTap = null;
                        if (_currentIdx < _examQuestions.Count - 1)
                        {
                            _currentIdx++;
                            RenderExamQuestion();
                        }
                        else
                        {
                            RenderExamQuestion();
                            SubmitExamBtn_Click(this, new RoutedEventArgs());
                        }
                    }
                    else
                    {
                        _lastSingleTap = (q.Id, optKey, now);
                        RenderExamQuestion();
                    }
                };
                ExamOptionsPanel.Children.Add(card);
            }
            ExamOptionsPanel.Children.Add(new TextBlock
            {
                Text = "提示：双击选项可快速切到下一题",
                FontSize = 12,
                Foreground = pal.TextSecondary,
                Opacity = 0.8,
                HorizontalAlignment = HorizontalAlignment.Right,
                Margin = new Thickness(0, 2, 0, 0)
            });
        }
        else if (q.Type == "多选题")
        {
            var set = _multiAnswers.GetValueOrDefault(q.Id) ?? new HashSet<string>();
            foreach (var opt in q.Options)
            {
                var optKey = opt.Key;
                var isSel = set.Contains(optKey);
                var grid = new Grid { ColumnSpacing = 12 };
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                grid.Children.Add(new TextBlock { Text = $"{opt.Key}.", FontSize = 18, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = isSel ? pal.Accent : pal.TextSecondary });
                var body = new TextBlock { Text = MathTextFormatter.Format(opt.Text), FontSize = 18, TextWrapping = TextWrapping.Wrap, Foreground = pal.TextPrimary };
                Grid.SetColumn(body, 1);
                grid.Children.Add(body);
                var ic = new FontIcon { Glyph = isSel ? "\uE73A" : "\uE739", FontSize = 16, Foreground = isSel ? pal.Accent : pal.TextSecondary };
                Grid.SetColumn(ic, 2);
                grid.Children.Add(ic);

                var card = new Border
                {
                    CornerRadius = new CornerRadius(13),
                    Padding = new Thickness(20, 16, 20, 16),
                    Background = isSel ? pal.SelectedFill : pal.CardFill,
                    BorderBrush = isSel ? pal.SelectedBorder : pal.CardBorder,
                    BorderThickness = new Thickness(isSel ? 1.5 : 1),
                    Child = grid
                };
                card.PointerPressed += (_, _) =>
                {
                    if (!_multiAnswers.TryGetValue(q.Id, out var cur))
                    {
                        cur = new HashSet<string>();
                        _multiAnswers[q.Id] = cur;
                    }
                    if (!cur.Add(optKey)) cur.Remove(optKey);
                    RenderExamQuestion();
                };
                ExamOptionsPanel.Children.Add(card);
            }
        }
        else
        {
            ExamTextInput.Visibility = Visibility.Visible;
            ExamTextInput.AcceptsReturn = q.Type == "简答题";
            ExamTextInput.MinHeight = q.Type == "简答题" ? 140 : 52;
            _suppressTextEvents = true;
            ExamTextInput.Text = _textAnswers.GetValueOrDefault(q.Id) ?? "";
            _suppressTextEvents = false;
        }

        ExamPrevBtn.IsEnabled = _currentIdx > 0;
        ExamNextBtn.Content = _currentIdx == _examQuestions.Count - 1 ? "提交试卷" : "下一题";
        ExamQuestionScroll.ChangeView(null, 0, null, true);
    }

    private void ExamTextInput_TextChanged(object sender, TextChangedEventArgs e)
    {
        if (_suppressTextEvents || _examQuestions.Count == 0) return;
        _textAnswers[_examQuestions[_currentIdx].Id] = ExamTextInput.Text ?? "";
        var answered = _examQuestions.Count(IsAnswered);
        ExamProgressBar.Value = answered;
        AnswerSheetBtn.Content = $"答题卡（{answered}/{_examQuestions.Count}）";
    }

    private void ExamPrevBtn_Click(object sender, RoutedEventArgs e)
    {
        if (_currentIdx > 0) { _currentIdx--; RenderExamQuestion(); }
    }

    private void ExamNextBtn_Click(object sender, RoutedEventArgs e)
    {
        if (_currentIdx < _examQuestions.Count - 1) { _currentIdx++; RenderExamQuestion(); }
        else SubmitExamBtn_Click(sender, e);
    }

    private void AnswerSheetBtn_Click(object sender, RoutedEventArgs e)
    {
        var pal = Palette;
        var panel = new StackPanel { Width = 310, Spacing = 10 };
        panel.Children.Add(new TextBlock { Text = "答题卡（点击题号快速跳转）", FontSize = 14.5, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });

        var grid = new Grid { ColumnSpacing = 8, RowSpacing = 8 };
        for (var c = 0; c < 6; c++) grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var rows = (_examQuestions.Count + 5) / 6;
        for (var r = 0; r < rows; r++) grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var flyout = new Flyout { Content = new ScrollViewer { MaxHeight = 320, Content = panel } };
        for (var i = 0; i < _examQuestions.Count; i++)
        {
            var idx = i;
            var isAns = IsAnswered(_examQuestions[i]);
            var isCur = i == _currentIdx;
            var btn = new Button
            {
                Content = (i + 1).ToString(),
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(0, 6, 0, 6),
                CornerRadius = new CornerRadius(7),
                Style = isCur ? (Style)Application.Current.Resources["AccentButtonStyle"] : null,
                Background = !isCur && isAns ? pal.SelectedFill : null
            };
            btn.Click += (_, _) => { _currentIdx = idx; flyout.Hide(); RenderExamQuestion(); };
            Grid.SetRow(btn, i / 6);
            Grid.SetColumn(btn, i % 6);
            grid.Children.Add(btn);
        }
        panel.Children.Add(grid);
        flyout.ShowAt(AnswerSheetBtn);
    }

    private async void AbortExamBtn_Click(object sender, RoutedEventArgs e)
    {
        var dlg = new ContentDialog
        {
            XamlRoot = this.XamlRoot,
            Title = "放弃本次考试？",
            Content = "放弃后本次作答将不会计入考试记录。",
            PrimaryButtonText = "确认放弃",
            CloseButtonText = "继续考试"
        };
        if (await dlg.ShowAsync() == ContentDialogResult.Primary)
        {
            StopTimer();
            ShowPhase("setup");
            RenderSetupRows();
        }
    }

    private async void SubmitExamBtn_Click(object sender, RoutedEventArgs e)
    {
        var unanswered = _examQuestions.Count - _examQuestions.Count(IsAnswered);
        var dlg = new ContentDialog
        {
            XamlRoot = this.XamlRoot,
            Title = "确认提交试卷？",
            Content = unanswered > 0
                ? $"还有 {unanswered} 道题尚未作答，确定现在交卷吗？"
                : $"全部 {_examQuestions.Count} 道题均已作答，交卷后将立刻出分并展示薄弱点分析与复盘。",
            PrimaryButtonText = "确定交卷",
            CloseButtonText = "继续作答"
        };
        if (await dlg.ShowAsync() == ContentDialogResult.Primary)
            FinishExamNow();
    }

    private static string NormalizeFill(string s) =>
        (s ?? "").Trim().ToLowerInvariant().Replace(" ", "").Replace("\u3000", "");

    private void FinishExamNow()
    {
        StopTimer();
        _pendingFinishedAt = DateTimeOffset.UtcNow;
        var results = new List<ExamAnswerRecord>();
        var needsManual = false;

        foreach (var q in _examQuestions)
        {
            var maxPts = _examQuestionScores.GetValueOrDefault(q.Id, _typePoints.GetValueOrDefault(q.Type, DefaultPoints.GetValueOrDefault(q.Type, 2.0)));
            string userAns;
            bool isRight;

            if (q.Type is "单选题" or "判断题")
            {
                userAns = _singleAnswers.GetValueOrDefault(q.Id) ?? "";
                isRight = !string.IsNullOrEmpty(userAns) && userAns == q.Answer;
            }
            else if (q.Type == "多选题")
            {
                userAns = string.Concat((_multiAnswers.GetValueOrDefault(q.Id) ?? new HashSet<string>()).OrderBy(x => x));
                isRight = !string.IsNullOrEmpty(userAns) && userAns == q.Answer;
            }
            else if (q.Type == "填空题")
            {
                userAns = (_textAnswers.GetValueOrDefault(q.Id) ?? "").Trim();
                isRight = !string.IsNullOrEmpty(userAns) && NormalizeFill(userAns) == NormalizeFill(q.Answer);
                if (!isRight && !string.IsNullOrEmpty(userAns)) needsManual = true;
            }
            else
            {
                userAns = (_textAnswers.GetValueOrDefault(q.Id) ?? "").Trim();
                isRight = false;
                needsManual = true;
            }

            results.Add(new ExamAnswerRecord
            {
                QuestionId = q.Id,
                QuestionType = q.Type,
                ChapterId = q.ChapterId,
                ChapterLabel = q.ChapterLabel,
                KnowledgePoint = q.KnowledgePoint,
                Stem = q.Stem,
                Options = q.Options,
                CorrectAnswer = q.Answer,
                UserAnswer = userAns,
                Explanation = q.Explanation,
                IsCorrect = isRight,
                ScoreEarned = isRight ? maxPts : 0.0,
                MaxScore = maxPts
            });
        }

        _pendingAnswers = results;
        if (needsManual)
        {
            ShowPhase("subjective");
            RenderSubjectiveGrading();
        }
        else
        {
            FinalizeGradedExam();
        }
    }

    private void RenderSubjectiveGrading()
    {
        var pal = Palette;
        SubjectiveListPanel.Children.Clear();
        for (var i = 0; i < _pendingAnswers.Count; i++)
        {
            var rec = _pendingAnswers[i];
            if (!(rec.QuestionType == "简答题" || (rec.QuestionType == "填空题" && !rec.IsCorrect))) continue;
            var idx = i;

            var stack = new StackPanel { Spacing = 10 };
            var head = new Grid();
            head.Children.Add(new TextBlock
            {
                Text = $"{rec.QuestionType} · {rec.ChapterLabel} · 满分 {FormatScore(rec.MaxScore)} 分",
                FontSize = 12.5,
                Foreground = pal.TextSecondary,
                VerticalAlignment = VerticalAlignment.Center
            });

            var scoreBtns = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, HorizontalAlignment = HorizontalAlignment.Right };
            void AddScoreBtn(string lbl, double val)
            {
                var b = new Button
                {
                    Content = lbl,
                    Padding = new Thickness(10, 4, 10, 4),
                    Style = Math.Abs(rec.ScoreEarned - val) < 0.01 ? (Style)Application.Current.Resources["AccentButtonStyle"] : null
                };
                b.Click += (_, _) =>
                {
                    _pendingAnswers[idx].ScoreEarned = val;
                    _pendingAnswers[idx].IsCorrect = val >= rec.MaxScore * 0.99;
                    RenderSubjectiveGrading();
                };
                scoreBtns.Children.Add(b);
            }
            AddScoreBtn("0 分", 0);
            AddScoreBtn($"半分 ({FormatScore(rec.MaxScore * 0.5)})", rec.MaxScore * 0.5);
            AddScoreBtn($"满分 ({FormatScore(rec.MaxScore)})", rec.MaxScore);
            head.Children.Add(scoreBtns);
            stack.Children.Add(head);

            stack.Children.Add(new TextBlock { Text = MathTextFormatter.Format(rec.Stem), FontSize = 16, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap, Foreground = pal.TextPrimary });
            stack.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(10),
                Background = pal.Canvas,
                Child = new TextBlock { Text = $"你的作答：{(string.IsNullOrEmpty(rec.UserAnswer) ? "（未作答）" : rec.UserAnswer)}", TextWrapping = TextWrapping.Wrap, Foreground = pal.TextPrimary }
            });
            stack.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(10),
                Background = pal.CardHover,
                Child = new StackPanel
                {
                    Spacing = 4,
                    Children =
                    {
                        new TextBlock { Text = $"参考答案：{MathTextFormatter.Format(rec.CorrectAnswer)}", FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = pal.GreenText, TextWrapping = TextWrapping.Wrap },
                        new TextBlock { Text = MathTextFormatter.Format(rec.Explanation), FontSize = 13, Foreground = pal.TextSecondary, TextWrapping = TextWrapping.Wrap }
                    }
                }
            });

            SubjectiveListPanel.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(12),
                Padding = new Thickness(16),
                Background = pal.CardFill,
                BorderBrush = pal.CardBorder,
                BorderThickness = new Thickness(1),
                Child = stack
            });
        }
    }

    private void FinishSubjectiveBtn_Click(object sender, RoutedEventArgs e) => FinalizeGradedExam();

    private void FinalizeGradedExam()
    {
        var store = App.Store;
        var totalPts = _pendingAnswers.Sum(a => a.MaxScore);
        var earnedPts = _pendingAnswers.Sum(a => a.ScoreEarned);
        var pct = totalPts > 0 ? earnedPts / totalPts * 100.0 : 0.0;
        var rightCnt = _pendingAnswers.Count(a => a.IsCorrect);
        var wrongCnt = _pendingAnswers.Count - rightCnt;
        var dur = Math.Max(1, (int)(_pendingFinishedAt - _examStartedAt).TotalSeconds);

        var record = new ExamSessionRecord
        {
            Id = Guid.NewGuid().ToString(),
            BankId = store.Prefs.ActiveBankId,
            BankName = store.ActiveBank.Name,
            StartedAt = _examStartedAt.ToUnixTimeMilliseconds() / 1000.0,
            FinishedAt = _pendingFinishedAt.ToUnixTimeMilliseconds() / 1000.0,
            DurationSeconds = dur,
            TotalScore = totalPts,
            EarnedScore = earnedPts,
            Percentage = pct,
            CorrectCount = rightCnt,
            WrongCount = wrongCnt,
            TotalCount = _pendingAnswers.Count,
            TypeConfig = new Dictionary<string, int>(_pendingTypeConfig),
            Answers = _pendingAnswers
        };

        if (RecordWrongsToggle.IsOn)
        {
            var qById = _examQuestions.ToDictionary(q => q.Id);
            foreach (var a in _pendingAnswers)
            {
                if (qById.TryGetValue(a.QuestionId, out var q) && (!string.IsNullOrEmpty(a.UserAnswer) || !a.IsCorrect))
                    store.RecordAttempt(q, a.IsCorrect, string.IsNullOrEmpty(a.UserAnswer) ? "未作答" : a.UserAnswer);
            }
        }

        store.SaveExamRecord(record);
        _activeResult = record;
        _reviewFilter = "ALL";
        ShowPhase("result");
        RenderResultReview();
    }

    // MARK: - Phase 3: Score, Weakness Analysis & Full Review (With Explanations)

    private void RenderResultReview()
    {
        if (_activeResult is not { } rec) return;
        var pal = Palette;
        PageRoot.Background = pal.Canvas;
        BackToHistoryBtn.Visibility = _openedFromHistory ? Visibility.Visible : Visibility.Collapsed;

        ScoreHeroCard.Background = pal.CardFill;
        ScoreHeroCard.BorderBrush = pal.CardBorder;
        WeaknessCard.Background = pal.CardFill;
        WeaknessCard.BorderBrush = pal.CardBorder;
        ExamAiPanel.Background = pal.Canvas;

        var (gradeTitle, gradeColor) = rec.Percentage switch
        {
            >= 90 => ("优秀", Color.FromArgb(255, 22, 163, 74)),
            >= 75 => ("良好", Color.FromArgb(255, 37, 99, 235)),
            >= 60 => ("及格", Color.FromArgb(255, 217, 119, 6)),
            _ => ("需加强", Color.FromArgb(255, 220, 38, 38))
        };
        var gradeBrush = new SolidColorBrush(gradeColor);

        EarnedScoreText.Text = $"{rec.EarnedScore:0.0}";
        EarnedScoreText.Foreground = gradeBrush;
        TotalScoreText.Text = $"/ {FormatScore(rec.TotalScore)} 分";
        GradeBadgeBorder.Background = gradeBrush;
        GradeBadgeText.Text = gradeTitle;
        ResultMetaText.Text = $"{rec.BankName}  ·  交卷时间 {FormatTimestamp(rec.FinishedAt)}";

        PctMetricText.Text = $"{rec.Percentage:0.0}%";
        PctMetricText.Foreground = gradeBrush;
        CorrectMetricText.Text = $"{rec.CorrectCount} 题";
        CorrectMetricText.Foreground = pal.GreenText;
        WrongMetricText.Text = $"{rec.WrongCount} 题";
        WrongMetricText.Foreground = rec.WrongCount > 0 ? pal.RedText : pal.TextSecondary;
        DurationMetricText.Text = FormatDuration(rec.DurationSeconds);

        // 章节薄弱点排行
        ChapterWeakPanel.Children.Clear();
        ChapterWeakPanel.Children.Add(new TextBlock { Text = "章节正确率排行（薄弱优先）", FontSize = 13.5, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = pal.TextPrimary });
        var chGroups = rec.Answers
            .GroupBy(a => string.IsNullOrWhiteSpace(a.ChapterLabel) ? "综合章节" : a.ChapterLabel)
            .Select(g => new
            {
                Label = g.Key,
                Right = g.Count(x => x.IsCorrect),
                Total = g.Count(),
                Lost = g.Sum(x => Math.Max(0, x.MaxScore - x.ScoreEarned)),
                Acc = g.Count() > 0 ? g.Count(x => x.IsCorrect) * 100.0 / g.Count() : 0
            })
            .OrderBy(x => x.Acc)
            .ThenByDescending(x => x.Lost)
            .ToList();

        foreach (var ch in chGroups)
        {
            var barBrush = ch.Acc < 60 ? pal.RedText : (ch.Acc < 80 ? pal.OrangeText : pal.GreenText);
            var row = new StackPanel { Spacing = 4 };
            var head = new Grid();
            head.Children.Add(new TextBlock { Text = ch.Label, FontSize = 13.5, Foreground = pal.TextPrimary });
            head.Children.Add(new TextBlock
            {
                Text = $"{ch.Right}/{ch.Total} 题（{(int)Math.Round(ch.Acc)}%）" + (ch.Lost > 0 ? $" · 失 {FormatScore(ch.Lost)} 分" : ""),
                FontSize = 12.5,
                Foreground = barBrush,
                HorizontalAlignment = HorizontalAlignment.Right
            });
            row.Children.Add(head);
            row.Children.Add(new ProgressBar { Minimum = 0, Maximum = 100, Value = ch.Acc, Foreground = barBrush });
            ChapterWeakPanel.Children.Add(row);
        }

        // 各题型表现
        TypePerfPanel.Children.Clear();
        foreach (var g in rec.Answers.GroupBy(a => a.QuestionType))
        {
            var right = g.Count(x => x.IsCorrect);
            var total = g.Count();
            var acc = total > 0 ? right * 100.0 / total : 0;
            var fg = acc < 60 ? pal.RedText : (acc < 80 ? pal.OrangeText : pal.GreenText);
            TypePerfPanel.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(14, 8, 14, 8),
                Background = pal.Canvas,
                Child = new StackPanel
                {
                    Spacing = 2,
                    Children =
                    {
                        new TextBlock { Text = g.Key, FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, HorizontalAlignment = HorizontalAlignment.Center },
                        new TextBlock { Text = $"{right}/{total}", FontSize = 15, FontWeight = Microsoft.UI.Text.FontWeights.Bold, Foreground = fg, HorizontalAlignment = HorizontalAlignment.Center },
                        new TextBlock { Text = $"{(int)Math.Round(acc)}%", FontSize = 11, Foreground = pal.TextSecondary, HorizontalAlignment = HorizontalAlignment.Center }
                    }
                }
            });
        }

        // 高频失分知识点
        WeakKpPanel.Children.Clear();
        var weakKps = rec.Answers
            .Where(a => !a.IsCorrect)
            .GroupBy(a => string.IsNullOrWhiteSpace(a.KnowledgePoint) ? a.ChapterLabel : a.KnowledgePoint)
            .Select(g => (Kp: g.Key, Count: g.Count()))
            .OrderByDescending(x => x.Count)
            .Take(8)
            .ToList();
        if (weakKps.Count > 0)
        {
            WeakKpPanel.Children.Add(new TextBlock { Text = "本场高频失分知识点：" + string.Join(" · ", weakKps.Select(x => $"{x.Kp}（错{x.Count}）")), FontSize = 13, Foreground = pal.RedText, TextWrapping = TextWrapping.Wrap });
        }

        RunExamAiBtn.IsEnabled = !_aiRunning && App.Store.HasValidApiKey;
        RunExamAiBtn.Content = _aiRunning ? "诊断中…" : (string.IsNullOrEmpty(rec.AiWeaknessAnalysis) ? "生成 AI 诊断建议" : "重新生成");
        ExamAiOutputText.Text = !string.IsNullOrEmpty(rec.AiWeaknessAnalysis)
            ? rec.AiWeaknessAnalysis
            : (App.Store.HasValidApiKey ? "点击右上角按钮，让 AI 结合本场失分题给出针对性复盘建议。" : "在「设置」中配置 AI API Key 后，可生成本场考试的专属提分方案。");

        // 复盘筛选按钮
        FilterAllReviewBtn.Content = $"全部（{rec.TotalCount}）";
        FilterWrongReviewBtn.Content = $"只看错题（{rec.WrongCount}）";
        FilterRightReviewBtn.Content = $"只看对题（{rec.CorrectCount}）";
        FilterAllReviewBtn.Style = _reviewFilter == "ALL" ? (Style)Application.Current.Resources["AccentButtonStyle"] : null;
        FilterWrongReviewBtn.Style = _reviewFilter == "WRONG" ? (Style)Application.Current.Resources["AccentButtonStyle"] : null;
        FilterRightReviewBtn.Style = _reviewFilter == "RIGHT" ? (Style)Application.Current.Resources["AccentButtonStyle"] : null;

        // 逐题复盘列表（此时完整展示答案与解析！）
        ReviewListPanel.Children.Clear();
        for (var i = 0; i < rec.Answers.Count; i++)
        {
            var a = rec.Answers[i];
            if (_reviewFilter == "WRONG" && a.IsCorrect) continue;
            if (_reviewFilter == "RIGHT" && !a.IsCorrect) continue;

            var cardStack = new StackPanel { Spacing = 8 };
            var hdr = new Grid();
            hdr.Children.Add(new TextBlock
            {
                Text = $"第 {i + 1} 题 · {a.ChapterLabel} · {a.QuestionType}" + (string.IsNullOrWhiteSpace(a.KnowledgePoint) ? "" : $" · {a.KnowledgePoint}"),
                FontSize = 12,
                Foreground = pal.TextSecondary,
                VerticalAlignment = VerticalAlignment.Center
            });
            hdr.Children.Add(new TextBlock
            {
                Text = a.IsCorrect ? $"正确 +{FormatScore(a.ScoreEarned)} 分" : $"错误 {FormatScore(a.ScoreEarned)}/{FormatScore(a.MaxScore)} 分",
                FontSize = 12.5,
                FontWeight = Microsoft.UI.Text.FontWeights.Bold,
                Foreground = a.IsCorrect ? pal.GreenText : pal.RedText,
                HorizontalAlignment = HorizontalAlignment.Right
            });
            cardStack.Children.Add(hdr);

            cardStack.Children.Add(new TextBlock { Text = MathTextFormatter.Format(a.Stem), FontSize = 16, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = pal.TextPrimary, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });

            if (a.Options.Count > 0)
            {
                var optStack = new StackPanel { Spacing = 4 };
                foreach (var opt in a.Options)
                {
                    var isRightOpt = a.QuestionType == "多选题" ? a.CorrectAnswer.Contains(opt.Key) : opt.Key == a.CorrectAnswer;
                    var isUserWrong = !isRightOpt && (a.QuestionType == "多选题" ? a.UserAnswer.Contains(opt.Key) : opt.Key == a.UserAnswer);
                    optStack.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(7),
                        Padding = new Thickness(10, 5, 10, 5),
                        Background = isRightOpt ? pal.CorrectFill : (isUserWrong ? pal.WrongFill : new SolidColorBrush(Colors.Transparent)),
                        Child = new TextBlock
                        {
                            Text = (a.QuestionType == "判断题" ? opt.Text : $"{opt.Key}. {MathTextFormatter.Format(opt.Text)}")
                                   + (isRightOpt ? "  [正确答案]" : (isUserWrong ? "  [你的选择]" : "")),
                            FontSize = 14,
                            Foreground = isRightOpt ? pal.GreenText : (isUserWrong ? pal.RedText : pal.TextSecondary),
                            TextWrapping = TextWrapping.Wrap
                        }
                    });
                }
                cardStack.Children.Add(optStack);
            }

            cardStack.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(9),
                Padding = new Thickness(12, 10, 12, 10),
                Background = pal.CardHover,
                Child = new StackPanel
                {
                    Spacing = 5,
                    Children =
                    {
                        new TextBlock
                        {
                            Text = $"你的作答：{(string.IsNullOrEmpty(a.UserAnswer) ? "未作答" : a.UserAnswer)}    |    标准答案：{MathTextFormatter.Format(a.CorrectAnswer)}",
                            FontSize = 13.5,
                            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                            Foreground = a.IsCorrect ? pal.GreenText : pal.RedText,
                            TextWrapping = TextWrapping.Wrap
                        },
                        new TextBlock
                        {
                            Text = $"解析：{MathTextFormatter.Format(a.Explanation)}",
                            FontSize = 13.5,
                            LineHeight = 22,
                            Foreground = pal.TextSecondary,
                            TextWrapping = TextWrapping.Wrap,
                            IsTextSelectionEnabled = true
                        }
                    }
                }
            });

            ReviewListPanel.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(12),
                Padding = new Thickness(16),
                Background = pal.CardFill,
                BorderBrush = a.IsCorrect ? pal.CardBorder : pal.WrongBorder,
                BorderThickness = new Thickness(1),
                Child = cardStack
            });
        }
    }

    private void ReviewFilterAll_Click(object sender, RoutedEventArgs e) { _reviewFilter = "ALL"; RenderResultReview(); }
    private void ReviewFilterWrong_Click(object sender, RoutedEventArgs e) { _reviewFilter = "WRONG"; RenderResultReview(); }
    private void ReviewFilterRight_Click(object sender, RoutedEventArgs e) { _reviewFilter = "RIGHT"; RenderResultReview(); }
    private void RetakeExamBtn_Click(object sender, RoutedEventArgs e) { _openedFromHistory = false; ShowPhase("setup"); InitSetupUI(); }
    private void GoHistoryBtn_Click(object sender, RoutedEventArgs e) => App.MainWindowInstance?.NavigateToTag("exam_history");
    private void BackToHistoryBtn_Click(object sender, RoutedEventArgs e) => App.MainWindowInstance?.NavigateToTag("exam_history");

    private async void RunExamAiBtn_Click(object sender, RoutedEventArgs e)
    {
        if (_activeResult is not { } rec || _aiRunning || !App.Store.HasValidApiKey) return;
        _aiRunning = true;
        RunExamAiBtn.IsEnabled = false;
        RunExamAiBtn.Content = "诊断中…";
        ExamAiOutputText.Text = "正在生成本场考试薄弱点诊断…";

        var wrongs = rec.Answers.Where(a => !a.IsCorrect).Take(15).ToList();
        var sample = string.Join("\n", wrongs.Select((a, idx) =>
            $"{idx + 1}. [{a.ChapterLabel}|{a.KnowledgePoint}] {(a.Stem.Length > 64 ? a.Stem[..64] + "…" : a.Stem)} -> 你选：{(string.IsNullOrEmpty(a.UserAnswer) ? "未答" : a.UserAnswer)}，正解：{a.CorrectAnswer}"));
        var prompt = $"科目：《{rec.BankName}》\n成绩：{FormatScore(rec.EarnedScore)}/{FormatScore(rec.TotalScore)}（{rec.Percentage:0.0}%，对{rec.CorrectCount}/错{rec.WrongCount}）\n错题样本：\n{(string.IsNullOrEmpty(sample) ? "本场全对！" : sample)}\n请简洁输出：1）本场核心薄弱点；2）易混概念辨析；3）3 条高性价比复习行动建议。";

        var acc = new System.Text.StringBuilder();
        try
        {
            var final = await AiService.StreamAsync(
                App.Store.Prefs.ApiUrl, App.Store.Prefs.ApiKey, App.Store.Prefs.ApiModel,
                "你是高效的考试复盘与提分教练，善于根据模拟考成绩与错题定位知识盲区并给出可执行建议。",
                prompt,
                chunk =>
                {
                    acc.Append(chunk);
                    var snap = acc.ToString();
                    DispatcherQueue.TryEnqueue(() => ExamAiOutputText.Text = snap);
                },
                maxTokens: 900);

            var finalText = string.IsNullOrEmpty(final) ? acc.ToString() : final;
            rec.AiWeaknessAnalysis = finalText;
            App.Store.UpdateExamAiAnalysis(rec.Id, rec.BankId, finalText);
            ExamAiOutputText.Text = finalText;
        }
        catch (Exception ex)
        {
            ExamAiOutputText.Text = $"AI 诊断失败：{ex.Message}";
        }
        finally
        {
            _aiRunning = false;
            RunExamAiBtn.IsEnabled = App.Store.HasValidApiKey;
            RunExamAiBtn.Content = "重新生成";
        }
    }

    private static string FormatScore(double v) => Math.Abs(v - Math.Round(v)) < 0.001 ? ((int)Math.Round(v)).ToString() : v.ToString("0.0");
    private static string FormatDuration(int secs) => secs >= 60 ? $"{secs / 60}分{secs % 60}秒" : $"{secs}秒";
    private static string FormatTimestamp(double ts) => DateTimeOffset.FromUnixTimeSeconds((long)ts).ToLocalTime().ToString("MM-dd HH:mm");
}
