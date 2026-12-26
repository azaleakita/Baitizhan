using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using WinRT.Interop;
using AIExamSlash.Models;
using AIExamSlash.Pages;

namespace AIExamSlash;

public sealed partial class MainWindow : Window
{
    private string _currentTag = "slash_all";
    private bool _suppressNav;

    public MainWindow()
    {
        this.InitializeComponent();
        ConfigureWindowChrome();

        App.Store.StateChanged += OnStoreStateChanged;
        Activated += MainWindow_Activated;
        Closed += MainWindow_Closed;

        ApplyTheme();
        RebuildSidebar();
        NavigateToTag("slash_all");

        if (App.Store.IsCloudSyncConfigured && App.Store.Prefs.CloudAutoSyncEnabled)
        {
            App.Store.StartCloudSyncMonitoring();
            _ = App.Store.SyncWithCloudDriveAsync("launch");
        }
    }

    private void MainWindow_Activated(object sender, WindowActivatedEventArgs args)
    {
        if (args.WindowActivationState != WindowActivationState.Deactivated)
        {
            ApplyTheme();
            if (App.Store.IsCloudSyncConfigured && App.Store.Prefs.CloudAutoSyncEnabled)
            {
                App.Store.StartCloudSyncMonitoring();
                _ = App.Store.SyncWithCloudDriveAsync("foreground");
            }
        }
    }

    private void MainWindow_Closed(object sender, WindowEventArgs args)
    {
        App.Store.StopCloudSyncMonitoring();
    }

    private void ConfigureWindowChrome()
    {
        try
        {
            SystemBackdrop = new MicaBackdrop();
        }
        catch { }

        var hwnd = WindowNative.GetWindowHandle(this);
        var windowId = Win32Interop.GetWindowIdFromWindow(hwnd);
        var appWindow = AppWindow.GetFromWindowId(windowId);
        appWindow.Resize(new Windows.Graphics.SizeInt32(1220, 820));

        var icoPath = Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon.ico");
        if (File.Exists(icoPath))
            appWindow.SetIcon(icoPath);
    }

