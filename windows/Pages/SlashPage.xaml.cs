using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Microsoft.UI.Xaml.Navigation;
using Windows.System;
using Windows.UI;
using AIExamSlash.Models;
using AIExamSlash.Services;

namespace AIExamSlash.Pages;

public sealed record SlashScopeArgs(string Title, string Mode, string? ChapterId, bool IsMasteredScope);

public sealed partial class SlashPage : Page
{
    private SlashScopeArgs _scope = new("全部题目", "all", null, false);
    private string _selectedType = "全部";
    private readonly string[] _typeFilters = { "全部", "单选题", "多选题", "判断题", "填空题", "简答题" };

    private List<Question> _queue = new();
    private int _currentIndex;
    private readonly Dictionary<int, bool> _sessionResult = new();
    private readonly Dictionary<int, string> _sessionChosen = new();
    private readonly HashSet<int> _sessionRevealed = new();
    private readonly Dictionary<int, HashSet<string>> _multiPicked = new();
    private int _combo;
    private int _maxCombo;

    private CancellationTokenSource? _autoNextCts;
    private CancellationTokenSource? _bannerCts;
    private CancellationTokenSource? _coachCts;
    private CancellationTokenSource? _followUpCts;
    private bool _followUpSending;

    private SurfacePalette Palette => SurfacePalette.ForMode(App.Store.Prefs.ThemeMode);
    private Question? CurrentQuestion => (_queue.Count > 0 && _currentIndex >= 0 && _currentIndex < _queue.Count) ? _queue[_currentIndex] : null;
    private bool IsCurrentRevealed => CurrentQuestion is { } q && (_sessionRevealed.Contains(q.Id) || _sessionResult.ContainsKey(q.Id));

