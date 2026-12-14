using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using AIExamSlash.Models;

namespace AIExamSlash.Pages;

public sealed partial class StatsPage : Page
{
    public StatsPage()
    {
        this.InitializeComponent();
        Loaded += (_, _) => RenderStats();
    }

    private void RenderStats()
    {
        var store = App.Store;
        var pal = SurfacePalette.ForMode(store.Prefs.ThemeMode);
        PageRoot.Background = pal.Canvas;
        ChapterCard.Background = pal.CardFill;
        ChapterCard.BorderBrush = pal.CardBorder;
        ChapterTitleText.Text = $"{store.ActiveBank.Name} · 章节薄弱度分布";

        TopMetricsGrid.Children.Clear();
        AddCard(0, "全册总题量", store.AllQuestions.Count.ToString(), pal);
        AddCard(1, "已掌握（斩杀）", store.MasteredQuestions.Count.ToString(), pal);
        AddCard(2, "错题 / 重点", store.WrongQuestions.Count.ToString(), pal);
        AddCard(3, "本机刷题次数", store.TotalAttempts.ToString(), pal);

        ChapterBarsPanel.Children.Clear();
        foreach (var ch in store.ActiveChapters)
        {
            var qs = store.AllQuestions.Where(q => q.ChapterId == ch.Id).ToList();
            var wr = qs.Count(store.IsWrongOrKey);
            var pct = qs.Count == 0 ? 0.0 : wr * 100.0 / qs.Count;

            var item = new StackPanel { Spacing = 6 };
            var head = new Grid();
            head.Children.Add(new TextBlock { Text = ch.Label, FontSize = 14, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = pal.TextPrimary });
            head.Children.Add(new TextBlock
            {
                Text = $"错题/重点 {wr} / {qs.Count} 题（{Math.Round(pct)}%）",
                FontSize = 13,
                Foreground = pal.TextSecondary,
                HorizontalAlignment = HorizontalAlignment.Right
            });
            item.Children.Add(head);
            item.Children.Add(new ProgressBar { Minimum = 0, Maximum = 100, Value = pct, Foreground = pal.OrangeText, Height = 6 });
            ChapterBarsPanel.Children.Add(item);
        }
    }

    private void AddCard(int col, string title, string value, SurfacePalette pal)
    {
        var card = new Border
        {
            CornerRadius = new CornerRadius(12),
            Padding = new Thickness(16),
            Background = pal.CardFill,
            BorderBrush = pal.CardBorder,
            BorderThickness = new Thickness(1),
            Child = new StackPanel
            {
                Spacing = 6,
                Children =
                {
                    new TextBlock { Text = title, FontSize = 12, Foreground = pal.TextSecondary },
                    new TextBlock { Text = value, FontSize = 26, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = pal.TextPrimary }
                }
            }
        };
        Grid.SetColumn(card, col);
        TopMetricsGrid.Children.Add(card);
    }

    private void GoAiBtn_Click(object sender, RoutedEventArgs e) => App.MainWindowInstance?.NavigateToTag("ai_diag");
}