    private void OnStoreStateChanged()
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            ApplyTheme();
            RebuildSidebar();
        });
    }

    public void ApplyTheme()
    {
        var mode = App.Store.Prefs.ThemeMode;
        RootGrid.RequestedTheme = SurfacePalette.ResolveElementTheme(mode);
        var palette = SurfacePalette.ForMode(mode);
        RootGrid.Background = palette.Canvas;
    }

    public void RebuildSidebar()
    {
        _suppressNav = true;
        try
        {
            var store = App.Store;
            NavView.MenuItems.Clear();

            // 1. 题库分类
            NavView.MenuItems.Add(new NavigationViewItemHeader { Content = "题库分类" });
            NavView.MenuItems.Add(MakeNavItem("slash_all", "全部题目", $"待刷 {store.ActivePracticeQuestions.Count} 题", "\uE8F1"));

            foreach (var ch in store.ActiveChapters)
            {
                var rem = store.RemainingCountForChapter(ch.Id);
                var sub = rem == ch.Count ? $"{ch.Count} 题" : $"待刷 {rem} / {ch.Count} 题";
                NavView.MenuItems.Add(MakeNavItem($"ch:{ch.Id}", ch.Label, sub, ch.Glyph));
            }

            // 1.5 按考频刷题（当前题库包含考频标签时自动显示）
            if (store.HasFrequencyTags)
            {
                NavView.MenuItems.Add(new NavigationViewItemHeader { Content = "按考频刷题" });
                NavView.MenuItems.Add(MakeNavItem("freq:高频", "高频题", $"待刷 {store.RemainingCountForFrequency("高频")} / {store.TotalCountForFrequency("高频")} 题", "\uE945"));
                NavView.MenuItems.Add(MakeNavItem("freq:中频", "中频题", $"待刷 {store.RemainingCountForFrequency("中频")} / {store.TotalCountForFrequency("中频")} 题", "\uE9D9"));
                NavView.MenuItems.Add(MakeNavItem("freq:低频", "低频题", $"待刷 {store.RemainingCountForFrequency("低频")} / {store.TotalCountForFrequency("低频")} 题", "\uE8F1"));
                NavView.MenuItems.Add(MakeNavItem("freq:高中频", "高+中频冲刺", $"待刷 {store.RemainingCountForFrequency("高中频")} / {store.TotalCountForFrequency("高中频")} 题", "\uE70F"));
            }

            // 2. 错题与掌握
            NavView.MenuItems.Add(new NavigationViewItemHeader { Content = "错题与掌握" });
            var wCnt = store.WrongQuestions.Count;
            var tCnt = store.WrongTierCount;
            var wSub = (wCnt > 0 && tCnt > 1) ? $"{wCnt} 题 · {tCnt} 级" : $"{wCnt} 题";
            NavView.MenuItems.Add(MakeNavItem("slash_wrong", "错题本", wSub, "\uE7BA"));
            NavView.MenuItems.Add(MakeNavItem("slash_mastered", "已掌握", $"{store.MasteredQuestions.Count} 题", "\uE73E"));
            NavView.MenuItems.Add(MakeNavItem("slash_fav", "收藏", $"{store.FavoriteQuestions.Count} 题", "\uE734"));
            NavView.MenuItems.Add(MakeNavItem("notes_board", "笔记", $"{store.NotedQuestions.Count} 条便签", "\uE70B"));
            NavView.MenuItems.Add(MakeNavItem("bank_search", "全册检索", "关键词查找", "\uE721"));

            // 3. 模拟考试
            NavView.MenuItems.Add(new NavigationViewItemHeader { Content = "模拟考试" });
            NavView.MenuItems.Add(MakeNavItem("exam_mode", "考试模式", "随机抽题组卷", "\uE70F"));
            var examSub = store.ExamRecords.Count == 0
                ? "暂无成绩记录"
                : $"{store.ExamRecords.Count} 次 · 均分 {store.AverageExamPercentage ?? 0:0}%";
            NavView.MenuItems.Add(MakeNavItem("exam_history", "考试记录", examSub, "\uE9D9"));

            // 4. 分析与管理
            NavView.MenuItems.Add(new NavigationViewItemHeader { Content = "分析与管理" });
            NavView.MenuItems.Add(MakeNavItem("stats", "刷题记录", $"累计 {store.TotalAttempts} 次", "\uE9D2"));
            var aiSub = store.IsAutoDiagnosing
                ? "正在自动分析..."
                : (store.HasUnreadAiReport ? "有新诊断建议 ✨" : "可视化仪表盘");
            NavView.MenuItems.Add(MakeNavItem("ai_diag", "AI 诊断", aiSub, "\uE945"));
            NavView.MenuItems.Add(MakeNavItem("import_bank", "导入题库", "AI 识别全科", "\uE896"));
            NavView.MenuItems.Add(MakeNavItem("settings", "设置", "云同步 · API · 科目", "\uE713"));

            // 更新左下角科目切换按钮
            if (store.Banks.Count == 0)
            {
                BankSwitcherIcon.Glyph = "\uE896";
                BankSwitcherTitle.Text = "请导入题库";
                BankSwitcherSubtitle.Text = "点击导入第一个科目";
            }
            else
            {
                BankSwitcherIcon.Glyph = store.ActiveBank.DisplayGlyph;
                BankSwitcherTitle.Text = store.ActiveBank.Name;
                BankSwitcherSubtitle.Text = $"共 {store.AllQuestions.Count} 题 · 切换题库";
            }

            // 保持当前选中高亮
            foreach (var obj in NavView.MenuItems)
            {
                if (obj is NavigationViewItem item && item.Tag as string == _currentTag)
                {
                    NavView.SelectedItem = item;
                    break;
                }
            }
        }
        finally
        {
            _suppressNav = false;
        }
    }

    private static NavigationViewItem MakeNavItem(string tag, string title, string subtitle, string glyph)
    {
        var panel = new StackPanel { Spacing = 1 };
        panel.Children.Add(new TextBlock { Text = title, FontSize = 13.5, TextTrimming = TextTrimming.CharacterEllipsis });
        panel.Children.Add(new TextBlock { Text = subtitle, FontSize = 11, Opacity = 0.65 });

        return new NavigationViewItem
        {
            Tag = tag,
            Icon = new FontIcon { Glyph = glyph },
            Content = panel
        };
    }

    private void NavView_SelectionChanged(NavigationView sender, NavigationViewSelectionChangedEventArgs args)
    {
        if (_suppressNav) return;
        if (args.SelectedItem is NavigationViewItem item && item.Tag is string tag)
        {
            NavigateToTag(tag);
        }
    }

    public void NavigateToTag(string tag)
    {
        _currentTag = tag;
        _suppressNav = true;
        foreach (var obj in NavView.MenuItems)
        {
            if (obj is NavigationViewItem item && item.Tag as string == tag)
            {
                NavView.SelectedItem = item;
                break;
            }
        }
        _suppressNav = false;

        var store = App.Store;
        if (tag == "slash_all")
        {
            ContentFrame.Navigate(typeof(SlashPage), new SlashScopeArgs($"{store.ActiveBank.Name} · 全部题目", "all", null, false));
        }
        else if (tag.StartsWith("ch:"))
        {
            var chId = tag[3..];
            var label = store.ActiveChapters.FirstOrDefault(c => c.Id == chId)?.Label ?? chId;
            ContentFrame.Navigate(typeof(SlashPage), new SlashScopeArgs($"{store.ActiveBank.Name} · {label}", "chapter", chId, false));
        }
        else if (tag.StartsWith("freq:"))
        {
            var freq = tag[5..];
            var title = freq switch
            {
                "高频" => "高频题",
                "中频" => "中频题",
                "低频" => "低频题",
                "高中频" => "高+中频冲刺",
                _ => $"{freq}题"
            };
            ContentFrame.Navigate(typeof(SlashPage), new SlashScopeArgs($"{store.ActiveBank.Name} · {title}", "frequency", freq, false));
        }
        else if (tag == "slash_wrong")
        {
            ContentFrame.Navigate(typeof(SlashPage), new SlashScopeArgs($"{store.ActiveBank.Name} · 错题本", "wrong", null, false));
        }
        else if (tag == "slash_mastered")
        {
            ContentFrame.Navigate(typeof(SlashPage), new SlashScopeArgs($"{store.ActiveBank.Name} · 已掌握", "mastered", null, true));
        }
        else if (tag == "slash_fav")
        {
            ContentFrame.Navigate(typeof(SlashPage), new SlashScopeArgs($"{store.ActiveBank.Name} · 收藏", "fav", null, false));
        }
        else if (tag == "notes_board")
        {
            ContentFrame.Navigate(typeof(NotesBoardPage));
        }
        else if (tag == "bank_search")
        {
            ContentFrame.Navigate(typeof(BankSearchPage));
        }
        else if (tag == "exam_mode")
        {
            ContentFrame.Navigate(typeof(ExamModePage));
        }
        else if (tag == "exam_history")
        {
            ContentFrame.Navigate(typeof(ExamHistoryPage));
        }
        else if (tag == "stats")
        {
            ContentFrame.Navigate(typeof(StatsPage));
        }
        else if (tag == "ai_diag")
        {
            ContentFrame.Navigate(typeof(DiagnosisDashboardPage));
        }
        else if (tag == "import_bank")
        {
            ContentFrame.Navigate(typeof(ImportBankPage));
        }
        else if (tag == "settings")
        {
            ContentFrame.Navigate(typeof(SettingsPage));
        }
    }

    private void BankSwitcherButton_Click(object sender, RoutedEventArgs e)
    {
        var store = App.Store;
        if (store.Banks.Count == 0)
        {
            NavigateToTag("import_bank");
            return;
        }

        var flyout = new MenuFlyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.Top };
        foreach (var bank in store.Banks)
        {
            var isCurrent = bank.Id == store.Prefs.ActiveBankId;
            var mi = new MenuFlyoutItem
            {
                Text = $"{bank.Name}（{bank.QuestionCount} 题）",
                Icon = new FontIcon { Glyph = isCurrent ? "\uE73E" : bank.DisplayGlyph }
            };
            var capturedId = bank.Id;
            mi.Click += (_, _) =>
            {
                store.SelectBank(capturedId);
                NavigateToTag("slash_all");
            };
            flyout.Items.Add(mi);
        }
        flyout.Items.Add(new MenuFlyoutSeparator());
        var importItem = new MenuFlyoutItem
        {
            Text = "AI 智能导入新科目 / 题库…",
            Icon = new FontIcon { Glyph = "\uE710" }
        };
        importItem.Click += (_, _) => NavigateToTag("import_bank");
        flyout.Items.Add(importItem);

        flyout.ShowAt(BankSwitcherButton);
    }
}
