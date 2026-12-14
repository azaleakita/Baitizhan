using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Storage.Pickers;
using Windows.UI;
using WinRT.Interop;
using AIExamSlash.Models;
using AIExamSlash.Services;

namespace AIExamSlash.Pages;

public sealed partial class ImportBankPage : Page
{
    private string _selectedFileName = "";
    private List<Question>? _prebuiltJsonQuestions;
    private CourseBank? _draftBank;
    private List<Question> _draftQuestions = new();

    public ImportBankPage()
    {
        this.InitializeComponent();
        Loaded += (_, _) => ApplySurface();
    }

    private void ApplySurface()
    {
        var store = App.Store;
        var pal = SurfacePalette.ForMode(store.Prefs.ThemeMode);
        PageRoot.Background = pal.Canvas;
        InputCard.Background = pal.CardFill;
        InputCard.BorderBrush = pal.CardBorder;
        PreviewCard.Background = pal.CardFill;
        PreviewCard.BorderBrush = pal.CardBorder;
        ProfilePanel.Background = new SolidColorBrush(Color.FromArgb(20, 96, 165, 250));
        GoApiBtn.Visibility = store.HasValidApiKey ? Visibility.Collapsed : Visibility.Visible;

        ExistingBankCombo.Items.Clear();
        foreach (var b in store.Banks)
            ExistingBankCombo.Items.Add(new ComboBoxItem { Content = $"{b.Name}（{b.QuestionCount} 题）", Tag = b.Id });
        if (ExistingBankCombo.Items.Count > 0) ExistingBankCombo.SelectedIndex = 0;

        TargetModeCombo.Visibility = store.Banks.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void GoApiBtn_Click(object sender, RoutedEventArgs e) => App.MainWindowInstance?.NavigateToTag("settings");

    private void TargetModeCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (HintNameBox is null || ExistingBankCombo is null) return;
        var createNew = TargetModeCombo.SelectedIndex == 0;
        HintNameBox.Visibility = createNew ? Visibility.Visible : Visibility.Collapsed;
        ExistingBankCombo.Visibility = createNew ? Visibility.Collapsed : Visibility.Visible;
    }

    private async void PickFileBtn_Click(object sender, RoutedEventArgs e)
    {
        var picker = new FileOpenPicker();
        foreach (var ext in new[] { ".docx", ".txt", ".md", ".json", ".csv", ".html", ".htm", ".mhtml", ".rtf" })
            picker.FileTypeFilter.Add(ext);

        if (App.MainWindowInstance is not null)
        {
            var hwnd = WindowNative.GetWindowHandle(App.MainWindowInstance);
            InitializeWithWindow.Initialize(picker, hwnd);
        }

        var file = await picker.PickSingleFileAsync();
        if (file is null) return;

        ErrorBanner.Visibility = Visibility.Collapsed;
        try
        {
            var (text, prebuilt) = BankRecognitionEngine.ExtractText(file.Path);
            _selectedFileName = file.Name;
            _prebuiltJsonQuestions = prebuilt;
            RawTextBox.Text = text;
            SelectedFileText.Text = prebuilt is { Count: > 0 }
                ? $"{file.Name}（标准 JSON · {prebuilt.Count} 题）"
                : $"{file.Name}（约 {text.Length} 字）";
            if (string.IsNullOrWhiteSpace(HintNameBox.Text))
                HintNameBox.Text = Path.GetFileNameWithoutExtension(file.Name);
        }
        catch (Exception ex)
        {
            ShowError($"读取文件失败：{ex.Message}");
        }
    }

