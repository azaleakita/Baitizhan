using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using AIExamSlash.Models;
using AIExamSlash.Services;

namespace AIExamSlash.Pages;

public sealed partial class BankSearchPage : Page
{
    private string _selectedChapterId = "all";

    public BankSearchPage()
    {
        this.InitializeComponent();
        Loaded += (_, _) =>
        {
            PopulateChapters();
            RenderResults();
        };
    }

    private void PopulateChapters()
    {
        ChapterCombo.Items.Clear();
        ChapterCombo.Items.Add(new ComboBoxItem { Content = "全部章节", Tag = "all" });
        foreach (var ch in App.Store.ActiveChapters)
            ChapterCombo.Items.Add(new ComboBoxItem { Content = $"{ch.Label}（{ch.Count}）", Tag = ch.Id });
        ChapterCombo.SelectedIndex = 0;
    }

    private void FilterChanged(object sender, TextChangedEventArgs e) => RenderResults();
    private void CheckChanged(object sender, RoutedEventArgs e) => RenderResults();
    private void ChapterCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (ChapterCombo.SelectedItem is ComboBoxItem ci && ci.Tag is string id)
        {
            _selectedChapterId = id;
            RenderResults();
        }
    }

    private void RenderResults()
    {
        var store = App.Store;
        var pal = SurfacePalette.ForMode(store.Prefs.ThemeMode);
        PageRoot.Background = pal.Canvas;

        var kw = (SearchBox.Text ?? "").Trim().ToLowerInvariant();
        var onlyWrong = OnlyWrongCheck.IsChecked == true;

        var filtered = store.AllQuestions.Where(q =>
        {
            if (_selectedChapterId != "all" && q.ChapterId != _selectedChapterId) return false;
            if (onlyWrong && !store.IsWrongOrKey(q)) return false;
            if (!string.IsNullOrEmpty(kw))
            {
                var note = store.GetNote(q.Id);
                var hay = $"{q.Stem} {q.Answer} {q.Explanation} {q.KnowledgePoint} {q.Source} {q.ChapterLabel} {note}".ToLowerInvariant();
                if (!hay.Contains(kw)) return false;
            }
            return true;
        }).ToList();

        CountText.Text = $"共 {filtered.Count} / {store.AllQuestions.Count} 题";
        ResultsPanel.Children.Clear();

        if (filtered.Count == 0)
        {
            ResultsPanel.Children.Add(new TextBlock
            {
                Text = store.AllQuestions.Count == 0 ? "当前尚未导入题库，请前往左侧「导入题库」。" : "未找到匹配的题目。",
                FontSize = 14,
                Foreground = pal.TextSecondary,
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 48, 0, 0)
            });
            return;
        }

        // 限制首屏渲染 120 条以保持极速滚动流畅
        foreach (var q in filtered.Take(120))
        {
            var stack = new StackPanel { Spacing = 8 };

            var header = new Grid();
            header.Children.Add(new TextBlock
            {
                Text = $"{q.ChapterLabel} · {q.Source} · {q.Type} · #{q.Id}",
                FontSize = 12,
                Foreground = pal.TextSecondary
            });

            var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, HorizontalAlignment = HorizontalAlignment.Right };
            if (store.BankState.Mastered.Contains(q.Id))
                right.Children.Add(new TextBlock { Text = "已掌握", FontSize = 11.5, Foreground = pal.GreenText, VerticalAlignment = VerticalAlignment.Center });
            else if (store.IsWrongOrKey(q))
            {
                right.Children.Add(new TextBlock { Text = "错题/重点", FontSize = 11.5, Foreground = pal.OrangeText, VerticalAlignment = VerticalAlignment.Center });
                var removeWrongBtn = new Button
                {
                    Content = "移出错题",
                    FontSize = 11,
                    Padding = new Thickness(7, 2, 7, 2)
                };
                var rqId = q.Id;
                removeWrongBtn.Click += (_, _) => { store.RemoveFromWrong(rqId); RenderResults(); };
                right.Children.Add(removeWrongBtn);
            }

            var isFav = store.BankState.Favorites.Contains(q.Id);
            var favBtn = new Button
            {
                Padding = new Thickness(6, 3, 6, 3),
                Content = new FontIcon { Glyph = isFav ? "\uE735" : "\uE734", FontSize = 13, Foreground = isFav ? pal.OrangeText : pal.TextSecondary }
            };
            var qid = q.Id;
            favBtn.Click += (_, _) => { store.ToggleFavorite(qid); RenderResults(); };
            right.Children.Add(favBtn);
            header.Children.Add(right);
            stack.Children.Add(header);

            stack.Children.Add(new TextBlock
            {
                Text = MathTextFormatter.Format(q.Stem),
                FontSize = 15.5,
                FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                Foreground = pal.TextPrimary,
                TextWrapping = TextWrapping.Wrap,
                IsTextSelectionEnabled = true
            });

            if (q.Options.Count > 0)
            {
                var optStack = new StackPanel { Spacing = 3 };
                foreach (var opt in q.Options)
                {
                    var isRight = q.Type == "多选题" ? q.Answer.Contains(opt.Key) : opt.Key == q.Answer;
                    optStack.Children.Add(new TextBlock
                    {
                        Text = q.Type == "判断题" ? opt.Text : $"{opt.Key}. {MathTextFormatter.Format(opt.Text)}",
                        FontSize = 13.5,
                        Foreground = isRight ? pal.GreenText : pal.TextSecondary,
                        TextWrapping = TextWrapping.Wrap
                    });
                }
                stack.Children.Add(optStack);
            }

            stack.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(9),
                Padding = new Thickness(12, 9, 12, 9),
                Background = pal.CardHover,
                Child = new StackPanel
                {
                    Spacing = 4,
                    Children =
                    {
                        new TextBlock { Text = $"正确答案：{MathTextFormatter.Format(q.Answer)}", FontSize = 13.5, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = pal.Accent },
                        new TextBlock { Text = MathTextFormatter.Format(q.Explanation), FontSize = 13, Foreground = pal.TextSecondary, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true }
                    }
                }
            });

            var qNote = store.GetNote(q.Id);
            if (!string.IsNullOrWhiteSpace(qNote))
            {
                stack.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(9),
                    Padding = new Thickness(12, 8, 12, 8),
                    Background = pal.NoteFill,
                    BorderBrush = pal.NoteBorder,
                    BorderThickness = new Thickness(1),
                    Child = new TextBlock
                    {
                        Text = $"📝 笔记：{MathTextFormatter.Format(qNote)}",
                        FontSize = 13,
                        Foreground = pal.TextPrimary,
                        TextWrapping = TextWrapping.Wrap,
                        IsTextSelectionEnabled = true
                    }
                });
            }

            ResultsPanel.Children.Add(new Border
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
}
