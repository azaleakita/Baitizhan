using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Navigation;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Windows.UI;
using AIExamSlash.Models;

namespace AIExamSlash.Pages;

public sealed partial class DiagnosisDashboardPage : Page
{
    private static readonly Color[] SliceColors =
    {
        Color.FromArgb(255, 89, 143, 250),  // Indigo Blue
        Color.FromArgb(255, 245, 148, 56),  // Warm Amber
        Color.FromArgb(255, 56, 194, 158),  // Mint Teal
        Color.FromArgb(255, 235, 97, 122),  // Soft Coral
        Color.FromArgb(255, 173, 117, 240)  // Lavender
    };

    public DiagnosisDashboardPage()
    {
        this.InitializeComponent();
        Loaded += (_, _) =>
        {
            App.Store.StateChanged += OnStoreChanged;
            RenderDashboard();
        };
        Unloaded += (_, _) => App.Store.StateChanged -= OnStoreChanged;
    }

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        var store = App.Store;
        store.HasUnreadAiReport = false;
        var parsed = ParsedDiagnosisReport.Parse(store.BankState.LastAiReport);
        if (store.Prefs.AiProactiveEnabled && store.HasValidApiKey && !store.IsAutoDiagnosing && store.AllQuestions.Count > 0)
        {
            if (!parsed.HasStructuredData || store.WrongsSinceLastAi > 0)
                _ = store.RunDiagnosisInBackgroundAsync(markUnread: false);
        }
    }

    private void OnStoreChanged() => DispatcherQueue.TryEnqueue(RenderDashboard);

    private void RenderDashboard()
    {
        var store = App.Store;
        var pal = SurfacePalette.ForMode(store.Prefs.ThemeMode);
        var parsed = ParsedDiagnosisReport.Parse(store.BankState.LastAiReport);

        PageRoot.Background = pal.Canvas;
        HeaderTitleText.Text = $"{store.ActiveBank.Name} · AI 诊断仪表盘";
        HeaderTitleText.Foreground = pal.TextPrimary;
        HeaderSubText.Text = !store.HasValidApiKey
            ? "尚未配置 API Key，请先前往「设置」填入模型密钥"
            : $"模型：{store.Prefs.ApiModel}  ·  已接入固定结构 Skill 模板{(string.IsNullOrEmpty(store.BankState.LastAiTime) ? "" : $"  ·  更新于 {store.BankState.LastAiTime}")}";
        HeaderSubText.Foreground = pal.TextSecondary;

        StreamingBadge.Visibility = store.IsAutoDiagnosing ? Visibility.Visible : Visibility.Collapsed;
        RefreshBtn.IsEnabled = !store.IsAutoDiagnosing;
        RefreshBtnLabel.Text = store.IsAutoDiagnosing ? "分析中..." : "刷新诊断";

        // 章节统计
        var chStats = store.ActiveChapters.Select(ch =>
        {
            var qs = store.AllQuestions.Where(q => q.ChapterId == ch.Id).ToList();
            var wr = qs.Count(store.IsWrongOrKey);
            var rate = qs.Count == 0 ? 0.0 : (double)wr / qs.Count;
            return (ch.Id, ch.Label, Wrongs: wr, Total: qs.Count, Rate: rate);
        }).ToList();

        var masteryRate = store.AllQuestions.Count == 0
            ? "—"
            : $"{Math.Max(0, store.AllQuestions.Count - store.WrongQuestions.Count) * 100.0 / store.AllQuestions.Count:0.0}%";
        var topRiskCh = chStats.Count > 0 ? chStats.OrderByDescending(c => c.Rate).First().Label : "—";
        var ratingText = !string.IsNullOrEmpty(parsed.RatingBadge)
            ? parsed.RatingBadge
            : (store.IsAutoDiagnosing ? "评估中" : "待诊断");

        // 顶部 6 宫格 KPI 卡片
        KpiGrid.Children.Clear();
        AddKpiCard(0, "错题 / 重点", store.WrongQuestions.Count.ToString(), "\uE7BA", pal.OrangeText, pal);
        AddKpiCard(1, "题库掌握率", masteryRate, "\uE73E", pal.GreenText, pal);
        AddKpiCard(2, "最高危章节", topRiskCh, "\uE945", pal.RedText, pal);
        AddKpiCard(3, "累计刷题", store.TotalAttempts.ToString(), "\uE945", pal.TextPrimary, pal);
        AddKpiCard(4, "收藏夹", store.FavoriteQuestions.Count.ToString(), "\uE734", pal.TextPrimary, pal);
        AddKpiCard(5, "AI 备考评级", ratingText, "\uE735", pal.Accent, pal);

        // 错误提示
        if (!string.IsNullOrEmpty(store.LastAutoAiError))
        {
            ErrorBanner.Visibility = Visibility.Visible;
            ErrorBanner.Background = pal.WrongFill;
            ErrorBannerText.Text = store.LastAutoAiError;
            ErrorBannerText.Foreground = pal.RedText;
        }
        else ErrorBanner.Visibility = Visibility.Collapsed;

        // 一句话总评横幅
        if (!string.IsNullOrEmpty(parsed.SummaryLine))
        {
            SummaryBanner.Visibility = Visibility.Visible;
            SummaryBanner.Background = new SolidColorBrush(Color.FromArgb(26, 96, 165, 250));
            SummaryBanner.BorderBrush = new SolidColorBrush(Color.FromArgb(80, 96, 165, 250));
            SummaryBannerText.Text = parsed.SummaryLine;
            SummaryBannerText.Foreground = pal.TextPrimary;
        }
        else SummaryBanner.Visibility = Visibility.Collapsed;

        // 统一 4 张 Bento 卡片表面样式
        foreach (var card in new[] { PieCard, ChapterRiskCard, ConfusionCard, ActionCard })
        {
            card.Background = pal.CardFill;
            card.BorderBrush = pal.CardBorder;
        }

        // 1. 错因环形饼状图
        PieContentHost.Children.Clear();
        if (parsed.PieSlices.Count > 0)
            PieContentHost.Children.Add(BuildDonutPieChart(parsed.PieSlices, pal));
        else if (store.IsAutoDiagnosing)
            PieContentHost.Children.Add(BuildStatusPlaceholder("正在流式生成错因分布饼图...", true, pal));
        else
            PieContentHost.Children.Add(BuildStatusPlaceholder("点击右上角「刷新诊断」生成可视化错因饼图", false, pal));

        // 2. 章节风险排行
        ChapterRiskPanel.Children.Clear();
        if (chStats.Count == 0)
        {
            ChapterRiskPanel.Children.Add(BuildStatusPlaceholder("请先导入题库查看章节风险排行", false, pal));
        }
        else
        {
            foreach (var ch in chStats.OrderByDescending(c => c.Rate))
            {
                var prefix = ch.Label.Length >= 3 ? ch.Label[..3] : ch.Label;
                var aiRisk = parsed.ChapterRisks.FirstOrDefault(r => r.Chapter.Contains(prefix) || ch.Label.Contains(r.Chapter));
                var pct = (int)Math.Round(ch.Rate * 100);
                var level = aiRisk?.Level ?? (pct >= 15 ? "高危" : (pct >= 8 ? "中危" : "低危"));
                var riskColor = level.Contains("高")
                    ? Color.FromArgb(255, 239, 68, 68)
                    : (level.Contains("中") ? Color.FromArgb(255, 249, 115, 22) : Color.FromArgb(255, 34, 197, 94));

                var row = new StackPanel { Spacing = 6 };
                var header = new Grid();
                var left = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                left.Children.Add(new TextBlock { Text = ch.Label, FontSize = 14, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = pal.TextPrimary });
                left.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(7, 2, 7, 2),
                    Background = new SolidColorBrush(Color.FromArgb(40, riskColor.R, riskColor.G, riskColor.B)),
                    Child = new TextBlock { Text = level, FontSize = 11, FontWeight = Microsoft.UI.Text.FontWeights.Bold, Foreground = new SolidColorBrush(riskColor) }
                });
                header.Children.Add(left);
                header.Children.Add(new TextBlock
                {
                    Text = $"{ch.Wrongs}/{ch.Total} 题 · {pct}%",
                    FontSize = 12,
                    Foreground = pal.TextSecondary,
                    HorizontalAlignment = HorizontalAlignment.Right,
                    VerticalAlignment = VerticalAlignment.Center
                });
                row.Children.Add(header);

                var pb = new ProgressBar
                {
                    Minimum = 0,
                    Maximum = 100,
                    Value = Math.Min(100, Math.Max(4, pct * 2.5)),
                    Foreground = new SolidColorBrush(riskColor),
                    Height = 6
                };
                row.Children.Add(pb);

                if (!string.IsNullOrWhiteSpace(aiRisk?.Detail))
                {
                    row.Children.Add(new TextBlock
                    {
                        Text = aiRisk!.Detail,
                        FontSize = 12,
                        Foreground = pal.TextSecondary,
                        TextWrapping = TextWrapping.Wrap
                    });
                }
                ChapterRiskPanel.Children.Add(row);
            }
        }

        // 3. 易混概念秒杀卡
        ConfusionPanel.Children.Clear();
        if (parsed.Confusions.Count > 0)
        {
            foreach (var pair in parsed.Confusions)
            {
                var box = new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(12),
                    Background = pal.Canvas,
                    Child = new StackPanel
                    {
                        Spacing = 8,
                        Children =
                        {
                            new StackPanel
                            {
                                Orientation = Orientation.Horizontal,
                                Spacing = 8,
                                Children =
                                {
                                    new Border
                                    {
                                        CornerRadius = new CornerRadius(7),
                                        Padding = new Thickness(10, 4, 10, 4),
                                        Background = new SolidColorBrush(Color.FromArgb(36, 96, 165, 250)),
                                        Child = new TextBlock { Text = pair.Left, FontSize = 13.5, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = pal.TextPrimary }
                                    },
                                    new TextBlock { Text = "vs", FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.Bold, Foreground = pal.TextSecondary, VerticalAlignment = VerticalAlignment.Center },
                                    new Border
                                    {
                                        CornerRadius = new CornerRadius(7),
                                        Padding = new Thickness(10, 4, 10, 4),
                                        Background = new SolidColorBrush(Color.FromArgb(36, 251, 146, 60)),
                                        Child = new TextBlock { Text = pair.Right, FontSize = 13.5, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = pal.TextPrimary }
                                    }
                                }
                            },
                            new TextBlock
                            {
                                Text = $"口诀：{pair.Tip}",
                                FontSize = 13,
                                Foreground = pal.TextSecondary,
                                TextWrapping = TextWrapping.Wrap,
                                IsTextSelectionEnabled = true
                            }
                        }
                    }
                };
                ConfusionPanel.Children.Add(box);
            }
        }
        else if (store.IsAutoDiagnosing)
            ConfusionPanel.Children.Add(BuildStatusPlaceholder("正在提炼易混概念对照卡...", true, pal));
        else
            ConfusionPanel.Children.Add(BuildStatusPlaceholder("诊断完成后将自动提取你的高频易混概念", false, pal));

        // 4. 考前冲刺行动清单
        ActionPanel.Children.Clear();
        if (parsed.Actions.Count > 0)
        {
            foreach (var act in parsed.Actions)
            {
                var pColor = act.Priority.Contains('0')
                    ? Color.FromArgb(255, 220, 38, 38)
                    : (act.Priority.Contains('1') ? Color.FromArgb(255, 234, 88, 12) : Color.FromArgb(255, 59, 130, 246));

                var row = new Grid { ColumnSpacing = 10 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

                var badge = new Border
                {
                    CornerRadius = new CornerRadius(6),
                    Padding = new Thickness(8, 4, 8, 4),
                    VerticalAlignment = VerticalAlignment.Top,
                    Background = new SolidColorBrush(pColor),
                    Child = new TextBlock { Text = act.Priority, FontSize = 11.5, FontWeight = Microsoft.UI.Text.FontWeights.Bold, Foreground = new SolidColorBrush(Colors.White) }
                };
                row.Children.Add(badge);

                var info = new StackPanel { Spacing = 4 };
                info.Children.Add(new TextBlock { Text = act.Title, FontSize = 14, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = pal.TextPrimary });
                info.Children.Add(new TextBlock { Text = act.Detail, FontSize = 13, Foreground = pal.TextSecondary, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
                Grid.SetColumn(info, 1);
                row.Children.Add(info);

                ActionPanel.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(12),
                    Background = pal.Canvas,
                    Child = row
                });
            }
        }
        else if (store.IsAutoDiagnosing)
            ActionPanel.Children.Add(BuildStatusPlaceholder("正在生成考前冲刺清单...", true, pal));
        else
            ActionPanel.Children.Add(BuildStatusPlaceholder("诊断完成后将给出分优先级复习步骤", false, pal));
    }

    private void AddKpiCard(int col, string title, string value, string glyph, SolidColorBrush valueBrush, SurfacePalette pal)
    {
        var inner = new Grid();
        inner.Children.Add(new FontIcon
        {
            Glyph = glyph,
            FontSize = 44,
            Foreground = valueBrush,
            Opacity = 0.10,
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(0, 0, -4, -6)
        });

        var stack = new StackPanel { Spacing = 8, Padding = new Thickness(15) };
        stack.Children.Add(new TextBlock { Text = title, FontSize = 12.5, Foreground = pal.TextSecondary, TextTrimming = TextTrimming.CharacterEllipsis });
        stack.Children.Add(new TextBlock { Text = value, FontSize = 22, FontWeight = Microsoft.UI.Text.FontWeights.Bold, Foreground = valueBrush, TextTrimming = TextTrimming.CharacterEllipsis });
        inner.Children.Add(stack);

        var card = new Border
        {
            Height = 104,
            CornerRadius = new CornerRadius(14),
            Background = pal.CardFill,
            BorderBrush = pal.CardBorder,
            BorderThickness = new Thickness(1),
            Child = inner
        };
        Grid.SetColumn(card, col);
        KpiGrid.Children.Add(card);
    }

    private static UIElement BuildDonutPieChart(List<ParsedDiagnosisReport.PieSlice> slices, SurfacePalette pal)
    {
        var total = Math.Max(1.0, slices.Sum(s => s.Percent));
        var grid = new Grid { ColumnSpacing = 22 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        // 原生 WinUI 3 Canvas 环形饼图
        var donutHost = new Grid { Width = 156, Height = 156, VerticalAlignment = VerticalAlignment.Center };
        var canvas = new Canvas { Width = 156, Height = 156 };
        const double cx = 78, cy = 78, radius = 62;
        double startDeg = -90;

        for (var i = 0; i < slices.Count; i++)
        {
            var sweep = 360.0 * (slices[i].Percent / total);
            var gap = slices.Count > 1 ? 2.5 : 0.0;
            var actualSweep = Math.Max(1.0, Math.Min(359.5, sweep - gap));
            var path = CreateArcPath(cx, cy, radius, startDeg, startDeg + actualSweep, SliceColors[i % SliceColors.Length], 24);
            canvas.Children.Add(path);
            startDeg += sweep;
        }
        donutHost.Children.Add(canvas);

        var centerLabel = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Spacing = 2 };
        centerLabel.Children.Add(new TextBlock { Text = "错因分布", FontSize = 11.5, Foreground = pal.TextSecondary, HorizontalAlignment = HorizontalAlignment.Center });
        centerLabel.Children.Add(new TextBlock { Text = $"{slices.Count} 类", FontSize = 19, FontWeight = Microsoft.UI.Text.FontWeights.Bold, Foreground = pal.TextPrimary, HorizontalAlignment = HorizontalAlignment.Center });
        donutHost.Children.Add(centerLabel);
        grid.Children.Add(donutHost);

        // 右侧彩色图例
        var legend = new StackPanel { Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
        for (var i = 0; i < slices.Count; i++)
        {
            var s = slices[i];
            var col = SliceColors[i % SliceColors.Length];
            var pct = (int)Math.Round((s.Percent / total) * 100);

            var item = new StackPanel { Spacing = 2 };
            var head = new Grid();
            var nameRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            nameRow.Children.Add(new Ellipse { Width = 9, Height = 9, Fill = new SolidColorBrush(col), VerticalAlignment = VerticalAlignment.Center });
            nameRow.Children.Add(new TextBlock { Text = s.Name, FontSize = 13.5, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = pal.TextPrimary });
            head.Children.Add(nameRow);
            head.Children.Add(new TextBlock { Text = $"{pct}%", FontSize = 13.5, FontWeight = Microsoft.UI.Text.FontWeights.Bold, Foreground = new SolidColorBrush(col), HorizontalAlignment = HorizontalAlignment.Right });
            item.Children.Add(head);

            if (!string.IsNullOrEmpty(s.Detail))
            {
                item.Children.Add(new TextBlock
                {
                    Text = s.Detail,
                    FontSize = 12,
                    Foreground = pal.TextSecondary,
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(17, 0, 0, 0)
                });
            }
            legend.Children.Add(item);
        }
        Grid.SetColumn(legend, 1);
        grid.Children.Add(legend);
        return grid;
    }

    private static Microsoft.UI.Xaml.Shapes.Path CreateArcPath(double cx, double cy, double r, double startDeg, double endDeg, Color color, double strokeWidth)
    {
        var startRad = startDeg * Math.PI / 180.0;
        var endRad = endDeg * Math.PI / 180.0;
        var startPt = new Point(cx + r * Math.Cos(startRad), cy + r * Math.Sin(startRad));
        var endPt = new Point(cx + r * Math.Cos(endRad), cy + r * Math.Sin(endRad));

        var fig = new PathFigure { StartPoint = startPt, IsClosed = false };
        fig.Segments.Add(new ArcSegment
        {
            Point = endPt,
            Size = new Size(r, r),
            IsLargeArc = (endDeg - startDeg) > 180.0,
            SweepDirection = SweepDirection.Clockwise
        });
        var geo = new PathGeometry();
        geo.Figures.Add(fig);

        return new Microsoft.UI.Xaml.Shapes.Path
        {
            Data = geo,
            Stroke = new SolidColorBrush(color),
            StrokeThickness = strokeWidth
        };
    }

    private static UIElement BuildStatusPlaceholder(string text, bool spinning, SurfacePalette pal)
    {
        var panel = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 10,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 36, 0, 36)
        };
        if (spinning) panel.Children.Add(new ProgressRing { Width = 18, Height = 18, IsActive = true });
        panel.Children.Add(new TextBlock { Text = text, FontSize = 13.5, Foreground = pal.TextSecondary });
        return panel;
    }

    private void GoSettingsBtn_Click(object sender, RoutedEventArgs e) => App.MainWindowInstance?.NavigateToTag("settings");

    private void RefreshBtn_Click(object sender, RoutedEventArgs e)
    {
        if (!App.Store.HasValidApiKey)
        {
            App.Store.LastAutoAiError = "请先在「设置」中填入 API Key。";
            RenderDashboard();
            return;
        }
        _ = App.Store.RunDiagnosisInBackgroundAsync(markUnread: false);
    }
}