    private async void StartRecognizeBtn_Click(object sender, RoutedEventArgs e)
    {
        ErrorBanner.Visibility = Visibility.Collapsed;
        PreviewCard.Visibility = Visibility.Collapsed;
        _draftBank = null;
        _draftQuestions.Clear();

        var rawText = RawTextBox.Text ?? "";
        if (string.IsNullOrWhiteSpace(rawText) && _prebuiltJsonQuestions is null)
        {
            ShowError("请先选择文档或粘贴题目/笔记文本。");
            return;
        }

        var store = App.Store;
        var createNew = store.Banks.Count == 0 || TargetModeCombo.SelectedIndex == 0;

        // 标准 JSON 且未填 API Key 时支持直接本地导入
        if (_prebuiltJsonQuestions is { Count: > 0 } && !store.HasValidApiKey)
        {
            var name = string.IsNullOrWhiteSpace(HintNameBox.Text) ? "导入题库" : HintNameBox.Text.Trim();
            _draftBank = new CourseBank
            {
                Id = "custom_" + Guid.NewGuid().ToString("N")[..8],
                Name = name,
                Glyph = "\uE82D",
                DomainDescription = $"本地导入 JSON 题库（{_prebuiltJsonQuestions.Count} 题）",
                ErrorTaxonomy = new() { "概念混淆", "细节失误", "方法错误", "审题遗漏" },
                FocusDimensions = "针对性复习高频错题与核心考点",
                IsBuiltIn = false,
                QuestionCount = _prebuiltJsonQuestions.Count
            };
            _draftQuestions = _prebuiltJsonQuestions;
            ShowPreview(createNew);
            return;
        }

        if (!store.HasValidApiKey)
        {
            ShowError("请先在「设置」中填入 API Key，再使用 AI 智能识别功能。");
            return;
        }

        StartRecognizeBtn.IsEnabled = false;
        StartBtnLabel.Text = "AI 识别中...";
        ProgressPanel.Visibility = Visibility.Visible;
        RecognizeProgressBar.Value = 10;
        ProgressStatusText.Text = "步骤 1/2：AI 正在分析学科特征并生成结构化提示词变量...";

        try
        {
            var subjName = store.ActiveBank.Name;
            if (createNew)
            {
                _draftBank = await BankRecognitionEngine.RecognizeProfileAsync(
                    rawText, HintNameBox.Text ?? "", store.Prefs.ApiUrl, store.Prefs.ApiKey, store.Prefs.ApiModel);
                subjName = _draftBank.Name;
            }
            else if (ExistingBankCombo.SelectedItem is ComboBoxItem ci && ci.Tag is string tid)
            {
                subjName = store.Banks.FirstOrDefault(b => b.Id == tid)?.Name ?? subjName;
            }

            if (_prebuiltJsonQuestions is { Count: > 0 })
            {
                RecognizeProgressBar.Value = 95;
                ProgressStatusText.Text = $"已加载标准 JSON 题库（{_prebuiltJsonQuestions.Count} 题）";
                _draftQuestions = _prebuiltJsonQuestions;
            }
            else
            {
                var chunks = BankRecognitionEngine.SplitIntoChunks(rawText);
                var allDtos = new List<BankRecognitionEngine.AiQuestionDto>();
                for (var i = 0; i < chunks.Count; i++)
                {
                    RecognizeProgressBar.Value = 15 + 80.0 * i / Math.Max(1, chunks.Count);
                    ProgressStatusText.Text = $"步骤 2/2：AI 正在识别第 {i + 1} / {chunks.Count} 段（已提取 {allDtos.Count} 题）...";
                    var part = await BankRecognitionEngine.ExtractQuestionsFromChunkAsync(
                        chunks[i], subjName, store.Prefs.ApiUrl, store.Prefs.ApiKey, store.Prefs.ApiModel);
                    allDtos.AddRange(part);
                }
                var label = string.IsNullOrEmpty(_selectedFileName) ? "粘贴导入" : _selectedFileName;
                _draftQuestions = BankRecognitionEngine.ConvertToQuestions(allDtos, label);
            }

            RecognizeProgressBar.Value = 100;
            if (_draftQuestions.Count == 0)
                ShowError("未能识别出有效题目，请检查文本内容是否完整或更换能力更强的模型。");
            else
                ShowPreview(createNew);
        }
        catch (Exception ex)
        {
            ShowError($"AI 识别失败：{ex.Message}");
        }
        finally
        {
            StartRecognizeBtn.IsEnabled = true;
            StartBtnLabel.Text = "开始 AI 识别并生成学科模板";
            ProgressPanel.Visibility = Visibility.Collapsed;
        }
    }