    public SlashPage()
    {
        this.InitializeComponent();
        Loaded += (_, _) => RenderCurrentQuestion(animateDirection: 0);
    }

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        if (e.Parameter is SlashScopeArgs args) _scope = args;
        PageTitleText.Text = _scope.IsMasteredScope ? "已掌握" : "百题斩";
        RebuildQueue();
    }

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        base.OnNavigatedFrom(e);
        CancelAllAsyncTasks();
    }

    private void CancelAllAsyncTasks()
    {
        _autoNextCts?.Cancel();
        _bannerCts?.Cancel();
        _coachCts?.Cancel();
        _followUpCts?.Cancel();
    }

    private List<Question> LoadScopeQuestions()
    {
        var store = App.Store;
        IEnumerable<Question> src = _scope.Mode switch
        {
            "chapter" => store.ActivePracticeQuestions.Where(q => q.ChapterId == _scope.ChapterId),
            "wrong" => store.WrongQuestions,
            "mastered" => store.MasteredQuestions,
            "fav" => store.FavoriteQuestions,
            _ => store.ActivePracticeQuestions
        };
        if (_selectedType != "全部") src = src.Where(q => q.Type == _selectedType);
        var list = src.ToList();
        if (store.Prefs.ShuffleOrder)
        {
            var rng = Random.Shared;
            for (var i = list.Count - 1; i > 0; i--)
            {
                var j = rng.Next(i + 1);
                (list[i], list[j]) = (list[j], list[i]);
            }
        }
        return list;
    }

    private void RebuildQueue(List<Question>? custom = null)
    {
        CancelAllAsyncTasks();
        _queue = custom ?? LoadScopeQuestions();
        _currentIndex = 0;
        _sessionResult.Clear();
        _sessionChosen.Clear();
        _sessionRevealed.Clear();
        _multiPicked.Clear();
        _combo = 0;
        _maxCombo = 0;
        RenderCurrentQuestion(animateDirection: 0);
    }

    private void RenderCurrentQuestion(int animateDirection)
    {
        var pal = Palette;
        PageRoot.Background = pal.Canvas;

        var store = App.Store;
        TopProgressBar.Maximum = Math.Max(1, _queue.Count);
        TopProgressBar.Value = _sessionResult.Count;

        if (CurrentQuestion is not { } q)
        {
            PracticeContentGrid.Visibility = Visibility.Collapsed;
            EmptyStatePanel.Visibility = Visibility.Visible;
            SlashMasterBtn.Visibility = Visibility.Collapsed;
            FavBtn.Visibility = Visibility.Collapsed;
            PrevBtn.IsEnabled = false;
            NextBtn.IsEnabled = false;

            if (store.AllQuestions.Count == 0)
            {
                EmptyStateIcon.Glyph = "\uE896";
                EmptyStateTitle.Text = "请导入题库";
                EmptyStateDesc.Text = "支持 Word、TXT、Markdown、HTML、JSON 或直接粘贴试卷与笔记，AI 自动识别题目并生成专属全科诊断提示词";
                EmptyImportBtn.Visibility = Visibility.Visible;
            }
            else if (_scope.IsMasteredScope)
            {
                EmptyStateIcon.Glyph = "\uE73E";
                EmptyStateTitle.Text = "还没有已掌握的题目";
                EmptyStateDesc.Text = "在刷题界面点击右上角「斩杀」，题目就会收纳到这里";
                EmptyImportBtn.Visibility = Visibility.Collapsed;
            }
            else
            {
                EmptyStateIcon.Glyph = "\uE721";
                EmptyStateTitle.Text = "暂无符合条件的题目";
                EmptyStateDesc.Text = "请点击右上角「筛选」切换题型或选择其他章节";
                EmptyImportBtn.Visibility = Visibility.Collapsed;
            }
            return;
        }

        PracticeContentGrid.Visibility = Visibility.Visible;
        EmptyStatePanel.Visibility = Visibility.Collapsed;
        SlashMasterBtn.Visibility = Visibility.Visible;
        FavBtn.Visibility = Visibility.Visible;

        // 顶部斩杀 / 放回题库按钮状态
        if (_scope.IsMasteredScope)
        {
            SlashMasterIcon.Glyph = "\uE7A7";
            SlashMasterLabel.Text = "放回题库";
            SlashMasterBtn.Foreground = pal.TextPrimary;
        }
        else
        {
            SlashMasterIcon.Glyph = "\uE73E";
            SlashMasterLabel.Text = "斩杀";
            SlashMasterBtn.Foreground = pal.GreenText;
        }

        var isFav = store.BankState.Favorites.Contains(q.Id);
        FavIcon.Glyph = isFav ? "\uE735" : "\uE734";
        FavIcon.Foreground = isFav ? pal.OrangeText : pal.TextSecondary;

        // 辅助信息行
        MetaLeftText.Text = $"{_currentIndex + 1} / {_queue.Count}  ·  {q.ChapterLabel}  ·  {q.Type}";
        MetaLeftText.Foreground = pal.TextSecondary;
        var slashed = _sessionResult.Values.Count(v => v);
        SlashedCountText.Text = $"已斩 {slashed}";
        SlashedCountText.Foreground = pal.TextSecondary;
        ComboText.Text = _combo.ToString();

        // 题干
        StemText.Text = q.Stem;
        StemText.Foreground = pal.TextPrimary;

        // 选项或填空/简答
        OptionsPanel.Children.Clear();
        ConfirmMultiBtn.Visibility = Visibility.Collapsed;
        FreeAnswerPanel.Visibility = Visibility.Collapsed;

        var isRev = IsCurrentRevealed;
        if (q.Type is "单选题" or "判断题" or "多选题")
        {
            var isMulti = q.Type == "多选题";
            var chosen = _sessionChosen.GetValueOrDefault(q.Id);
            var pickedSet = _multiPicked.GetValueOrDefault(q.Id) ?? new HashSet<string>();

            foreach (var opt in q.Options)
            {
                OptionsPanel.Children.Add(BuildOptionCard(opt, q, isMulti, isRev, chosen, pickedSet, pal));
            }

            if (isMulti && !isRev)
            {
                ConfirmMultiBtn.Visibility = Visibility.Visible;
                ConfirmMultiBtn.IsEnabled = pickedSet.Count > 0;
            }
        }
        else
        {
            FreeAnswerPanel.Visibility = Visibility.Visible;
            FreeInputBox.AcceptsReturn = q.Type == "简答题";
            FreeInputBox.MinHeight = q.Type == "简答题" ? 118 : 44;
            FreeInputBox.PlaceholderText = q.Type == "简答题"
                ? "在此梳理要点（选填，支持回车 / Shift+回车换行）"
                : "在此默写答案（按回车核对）";

            RevealFreeBtn.Visibility = !isRev ? Visibility.Visible : Visibility.Collapsed;
            var needJudge = isRev && !_sessionResult.ContainsKey(q.Id);
            MarkRightFreeBtn.Visibility = needJudge ? Visibility.Visible : Visibility.Collapsed;
            MarkWrongFreeBtn.Visibility = needJudge ? Visibility.Visible : Visibility.Collapsed;
        }

        // 解析卡片 & AI 教练追问区
        if (isRev)
        {
            ExplanationCard.Visibility = Visibility.Visible;
            ExplanationCard.Background = pal.CardFill;
            ExplanationCard.BorderBrush = pal.CardBorder;

            if (_sessionResult.TryGetValue(q.Id, out var r))
            {
                ResultStatusText.Visibility = Visibility.Visible;
                ResultStatusText.Text = r ? (_combo >= 2 ? $"回答正确 · {_combo} 连斩" : "回答正确") : "回答错误";
                ResultStatusText.Foreground = r ? pal.GreenText : pal.RedText;
            }
            else
            {
                ResultStatusText.Visibility = Visibility.Collapsed;
            }

            CorrectAnswerText.Text = $"正确答案：{q.Answer}";
            CorrectAnswerText.Foreground = pal.TextPrimary;
            ExplanationText.Text = q.Explanation;
            ExplanationText.Foreground = pal.TextSecondary;

            RenderAiCoachPanel(q, pal);
        }
        else
        {
            ExplanationCard.Visibility = Visibility.Collapsed;
        }

        // 底部导航按钮
        PrevBtn.IsEnabled = _currentIndex > 0;
        NextBtn.IsEnabled = isRev;
        NextBtnLabel.Text = _currentIndex == _queue.Count - 1 ? "完成结算" : "下一题";

        QuestionScroll.ChangeView(null, 0, null, true);

        if (animateDirection != 0)
        {
            PlaySlideInAnimation(animateDirection > 0 ? 110 : -110);
        }
    }

    private UIElement BuildOptionCard(
        QuestionOption opt,
        Question q,
        bool isMulti,
        bool isRev,
        string? chosen,
        HashSet<string> pickedSet,
        SurfacePalette pal)
    {
        var isCorrectOpt = isMulti ? q.Answer.Contains(opt.Key) : opt.Key == q.Answer;
        var isUserWrongOpt = isMulti ? (pickedSet.Contains(opt.Key) && !isCorrectOpt) : (opt.Key == chosen && !isCorrectOpt);
        var isSelectedPreSubmit = !isRev && isMulti && pickedSet.Contains(opt.Key);

        var fill = isRev
            ? (isCorrectOpt ? pal.CorrectFill : (isUserWrongOpt ? pal.WrongFill : pal.CardFill))
            : (isSelectedPreSubmit ? pal.SelectedFill : pal.CardFill);

        var border = isRev
            ? (isCorrectOpt ? pal.CorrectBorder : (isUserWrongOpt ? pal.WrongBorder : pal.CardBorder))
            : (isSelectedPreSubmit ? pal.SelectedBorder : pal.CardBorder);

        var thickness = (isRev && (isCorrectOpt || isUserWrongOpt)) ? new Thickness(2) : new Thickness(1);
        var opacity = (isRev && !isCorrectOpt && !isUserWrongOpt) ? 0.48 : 1.0;

        var grid = new Grid { ColumnSpacing = 14 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var keyLabel = new TextBlock
        {
            Text = q.Type == "判断题" ? opt.Text : $"{opt.Key}.",
            FontSize = 18,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            Foreground = (isRev && isCorrectOpt) ? pal.GreenText : ((isRev && isUserWrongOpt) ? pal.RedText : pal.TextSecondary),
            VerticalAlignment = VerticalAlignment.Center
        };
        grid.Children.Add(keyLabel);

        if (q.Type != "判断题")
        {
            var body = new TextBlock
            {
                Text = opt.Text,
                FontSize = 18,
                LineHeight = 27,
                TextWrapping = TextWrapping.Wrap,
                Foreground = pal.TextPrimary,
                VerticalAlignment = VerticalAlignment.Center
            };
            Grid.SetColumn(body, 1);
            grid.Children.Add(body);
        }

        if (isRev && isCorrectOpt)
        {
            var badge = MakePillBadge("正确", Color.FromArgb(255, 22, 163, 74));
            Grid.SetColumn(badge, 2);
            grid.Children.Add(badge);
        }
        else if (isRev && isUserWrongOpt)
        {
            var badge = MakePillBadge("误选", Color.FromArgb(255, 220, 38, 38));
            Grid.SetColumn(badge, 2);
            grid.Children.Add(badge);
        }
        else if (isSelectedPreSubmit)
        {
            var icon = new FontIcon { Glyph = "\uE73E", FontSize = 18, Foreground = pal.Accent };
            Grid.SetColumn(icon, 2);
            grid.Children.Add(icon);
        }

        var card = new Border
        {
            Background = fill,
            BorderBrush = border,
            BorderThickness = thickness,
            CornerRadius = new CornerRadius(14),
            Padding = new Thickness(22, 18, 22, 18),
            Opacity = opacity,
            Child = grid
        };

        card.PointerEntered += (_, _) =>
        {
            if (!isRev && !isSelectedPreSubmit) card.Background = pal.CardHover;
        };
        card.PointerExited += (_, _) =>
        {
            if (!isRev && !isSelectedPreSubmit) card.Background = pal.CardFill;
        };
        card.PointerPressed += (_, _) =>
        {
            if (_sessionResult.ContainsKey(q.Id)) return;
            if (isMulti)
            {
                if (!_multiPicked.TryGetValue(q.Id, out var set))
                {
                    set = new HashSet<string>();
                    _multiPicked[q.Id] = set;
                }
                if (!set.Add(opt.Key)) set.Remove(opt.Key);
                RenderCurrentQuestion(animateDirection: 0);
            }
            else
            {
                FinalizeAnswer(q, opt.Key == q.Answer, opt.Key);
            }
        };

        return card;
    }

    private static Border MakePillBadge(string text, Color bg) => new()
    {
        Background = new SolidColorBrush(bg),
        CornerRadius = new CornerRadius(12),
        Padding = new Thickness(10, 3, 10, 3),
        VerticalAlignment = VerticalAlignment.Center,
        Child = new TextBlock { Text = text, FontSize = 12.5, FontWeight = Microsoft.UI.Text.FontWeights.Bold, Foreground = new SolidColorBrush(Colors.White) }
    };

    private void RenderAiCoachPanel(Question q, SurfacePalette pal)
    {
        var store = App.Store;
        var hasCached = store.SingleMistakeCache.TryGetValue(q.Id, out var cachedTip);
        var chatHistory = store.QuestionChats.GetValueOrDefault(q.Id) ?? new List<CoachMessage>();
        var isWrong = _sessionResult.TryGetValue(q.Id, out var r) && !r;
        var showPanel = hasCached || chatHistory.Count > 0 || (isWrong && store.HasValidApiKey) || AiCoachSpinner.IsActive;

        if (!showPanel)
        {
            AiCoachPanel.Visibility = Visibility.Collapsed;
            return;
        }

        AiCoachPanel.Visibility = Visibility.Visible;
        AiCoachPanel.Background = new SolidColorBrush(Color.FromArgb(24, 96, 165, 250));
        AiCoachTipText.Foreground = pal.TextPrimary;
        AiCoachTipText.Text = hasCached ? cachedTip! : (AiCoachSpinner.IsActive ? "正在针对你的错选生成精简纠偏..." : "可在下方直接向 AI 追问本题相关知识点。");

        ClearChatBtn.Visibility = chatHistory.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        ChatMessagesPanel.Children.Clear();

        foreach (var msg in chatHistory)
        {
            var isUser = msg.Role == "user";
            var bubble = new Border
            {
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(12, 8, 12, 8),
                MaxWidth = 640,
                HorizontalAlignment = isUser ? HorizontalAlignment.Right : HorizontalAlignment.Left,
                Background = isUser ? pal.Accent : pal.Canvas,
                Child = new TextBlock
                {
                    Text = string.IsNullOrEmpty(msg.Content) ? "思考中..." : msg.Content,
                    FontSize = 14.5,
                    LineHeight = 22,
                    TextWrapping = TextWrapping.Wrap,
                    IsTextSelectionEnabled = true,
                    Foreground = isUser ? new SolidColorBrush(Colors.White) : pal.TextPrimary
                }
            };
            ChatMessagesPanel.Children.Add(bubble);
        }
    }

    private void FinalizeAnswer(Question q, bool isRight, string chosen)
    {
        _autoNextCts?.Cancel();
        _sessionChosen[q.Id] = chosen;
        _sessionRevealed.Add(q.Id);
        _sessionResult[q.Id] = isRight;

        App.Store.RecordAttempt(q, isRight, chosen);

        if (isRight)
        {
            _combo++;
            if (_combo > _maxCombo) _maxCombo = _combo;
            ShowFeedbackBanner(true, _combo >= 2 ? $"答对了 · {_combo} 连斩！" : "答对了 · 斩！");
        }
        else
        {
            _combo = 0;
            ShowFeedbackBanner(false, $"答错了 · 正确答案：{q.Answer}");
            PlayShakeAnimation();
            TriggerSingleMistakeCoach(q, chosen);
        }

        RenderCurrentQuestion(animateDirection: 0);

        if (isRight && App.Store.Prefs.AutoNext)
        {
            _autoNextCts = new CancellationTokenSource();
            var ct = _autoNextCts.Token;
            var ms = (int)(App.Store.Prefs.DelaySeconds * 1000);
            _ = Task.Run(async () =>
            {
                try
                {
                    await Task.Delay(ms, ct);
                    DispatcherQueue.TryEnqueue(() => { if (!ct.IsCancellationRequested) GoNext(); });
                }
                catch { }
            }, ct);
        }
    }

    private void TriggerSingleMistakeCoach(Question q, string chosen)
    {
        if (!App.Store.Prefs.AiProactiveEnabled || !App.Store.HasValidApiKey) return;
        if (App.Store.SingleMistakeCache.ContainsKey(q.Id)) return;

        _coachCts?.Cancel();
        _coachCts = new CancellationTokenSource();
        var ct = _coachCts.Token;

        AiCoachSpinner.IsActive = true;
        AiCoachSpinner.Visibility = Visibility.Visible;

        _ = Task.Run(async () =>
        {
            var tip = await App.Store.FetchSingleMistakeCoachAsync(q, chosen, ct);
            DispatcherQueue.TryEnqueue(() =>
            {
                if (ct.IsCancellationRequested) return;
                AiCoachSpinner.IsActive = false;
                AiCoachSpinner.Visibility = Visibility.Collapsed;
                if (CurrentQuestion?.Id == q.Id)
                    RenderAiCoachPanel(q, Palette);
            });
        }, ct);
    }

    private void ShowFeedbackBanner(bool isRight, string text)
    {
        _bannerCts?.Cancel();
        _bannerCts = new CancellationTokenSource();
        var ct = _bannerCts.Token;

        FeedbackBanner.Background = new SolidColorBrush(isRight
            ? Color.FromArgb(240, 22, 163, 74)
            : Color.FromArgb(240, 220, 38, 38));
        FeedbackBannerIcon.Glyph = isRight ? "\uE73E" : "\uE711";
        FeedbackBannerText.Text = text;
        FeedbackBanner.Visibility = Visibility.Visible;

        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(1150, ct);
                DispatcherQueue.TryEnqueue(() =>
                {
                    if (!ct.IsCancellationRequested) FeedbackBanner.Visibility = Visibility.Collapsed;
                });
            }
            catch { }
        }, ct);
    }

    private void PlaySlideInAnimation(double fromX)
    {
        var anim = new DoubleAnimation
        {
            From = fromX,
            To = 0,
            Duration = new Duration(TimeSpan.FromMilliseconds(260)),
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut }
        };
        var sb = new Storyboard();
        Storyboard.SetTarget(anim, CardSlideTransform);
        Storyboard.SetTargetProperty(anim, "X");
        sb.Children.Add(anim);
        sb.Begin();
    }

    private void PlayShakeAnimation()
    {
        var anim = new DoubleAnimationUsingKeyFrames();
        anim.KeyFrames.Add(new LinearDoubleKeyFrame { KeyTime = TimeSpan.FromMilliseconds(45), Value = -10 });
        anim.KeyFrames.Add(new LinearDoubleKeyFrame { KeyTime = TimeSpan.FromMilliseconds(95), Value = 10 });
        anim.KeyFrames.Add(new LinearDoubleKeyFrame { KeyTime = TimeSpan.FromMilliseconds(145), Value = -7 });
        anim.KeyFrames.Add(new LinearDoubleKeyFrame { KeyTime = TimeSpan.FromMilliseconds(195), Value = 6 });
        anim.KeyFrames.Add(new LinearDoubleKeyFrame { KeyTime = TimeSpan.FromMilliseconds(245), Value = 0 });

        var sb = new Storyboard();
        Storyboard.SetTarget(anim, CardSlideTransform);
        Storyboard.SetTargetProperty(anim, "X");
        sb.Children.Add(anim);
        sb.Begin();
    }

    private async void GoNext()
    {
        CancelAllAsyncTasks();
        FollowUpInputBox.Text = "";
        FreeInputBox.Text = "";
        _followUpSending = false;
        FeedbackBanner.Visibility = Visibility.Collapsed;

        if (_queue.Count == 0) return;
        if (_currentIndex < _queue.Count - 1)
        {
            _currentIndex++;
            RenderCurrentQuestion(animateDirection: 1);
        }
        else
        {
            if (_sessionResult.Values.Any(v => !v) && App.Store.Prefs.AiProactiveEnabled && App.Store.HasValidApiKey)
                _ = App.Store.RunDiagnosisInBackgroundAsync(markUnread: true);
            await ShowSummaryDialogAsync();
        }
    }

    private void GoPrev()
    {
        CancelAllAsyncTasks();
        FollowUpInputBox.Text = "";
        FreeInputBox.Text = "";
        _followUpSending = false;
        FeedbackBanner.Visibility = Visibility.Collapsed;

        if (_currentIndex > 0)
        {
            _currentIndex--;
            RenderCurrentQuestion(animateDirection: -1);
        }
    }

    private async Task ShowSummaryDialogAsync()
    {
        var right = _sessionResult.Values.Count(v => v);
        var wrong = _sessionResult.Values.Count(v => !v);
        var acc = _sessionResult.Count == 0 ? 0 : (int)Math.Round(right * 100.0 / _sessionResult.Count);

        var dlg = new ContentDialog
        {
            XamlRoot = this.XamlRoot,
            Title = "本轮刷题完成",
            Content = $"共 {_queue.Count} 题 · 已斩 {right} 题 · 错题 {wrong} 题 · 最高连斩 {_maxCombo} · 正确率 {acc}%",
            PrimaryButtonText = wrong > 0 ? $"重刷这 {wrong} 道错题" : "再来一轮",
            SecondaryButtonText = "查看 AI 诊断仪表盘",
            CloseButtonText = "关闭"
        };
        var res = await dlg.ShowAsync();
        if (res == ContentDialogResult.Primary)
        {
            if (wrong > 0)
            {
                var wr = _queue.Where(q => _sessionResult.TryGetValue(q.Id, out var ok) && !ok).ToList();
                RebuildQueue(wr);
            }
            else RebuildQueue();
        }
        else if (res == ContentDialogResult.Secondary)
        {
            App.MainWindowInstance?.NavigateToTag("ai_diag");
        }
    }

    // MARK: - Event Handlers

    private void SlashMasterBtn_Click(object sender, RoutedEventArgs e)
    {
        if (CurrentQuestion is not { } q) return;
        CancelAllAsyncTasks();

        if (_scope.IsMasteredScope)
        {
            App.Store.UnmarkMastered(q.Id);
            ShowFeedbackBanner(true, "已移出「已掌握」，恢复到刷题队列");
        }
        else
        {
            App.Store.MarkMastered(q.Id);
            ShowFeedbackBanner(true, "已斩杀 · 收入「已掌握」");
        }

        _queue.RemoveAt(_currentIndex);
        if (_currentIndex >= _queue.Count) _currentIndex = Math.Max(0, _queue.Count - 1);
        FreeInputBox.Text = "";
        RenderCurrentQuestion(animateDirection: 1);
    }

    private void FavBtn_Click(object sender, RoutedEventArgs e)
    {
        if (CurrentQuestion is not { } q) return;
        App.Store.ToggleFavorite(q.Id);
        RenderCurrentQuestion(animateDirection: 0);
    }

    private void FilterBtn_Click(object sender, RoutedEventArgs e)
    {
        var store = App.Store;
        var root = new StackPanel { Width = 320, Spacing = 14 };
        root.Children.Add(new TextBlock { Text = "筛选与刷题设置", FontSize = 15, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });

        // 题型筛选（3x2 网格，防止裁切）
        root.Children.Add(new TextBlock { Text = "题型筛选", FontSize = 12.5, Opacity = 0.72 });
        var grid = new Grid { ColumnSpacing = 8, RowSpacing = 8 };
        for (var c = 0; c < 3; c++) grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        for (var r = 0; r < 2; r++) grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var flyout = new Flyout { Content = root };

        for (var i = 0; i < _typeFilters.Length; i++)
        {
            var t = _typeFilters[i];
            var btn = new Button
            {
                Content = t,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                CornerRadius = new CornerRadius(7),
                Style = t == _selectedType ? (Style)Application.Current.Resources["AccentButtonStyle"] : null
            };
            btn.Click += (_, _) =>
            {
                _selectedType = t;
                flyout.Hide();
                RebuildQueue();
            };
            Grid.SetRow(btn, i / 3);
            Grid.SetColumn(btn, i % 3);
            grid.Children.Add(btn);
        }
        root.Children.Add(grid);

        // 背景主题
        root.Children.Add(new TextBlock { Text = "背景主题", FontSize = 12.5, Opacity = 0.72 });
        var themePanel = new Grid { ColumnSpacing = 8 };
        for (var c = 0; c < 3; c++) themePanel.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        (string label, AppThemeMode mode)[] themes = { ("深色", AppThemeMode.Dark), ("浅色", AppThemeMode.Light), ("护眼米色", AppThemeMode.Beige) };
        for (var i = 0; i < themes.Length; i++)
        {
            var (lbl, m) = themes[i];
            var tb = new Button
            {
                Content = lbl,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                CornerRadius = new CornerRadius(7),
                Style = store.Prefs.ThemeMode == m ? (Style)Application.Current.Resources["AccentButtonStyle"] : null
            };
            tb.Click += (_, _) =>
            {
                store.Prefs.ThemeMode = m;
                store.SavePrefs();
                flyout.Hide();
                RenderCurrentQuestion(animateDirection: 0);
            };
            Grid.SetColumn(tb, i);
            themePanel.Children.Add(tb);
        }
        root.Children.Add(themePanel);

        // 乱序与自动切题
        var shuffleToggle = new ToggleSwitch { Header = "随机乱序出题", IsOn = store.Prefs.ShuffleOrder };
        shuffleToggle.Toggled += (_, _) => { store.Prefs.ShuffleOrder = shuffleToggle.IsOn; store.SavePrefs(); RebuildQueue(); };
        root.Children.Add(shuffleToggle);

        var autoNextToggle = new ToggleSwitch { Header = "答对后自动切下一题", IsOn = store.Prefs.AutoNext };
        autoNextToggle.Toggled += (_, _) => { store.Prefs.AutoNext = autoNextToggle.IsOn; store.SavePrefs(); };
        root.Children.Add(autoNextToggle);

        var delaySlider = new Slider
        {
            Header = $"答对停留时间（{store.Prefs.DelaySeconds:0.0} 秒）",
            Minimum = 0.5,
            Maximum = 5.0,
            StepFrequency = 0.5,
            Value = store.Prefs.DelaySeconds
        };
        delaySlider.ValueChanged += (_, args) =>
        {
            store.Prefs.DelaySeconds = args.NewValue;
            delaySlider.Header = $"答对停留时间（{args.NewValue:0.0} 秒）";
            store.SavePrefs();
        };
        root.Children.Add(delaySlider);

        var bottomBtns = new Grid { ColumnSpacing = 8 };
        bottomBtns.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bottomBtns.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var retryWrong = new Button { Content = "重刷本轮错题", HorizontalAlignment = HorizontalAlignment.Stretch };
        retryWrong.Click += (_, _) =>
        {
            var wr = _queue.Where(q => _sessionResult.TryGetValue(q.Id, out var ok) && !ok).ToList();
            flyout.Hide();
            if (wr.Count > 0) RebuildQueue(wr);
        };
        var restart = new Button
        {
            Content = "重新开始",
            HorizontalAlignment = HorizontalAlignment.Stretch,
            Style = (Style)Application.Current.Resources["AccentButtonStyle"]
        };
        restart.Click += (_, _) => { flyout.Hide(); RebuildQueue(); };
        Grid.SetColumn(retryWrong, 0);
        Grid.SetColumn(restart, 1);
        bottomBtns.Children.Add(retryWrong);
        bottomBtns.Children.Add(restart);
        root.Children.Add(bottomBtns);

        flyout.ShowAt(FilterBtn);
    }

    private void ConfirmMultiBtn_Click(object sender, RoutedEventArgs e)
    {
        if (CurrentQuestion is not { } q) return;
        var picked = string.Concat((_multiPicked.GetValueOrDefault(q.Id) ?? new HashSet<string>()).OrderBy(x => x));
        if (string.IsNullOrEmpty(picked)) return;
        FinalizeAnswer(q, picked == q.Answer, picked);
    }

    private void FreeInputBox_KeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (CurrentQuestion is { } q && q.Type == "填空题" && e.Key == VirtualKey.Enter)
        {
            _sessionRevealed.Add(q.Id);
            RenderCurrentQuestion(animateDirection: 0);
        }
    }

    private void RevealFreeBtn_Click(object sender, RoutedEventArgs e)
    {
        if (CurrentQuestion is not { } q) return;
        _sessionRevealed.Add(q.Id);
        RenderCurrentQuestion(animateDirection: 0);
    }

    private void MarkRightFreeBtn_Click(object sender, RoutedEventArgs e)
    {
        if (CurrentQuestion is { } q) FinalizeAnswer(q, true, "已掌握");
    }

    private void MarkWrongFreeBtn_Click(object sender, RoutedEventArgs e)
    {
        if (CurrentQuestion is { } q) FinalizeAnswer(q, false, "未记住");
    }

    private void PrevBtn_Click(object sender, RoutedEventArgs e) => GoPrev();
    private void NextBtn_Click(object sender, RoutedEventArgs e) => GoNext();
    private void EmptyImportBtn_Click(object sender, RoutedEventArgs e) => App.MainWindowInstance?.NavigateToTag("import_bank");

    private void QuestionScroll_ManipulationCompleted(object sender, ManipulationCompletedRoutedEventArgs e)
    {
        var dx = e.Cumulative.Translation.X;
        var dy = e.Cumulative.Translation.Y;
        if (Math.Abs(dx) > 75 && Math.Abs(dx) > Math.Abs(dy) * 1.6)
        {
            if (dx < 0) GoNext();
            else GoPrev();
        }
    }

    private void Page_KeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (FocusManager.GetFocusedElement(this.XamlRoot) is TextBox) return;
        if (e.Key == VirtualKey.Left) { GoPrev(); e.Handled = true; }
        else if (e.Key == VirtualKey.Right) { GoNext(); e.Handled = true; }
        else if (CurrentQuestion is { } q && q.Type is "单选题" or "判断题" && !_sessionResult.ContainsKey(q.Id))
        {
            int idx = e.Key switch
            {
                VirtualKey.Number1 or VirtualKey.A => 0,
                VirtualKey.Number2 or VirtualKey.B => 1,
                VirtualKey.Number3 or VirtualKey.C => 2,
                VirtualKey.Number4 or VirtualKey.D => 3,
                _ => -1
            };
            if (idx >= 0 && idx < q.Options.Count)
            {
                var opt = q.Options[idx];
                FinalizeAnswer(q, opt.Key == q.Answer, opt.Key);
                e.Handled = true;
            }
        }
    }

    // MARK: - Multi-turn Streaming Follow-up Chat

    private void QuickAskBtn_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button b && b.Content is string text && CurrentQuestion is { } q)
            SendFollowUp(q, text);
    }

    private void FollowUpInputBox_KeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter && CurrentQuestion is { } q)
        {
            e.Handled = true;
            SendFollowUp(q, FollowUpInputBox.Text);
        }
    }

    private void SendFollowUpBtn_Click(object sender, RoutedEventArgs e)
    {
        if (CurrentQuestion is { } q) SendFollowUp(q, FollowUpInputBox.Text);
    }

    private void ClearChatBtn_Click(object sender, RoutedEventArgs e)
    {
        if (CurrentQuestion is not { } q) return;
        App.Store.QuestionChats[q.Id] = new();
        RenderAiCoachPanel(q, Palette);
    }

    private void SendFollowUp(Question q, string text)
    {
        var trimmed = (text ?? "").Trim();
        if (string.IsNullOrEmpty(trimmed) || !App.Store.HasValidApiKey || _followUpSending) return;

        FollowUpInputBox.Text = "";
        _followUpSending = true;
        _followUpCts?.Cancel();
        _followUpCts = new CancellationTokenSource();
        var ct = _followUpCts.Token;

        if (!App.Store.QuestionChats.TryGetValue(q.Id, out var history))
        {
            history = new List<CoachMessage>();
            App.Store.QuestionChats[q.Id] = history;
        }
        history.Add(new CoachMessage { Role = "user", Content = trimmed });
        var assistantMsg = new CoachMessage { Role = "assistant", Content = "" };
        history.Add(assistantMsg);

        AiCoachSpinner.IsActive = true;
        AiCoachSpinner.Visibility = Visibility.Visible;
        RenderAiCoachPanel(q, Palette);

        var chosen = _sessionChosen.GetValueOrDefault(q.Id, "未记录");
        var apiMsgs = new List<AiService.ChatMessage>
        {
            new("system", PromptTemplateEngine.RenderFollowUpSystem(App.Store.ActiveBank, q, chosen))
        };
        if (App.Store.SingleMistakeCache.TryGetValue(q.Id, out var tip) && !string.IsNullOrEmpty(tip))
            apiMsgs.Add(new("assistant", tip));
        foreach (var m in history.Where(m => m.Id != assistantMsg.Id))
            apiMsgs.Add(new(m.Role, m.Content));

        var url = App.Store.Prefs.ApiUrl;
        var key = App.Store.Prefs.ApiKey;
        var model = App.Store.Prefs.ApiModel;

        _ = Task.Run(async () =>
        {
            var acc = new System.Text.StringBuilder();
            var lastPush = DateTime.MinValue;
            try
            {
                var final = await AiService.StreamChatAsync(url, key, model, apiMsgs, chunk =>
                {
                    acc.Append(chunk);
                    var now = DateTime.UtcNow;
                    if ((now - lastPush).TotalMilliseconds >= 65)
                    {
                        lastPush = now;
                        var snap = acc.ToString();
                        DispatcherQueue.TryEnqueue(() =>
                        {
                            assistantMsg.Content = snap;
                            if (CurrentQuestion?.Id == q.Id) RenderAiCoachPanel(q, Palette);
                        });
                    }
                }, maxTokens: 600, ct: ct);

                DispatcherQueue.TryEnqueue(() =>
                {
                    assistantMsg.Content = string.IsNullOrEmpty(final) ? acc.ToString() : final;
                    _followUpSending = false;
                    AiCoachSpinner.IsActive = false;
                    AiCoachSpinner.Visibility = Visibility.Collapsed;
                    if (CurrentQuestion?.Id == q.Id) RenderAiCoachPanel(q, Palette);
                });
            }
            catch (Exception ex)
            {
                DispatcherQueue.TryEnqueue(() =>
                {
                    assistantMsg.Content = $"追问失败：{ex.Message}";
                    _followUpSending = false;
                    AiCoachSpinner.IsActive = false;
                    AiCoachSpinner.Visibility = Visibility.Collapsed;
                    if (CurrentQuestion?.Id == q.Id) RenderAiCoachPanel(q, Palette);
                });
            }
        }, ct);
    }
}
