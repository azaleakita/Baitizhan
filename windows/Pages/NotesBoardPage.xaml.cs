using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;
using AIExamSlash.Models;
using AIExamSlash.Services;

namespace AIExamSlash.Pages;

public sealed partial class NotesBoardPage : Page
{
    private readonly HashSet<int> _editingIds = new();

    public NotesBoardPage()
    {
        this.InitializeComponent();
        Loaded += (_, _) => RenderNotes();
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
        DispatcherQueue.TryEnqueue(RenderNotes);
    }

    private void SearchBox_TextChanged(object sender, TextChangedEventArgs e) => RenderNotes();

    private void RenderNotes()
    {
        var store = App.Store;
        var pal = SurfacePalette.ForMode(store.Prefs.ThemeMode);
        PageRoot.Background = pal.Canvas;

        var kw = (SearchBox.Text ?? "").Trim().ToLowerInvariant();
        var noted = store.NotedQuestions.Where(q =>
        {
            if (string.IsNullOrEmpty(kw)) return true;
            var note = store.GetNote(q.Id);
            var hay = $"{note} {q.Stem} {q.Answer} {q.KnowledgePoint} {q.ChapterLabel}".ToLowerInvariant();
            return hay.Contains(kw);
        }).ToList();

        SubtitleText.Text = $"《{store.ActiveBank.Name}》共 {noted.Count} 条便签 · 支持跨端云盘同步";
        NotesListPanel.Children.Clear();

        if (noted.Count == 0)
        {
            var empty = new StackPanel
            {
                HorizontalAlignment = HorizontalAlignment.Center,
                Spacing = 12,
                Margin = new Thickness(0, 64, 0, 0)
            };
            empty.Children.Add(new FontIcon { Glyph = "\uE70B", FontSize = 42, Foreground = pal.NoteAccent });
            empty.Children.Add(new TextBlock
            {
                Text = string.IsNullOrEmpty(kw) ? "还没有写下题目便签" : "没有找到匹配的便签",
                FontSize = 18,
                FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                Foreground = pal.TextPrimary,
                HorizontalAlignment = HorizontalAlignment.Center
            });
            empty.Children.Add(new TextBlock
            {
                Text = "在刷题界面点击右上角笔形图标即可随时记录本题要点、口诀与易错提醒。",
                FontSize = 13.5,
                Foreground = pal.TextSecondary,
                HorizontalAlignment = HorizontalAlignment.Center
            });
            NotesListPanel.Children.Add(empty);
            return;
        }

        foreach (var q in noted)
        {
            var qid = q.Id;
            var noteText = store.GetNote(qid);
            var isEditing = _editingIds.Contains(qid);

            var cardStack = new StackPanel { Spacing = 10 };

            // 顶栏：题号 / 章节 / 知识点 + 操作按钮
            var header = new Grid();
            header.Children.Add(new TextBlock
            {
                Text = $"#{q.Id}  ·  {q.ChapterLabel}  ·  {q.Type}" + (string.IsNullOrWhiteSpace(q.KnowledgePoint) ? "" : $"  ·  {q.KnowledgePoint}"),
                FontSize = 12,
                Foreground = pal.NoteAccent,
                FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                VerticalAlignment = VerticalAlignment.Center
            });

            var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, HorizontalAlignment = HorizontalAlignment.Right };
            var editBtn = new Button
            {
                Content = isEditing ? "完成" : "编辑",
                FontSize = 12,
                Padding = new Thickness(10, 3, 10, 3),
                CornerRadius = new CornerRadius(6)
            };
            var delBtn = new Button
            {
                Content = new FontIcon { Glyph = "\uE74D", FontSize = 12 },
                Padding = new Thickness(7, 4, 7, 4),
                CornerRadius = new CornerRadius(6)
            };
            delBtn.Click += (_, _) =>
            {
                _editingIds.Remove(qid);
                store.SaveNote(qid, "");
                RenderNotes();
            };
            actions.Children.Add(editBtn);
            actions.Children.Add(delBtn);
            header.Children.Add(actions);
            cardStack.Children.Add(header);

            // 便签正文（直出展示 / 点击编辑）
            if (isEditing)
            {
                var editor = new TextBox
                {
                    Text = noteText,
                    AcceptsReturn = true,
                    TextWrapping = TextWrapping.Wrap,
                    FontSize = 15,
                    MinHeight = 76,
                    MaxHeight = 240
                };
                editBtn.Click += (_, _) =>
                {
                    store.SaveNote(qid, editor.Text ?? "");
                    _editingIds.Remove(qid);
                    RenderNotes();
                };
                cardStack.Children.Add(editor);
            }
            else
            {
                editBtn.Click += (_, _) =>
                {
                    _editingIds.Add(qid);
                    RenderNotes();
                };
                cardStack.Children.Add(new TextBlock
                {
                    Text = MathTextFormatter.Format(noteText),
                    FontSize = 16,
                    LineHeight = 25,
                    FontWeight = Microsoft.UI.Text.FontWeights.Medium,
                    Foreground = pal.TextPrimary,
                    TextWrapping = TextWrapping.Wrap,
                    IsTextSelectionEnabled = true
                });
            }

            // 原题摘要与展开解析
            var questionSummary = new StackPanel { Spacing = 6 };
            questionSummary.Children.Add(new TextBlock
            {
                Text = MathTextFormatter.Format(q.Stem),
                FontSize = 13.5,
                FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                Foreground = pal.TextPrimary,
                TextWrapping = TextWrapping.Wrap,
                IsTextSelectionEnabled = true
            });
            questionSummary.Children.Add(new TextBlock
            {
                Text = $"正确答案：{MathTextFormatter.Format(q.EffectiveAnswer(store.Prefs.AllShortAnswerMode))}",
                FontSize = 13,
                FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                Foreground = pal.Accent,
                TextWrapping = TextWrapping.Wrap
            });
            if (!string.IsNullOrWhiteSpace(q.Explanation))
            {
                questionSummary.Children.Add(new TextBlock
                {
                    Text = MathTextFormatter.Format(q.Explanation),
                    FontSize = 12.5,
                    Foreground = pal.TextSecondary,
                    TextWrapping = TextWrapping.Wrap,
                    IsTextSelectionEnabled = true
                });
            }

            var shortStem = q.Stem.Length > 44 ? q.Stem[..44] + "…" : q.Stem;
            cardStack.Children.Add(new Expander
            {
                Header = $"关联原题：{MathTextFormatter.Format(shortStem)}",
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Content = questionSummary
            });

            NotesListPanel.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(14),
                Padding = new Thickness(18, 14, 18, 14),
                Background = pal.NoteFill,
                BorderBrush = pal.NoteBorder,
                BorderThickness = new Thickness(1),
                Child = cardStack
            });
        }
    }
}