    private void ShowPreview(bool createNew)
    {
        var pal = SurfacePalette.ForMode(App.Store.Prefs.ThemeMode);
        PreviewCard.Visibility = Visibility.Visible;
        PreviewTitleText.Text = $"识别完成：共 {_draftQuestions.Count} 道结构化题目";
        PreviewTitleText.Foreground = pal.GreenText;

        ProfilePanel.Visibility = (createNew && _draftBank is not null) ? Visibility.Visible : Visibility.Collapsed;
        if (createNew && _draftBank is not null)
        {
            DraftNameBox.Text = _draftBank.Name;
            DraftTaxonomyBox.Text = string.Join(" / ", _draftBank.ErrorTaxonomy);
            DraftScopeBox.Text = _draftBank.DomainDescription;
            DraftFocusBox.Text = _draftBank.FocusDimensions;

            var previewChapters = _draftQuestions
                .Select(q => q.ChapterLabel)
                .Distinct()
                .Select((lbl, idx) => new ChapterMeta { Id = $"p_{idx}", Label = lbl, Count = 0 })
                .ToList();
            RenderedPromptPreview.Text = PromptTemplateEngine.Render(App.Store.Prefs.SystemPrompt, _draftBank, previewChapters);
        }

        SampleListHeader.Text = $"题目抽样预览（前 {Math.Min(10, _draftQuestions.Count)} 题）";
        SampleQuestionsPanel.Children.Clear();
        foreach (var q in _draftQuestions.Take(10))
        {
            var item = new StackPanel { Spacing = 4 };
            var head = new Grid();
            head.Children.Add(new TextBlock { Text = $"{q.ChapterLabel} · {q.Type}", FontSize = 12, Foreground = pal.Accent });
            head.Children.Add(new TextBlock { Text = $"答案：{q.Answer}", FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Foreground = pal.GreenText, HorizontalAlignment = HorizontalAlignment.Right });
            item.Children.Add(head);
            item.Children.Add(new TextBlock { Text = q.Stem, FontSize = 13.5, Foreground = pal.TextPrimary, TextWrapping = TextWrapping.Wrap, MaxLines = 2 });

            SampleQuestionsPanel.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(9),
                Padding = new Thickness(12, 9, 12, 9),
                Background = pal.Canvas,
                Child = item
            });
        }
    }

    private void SaveBankBtn_Click(object sender, RoutedEventArgs e)
    {
        if (_draftQuestions.Count == 0) return;
        var store = App.Store;
        var createNew = store.Banks.Count == 0 || TargetModeCombo.SelectedIndex == 0;

        if (createNew && _draftBank is not null)
        {
            _draftBank.Name = string.IsNullOrWhiteSpace(DraftNameBox.Text) ? _draftBank.Name : DraftNameBox.Text.Trim();
            _draftBank.DomainDescription = DraftScopeBox.Text?.Trim() ?? _draftBank.DomainDescription;
            _draftBank.FocusDimensions = DraftFocusBox.Text?.Trim() ?? _draftBank.FocusDimensions;
            var tax = (DraftTaxonomyBox.Text ?? "").Split('/').Select(s => s.Trim()).Where(s => s.Length > 0).ToList();
            if (tax.Count >= 2) _draftBank.ErrorTaxonomy = tax;
            store.AddImportedBank(_draftBank, _draftQuestions, switchToIt: true);
        }
        else if (ExistingBankCombo.SelectedItem is ComboBoxItem ci && ci.Tag is string tid)
        {
            store.AppendQuestions(tid, _draftQuestions);
            store.SelectBank(tid);
        }

        App.MainWindowInstance?.NavigateToTag("slash_all");
    }

    private void ShowError(string msg)
    {
        var pal = SurfacePalette.ForMode(App.Store.Prefs.ThemeMode);
        ErrorBanner.Visibility = Visibility.Visible;
        ErrorBanner.Background = pal.WrongFill;
        ErrorText.Text = msg;
        ErrorText.Foreground = pal.RedText;
    }
}
