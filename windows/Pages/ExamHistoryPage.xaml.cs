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

public sealed partial class ExamHistoryPage : Page
{
    private ExamSessionRecord? _selectedChartRecord;

    public ExamHistoryPage()
    {
        this.InitializeComponent();
        Loaded += (_, _) => RenderAll();
    }

    protected override void OnNavigatedTo(NavigationEventArgs e)
    {
        base.OnNavigatedTo(e);
        App.Store.CloudSyncApplied += OnCloudSyncApplied;
    }

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        base.OnNavigatedFrom(e);
        App.Store.CloudSyncApplied -= OnCloudSyncApplied;
    }

    private void OnCloudSyncApplied()
    {
        DispatcherQueue.TryEnqueue(RenderAll);
    }

    private void ScoreLineChartCanvas_SizeChanged(object sender, SizeChangedEventArgs e) => DrawScoreLineChart();
    private void GoExamBtn_Click(object sender, RoutedEventArgs e) => App.MainWindowInstance?.NavigateToTag("exam_mode");

    private void OpenSelectedReviewBtn_Click(object sender, RoutedEventArgs e)
    {
        if (_selectedChartRecord is not null)
            Frame.Navigate(typeof(ExamModePage), _selectedChartRecord);
    }

    private void RenderAll()
    {
        var store = App.Store;
        var pal = SurfacePalette.ForMode(store.Prefs.ThemeMode);
        PageRoot.Background = pal.Canvas;
        SubtitleText.Text = $"当前科目：《{store.ActiveBank.Name}》 · 历次模拟考分数折线图与薄弱点复盘";

        foreach (var card in new[] { KpiCard1, KpiCard2, KpiCard3, KpiCard4, ChartCard, CumulativeWeakCard, RecordsListCard })
        {
            card.Background = pal.CardFill;
            card.BorderBrush = pal.CardBorder;
        }

        var records = store.ExamRecords.OrderBy(r => r.FinishedAt).ToList();
        if (records.Count == 0)
        {
            EmptyPanel.Visibility = Visibility.Visible;
            ContentPanel.Visibility = Visibility.Collapsed;
            return;
        }

        EmptyPanel.Visibility = Visibility.Collapsed;
        ContentPanel.Visibility = Visibility.Visible;

        var avg = records.Average(r => r.Percentage);
        var best = records.Max(r => r.Percentage);
        KpiCountText.Text = $"{records.Count} 次";
        KpiCountText.Foreground = pal.Accent;
        KpiAvgText.Text = $"{avg:0.0}%";
        KpiAvgText.Foreground = avg >= 75 ? pal.GreenText : (avg >= 60 ? pal.OrangeText : pal.RedText);
        KpiBestText.Text = $"{best:0.0}%";
        KpiBestText.Foreground = pal.GreenText;

        if (records.Count >= 2)
        {
            var delta = records[^1].Percentage - records[^2].Percentage;
            KpiDeltaLabel.Text = "最近较上次";
            KpiDeltaText.Text = $"{(delta >= 0 ? "+" : "")}{delta:0.0}%";
            KpiDeltaText.Foreground = delta >= 0 ? pal.GreenText : pal.RedText;
        }
        else
        {
            KpiDeltaLabel.Text = "最近得分率";
            KpiDeltaText.Text = $"{records[^1].Percentage:0.0}%";
            KpiDeltaText.Foreground = pal.Accent;
        }

        DrawScoreLineChart();

        // 累计薄弱章节
        CumulativeWeakPanel.Children.Clear();
        var weakChapters = records.SelectMany(r => r.Answers)
            .GroupBy(a => string.IsNullOrWhiteSpace(a.ChapterLabel) ? "综合章节" : a.ChapterLabel)
            .Select(g => new
            {
                Chapter = g.Key,
                Right = g.Count(x => x.IsCorrect),
                Total = g.Count(),
                Wrong = g.Count(x => !x.IsCorrect),
                Acc = g.Count() > 0 ? g.Count(x => x.IsCorrect) * 100.0 / g.Count() : 0
            })
            .OrderBy(x => x.Acc)
            .Take(5)
            .ToList();

        foreach (var ch in weakChapters)
        {
            var brush = ch.Acc < 60 ? pal.RedText : (ch.Acc < 80 ? pal.OrangeText : pal.GreenText);
            var item = new StackPanel { Spacing = 4 };
            var hdr = new Grid();
            hdr.Children.Add(new TextBlock { Text = ch.Chapter, FontSize = 13.5, Foreground = pal.TextPrimary });
            hdr.Children.Add(new TextBlock { Text = $"正确率 {(int)Math.Round(ch.Acc)}% · 累计错 {ch.Wrong}/{ch.Total} 题", FontSize = 12, Foreground = brush, HorizontalAlignment = HorizontalAlignment.Right });
            item.Children.Add(hdr);
            item.Children.Add(new ProgressBar { Minimum = 0, Maximum = 100, Value = ch.Acc, Foreground = brush });
            CumulativeWeakPanel.Children.Add(item);
        }

        // 历次记录列表（最新在前）
        RecordsListPanel.Children.Clear();
        var newest = records.AsEnumerable().Reverse().ToList();
        for (var i = 0; i < newest.Count; i++)
        {
            var rec = newest[i];
            var examNo = newest.Count - i;
            var scoreBrush = rec.Percentage >= 85 ? pal.GreenText : (rec.Percentage >= 60 ? pal.Accent : pal.RedText);
            var types = string.Join(" · ", rec.TypeConfig.OrderBy(kv => kv.Key).Select(kv => $"{kv.Key}{kv.Value}"));

            var row = new Grid { ColumnSpacing = 14, Padding = new Thickness(12, 10, 12, 10) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(74) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var scoreCol = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            scoreCol.Children.Add(new TextBlock { Text = $"{rec.Percentage:0}%", FontSize = 20, FontWeight = Microsoft.UI.Text.FontWeights.Bold, Foreground = scoreBrush, HorizontalAlignment = HorizontalAlignment.Center });
            scoreCol.Children.Add(new TextBlock { Text = $"{FormatScore(rec.EarnedScore)}/{FormatScore(rec.TotalScore)}", FontSize = 11, Foreground = pal.TextSecondary, HorizontalAlignment = HorizontalAlignment.Center });
            row.Children.Add(scoreCol);

            var info = new StackPanel { Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
            info.Children.Add(new TextBlock
            {
                Text = $"第 {examNo} 次模拟考  ·  {FormatDate(rec.FinishedAt)}",
                FontSize = 14,
                FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                Foreground = pal.TextPrimary
            });
            info.Children.Add(new TextBlock
            {
                Text = $"共 {rec.TotalCount} 题 · 对 {rec.CorrectCount} 错 {rec.WrongCount} · 用时 {FormatDuration(rec.DurationSeconds)}" + (string.IsNullOrEmpty(types) ? "" : $" · {types}"),
                FontSize = 12,
                Foreground = pal.TextSecondary,
                TextTrimming = TextTrimming.CharacterEllipsis
            });
            Grid.SetColumn(info, 1);
            row.Children.Add(info);

            var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            var reviewBtn = new Button { Content = "复盘解析", CornerRadius = new CornerRadius(7) };
            reviewBtn.Click += (_, _) => Frame.Navigate(typeof(ExamModePage), rec);
            var delBtn = new Button { Content = new FontIcon { Glyph = "\uE74D", FontSize = 13 }, Padding = new Thickness(8, 5, 8, 5), CornerRadius = new CornerRadius(7) };
            delBtn.Click += async (_, _) =>
            {
                var dlg = new ContentDialog
                {
                    XamlRoot = this.XamlRoot,
                    Title = "删除这条考试记录？",
                    Content = "删除后该次成绩与试卷复盘记录将移除，不会影响题库本身。",
                    PrimaryButtonText = "删除",
                    CloseButtonText = "取消"
                };
                if (await dlg.ShowAsync() == ContentDialogResult.Primary)
                {
                    App.Store.DeleteExamRecord(rec.Id);
                    if (_selectedChartRecord?.Id == rec.Id) _selectedChartRecord = null;
                    RenderAll();
                }
            };
            actions.Children.Add(reviewBtn);
            actions.Children.Add(delBtn);
            Grid.SetColumn(actions, 2);
            row.Children.Add(actions);

            RecordsListPanel.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(11),
                Background = pal.Canvas,
                Child = row
            });
        }
    }

    private void DrawScoreLineChart()
    {
        ScoreLineChartCanvas.Children.Clear();
        var records = App.Store.ExamRecords.OrderBy(r => r.FinishedAt).ToList();
        if (records.Count == 0) return;

        var width = ScoreLineChartCanvas.ActualWidth;
        var height = ScoreLineChartCanvas.ActualHeight;
        if (width < 80 || height < 80) return;

        var pal = SurfacePalette.ForMode(App.Store.Prefs.ThemeMode);
        const double leftPad = 42;
        const double rightPad = 24;
        const double topPad = 24;
        const double bottomPad = 28;
        var plotW = Math.Max(10, width - leftPad - rightPad);
        var plotH = Math.Max(10, height - topPad - bottomPad);

        // 1. 水平参考网格线（0 / 25 / 50 / 75 / 100）
        double[] ticks = { 0, 25, 50, 75, 100 };
        foreach (var t in ticks)
        {
            var y = topPad + (1.0 - t / 100.0) * plotH;
            var gridLine = new Line
            {
                X1 = leftPad, X2 = leftPad + plotW, Y1 = y, Y2 = y,
                Stroke = pal.CardBorder,
                StrokeThickness = 1,
                StrokeDashArray = new DoubleCollection { 4, 4 }
            };
            ScoreLineChartCanvas.Children.Add(gridLine);

            var lbl = new TextBlock { Text = $"{(int)t}%", FontSize = 10.5, Foreground = pal.TextSecondary };
            Canvas.SetLeft(lbl, 4);
            Canvas.SetTop(lbl, y - 7);
            ScoreLineChartCanvas.Children.Add(lbl);
        }

        // 2. 60% 及格参考线
        var passY = topPad + (1.0 - 0.60) * plotH;
        ScoreLineChartCanvas.Children.Add(new Line
        {
            X1 = leftPad, X2 = leftPad + plotW, Y1 = passY, Y2 = passY,
            Stroke = pal.OrangeText,
            StrokeThickness = 1.2,
            Opacity = 0.65,
            StrokeDashArray = new DoubleCollection { 5, 4 }
        });
        var passLbl = new TextBlock { Text = "及格线", FontSize = 10, Foreground = pal.OrangeText };
        Canvas.SetLeft(passLbl, leftPad + plotW - 36);
        Canvas.SetTop(passLbl, passY - 15);
        ScoreLineChartCanvas.Children.Add(passLbl);

        // 3. 计算数据点坐标
        var pts = new List<(ExamSessionRecord Rec, Point Pt)>();
        for (var i = 0; i < records.Count; i++)
        {
            var xRatio = records.Count == 1 ? 0.5 : (double)i / (records.Count - 1);
            var yRatio = Math.Clamp(records[i].Percentage, 0, 100) / 100.0;
            pts.Add((records[i], new Point(leftPad + xRatio * plotW, topPad + (1.0 - yRatio) * plotH)));
        }

        // 4. 折线下方柔和渐变填充 + 折线本体
        if (pts.Count >= 2)
        {
            var poly = new Polygon
            {
                Fill = new LinearGradientBrush
                {
                    StartPoint = new Point(0, 0),
                    EndPoint = new Point(0, 1),
                    GradientStops =
                    {
                        new GradientStop { Color = Color.FromArgb(64, pal.Accent.Color.R, pal.Accent.Color.G, pal.Accent.Color.B), Offset = 0 },
                        new GradientStop { Color = Color.FromArgb(4, pal.Accent.Color.R, pal.Accent.Color.G, pal.Accent.Color.B), Offset = 1 }
                    }
                }
            };
            poly.Points.Add(new Point(pts[0].Pt.X, topPad + plotH));
            foreach (var p in pts) poly.Points.Add(p.Pt);
            poly.Points.Add(new Point(pts[^1].Pt.X, topPad + plotH));
            ScoreLineChartCanvas.Children.Add(poly);

            var line = new Polyline
            {
                Stroke = pal.Accent,
                StrokeThickness = 2.6,
                StrokeLineJoin = PenLineJoin.Round
            };
            foreach (var p in pts) line.Points.Add(p.Pt);
            ScoreLineChartCanvas.Children.Add(line);
        }

        // 5. 数据节点 + 分数标签 + X 轴日期
        for (var i = 0; i < pts.Count; i++)
        {
            var (rec, pt) = pts[i];
            var isSel = _selectedChartRecord?.Id == rec.Id;
            var dotBrush = rec.Percentage >= 60 ? pal.Accent : pal.RedText;
            var size = isSel ? 13.0 : 10.0;

            var dot = new Ellipse
            {
                Width = size,
                Height = size,
                Fill = isSel ? dotBrush : pal.CardFill,
                Stroke = dotBrush,
                StrokeThickness = 2.5
            };
            ToolTipService.SetToolTip(dot, $"{FormatDate(rec.FinishedAt)} · {FormatScore(rec.EarnedScore)}/{FormatScore(rec.TotalScore)} 分（{rec.Percentage:0.0}%）");
            dot.PointerPressed += (_, _) =>
            {
                _selectedChartRecord = rec;
                ChartSelectionText.Text = $"选中场次：{FormatDate(rec.FinishedAt)} · {FormatScore(rec.EarnedScore)}/{FormatScore(rec.TotalScore)} 分（{rec.Percentage:0.0}%）· 对 {rec.CorrectCount} / 错 {rec.WrongCount}";
                OpenSelectedReviewBtn.Visibility = Visibility.Visible;
                DrawScoreLineChart();
            };
            Canvas.SetLeft(dot, pt.X - size / 2);
            Canvas.SetTop(dot, pt.Y - size / 2);
            ScoreLineChartCanvas.Children.Add(dot);

            if (pts.Count <= 12 || isSel || i == 0 || i == pts.Count - 1)
            {
                var scoreLbl = new TextBlock
                {
                    Text = $"{(int)Math.Round(rec.Percentage)}",
                    FontSize = 10.5,
                    FontWeight = isSel ? Microsoft.UI.Text.FontWeights.Bold : Microsoft.UI.Text.FontWeights.SemiBold,
                    Foreground = isSel ? dotBrush : pal.TextPrimary
                };
                Canvas.SetLeft(scoreLbl, pt.X - 10);
                Canvas.SetTop(scoreLbl, Math.Max(4, pt.Y - 22));
                ScoreLineChartCanvas.Children.Add(scoreLbl);
            }

            if (pts.Count <= 8 || i == 0 || i == pts.Count - 1 || i % Math.Max(1, pts.Count / 6) == 0)
            {
                var dateLbl = new TextBlock
                {
                    Text = DateTimeOffset.FromUnixTimeSeconds((long)rec.FinishedAt).ToLocalTime().ToString("MM/dd"),
                    FontSize = 10,
                    Foreground = pal.TextSecondary
                };
                Canvas.SetLeft(dateLbl, pt.X - 16);
                Canvas.SetTop(dateLbl, topPad + plotH + 8);
                ScoreLineChartCanvas.Children.Add(dateLbl);
            }
        }
    }

    private static string FormatScore(double v) => Math.Abs(v - Math.Round(v)) < 0.001 ? ((int)Math.Round(v)).ToString() : v.ToString("0.0");
    private static string FormatDuration(int secs) => secs >= 60 ? $"{secs / 60}分{secs % 60}秒" : $"{secs}秒";
    private static string FormatDate(double ts) => DateTimeOffset.FromUnixTimeSeconds((long)ts).ToLocalTime().ToString("MM-dd HH:mm");
}
