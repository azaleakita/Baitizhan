using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Storage.Pickers;
using WinRT.Interop;
using AIExamSlash.Models;
using AIExamSlash.Services;

namespace AIExamSlash.Pages;

public sealed partial class SettingsPage : Page
{
    private bool _loading = true;

    public SettingsPage()
    {
        this.InitializeComponent();
        Loaded += (_, _) =>
        {
            App.Store.StateChanged += OnStoreChanged;
            LoadFromStore();
        };
        Unloaded += (_, _) =>
        {
            App.Store.StateChanged -= OnStoreChanged;
        };
    }

    private void OnStoreChanged()
    {
        DispatcherQueue.TryEnqueue(RefreshCloudSyncSection);
    }

    private void RefreshCloudSyncSection()
    {
        var store = App.Store;
        var pal = SurfacePalette.ForMode(store.Prefs.ThemeMode);
        var configured = store.IsCloudSyncConfigured;

        CloudSyncIcon.Foreground = configured ? pal.Accent : pal.TextSecondary;
        CloudSyncTitleText.Text = configured
            ? $"已绑定同步目录：{store.Prefs.CloudSyncFolderName}"
            : "跨端云盘同步（iCloud Drive / OneDrive ↔ Mac / iPad）";

        if (configured)
        {
            CloudSyncSubtitleText.Text = string.IsNullOrWhiteSpace(store.CloudSyncStatus)
                ? store.Prefs.CloudSyncFolderPath
                : store.CloudSyncStatus;
        }
        else
        {
            var detected = CloudDriveSyncService.DetectDefaultICloudDriveFolder();
            CloudSyncSubtitleText.Text = detected is not null
                ? $"检测到本机云盘目录（{detected}），点击下方按钮选中与 Mac / iPad 相同的同步子文件夹即可自动互通。"
                : "在 Windows（iCloud Drive / OneDrive）、Mac 与 iPad 上分别选中同一个同步文件夹（如 BaitizhanSync）即可自动双向同步。";
        }

        CloudSyncSpinner.IsActive = store.IsCloudSyncing;
        CloudSyncSpinner.Visibility = store.IsCloudSyncing ? Visibility.Visible : Visibility.Collapsed;

        if (!string.IsNullOrWhiteSpace(store.CloudSyncError))
        {
            CloudSyncErrorBanner.Visibility = Visibility.Visible;
            CloudSyncErrorBanner.Background = pal.WrongFill;
            CloudSyncErrorText.Text = store.CloudSyncError;
            CloudSyncErrorText.Foreground = pal.RedText;
        }
        else
        {
            CloudSyncErrorBanner.Visibility = Visibility.Collapsed;
        }

        _loading = true;
        CloudAutoSyncToggle.Visibility = configured ? Visibility.Visible : Visibility.Collapsed;
        CloudAutoSyncToggle.IsOn = store.Prefs.CloudAutoSyncEnabled;
        _loading = false;

        PickCloudFolderBtn.Visibility = configured ? Visibility.Collapsed : Visibility.Visible;
        SyncNowBtn.Visibility = configured ? Visibility.Visible : Visibility.Collapsed;
        SyncNowBtn.Content = store.IsCloudSyncing ? "同步中…" : "立即双向同步";
        SyncNowBtn.IsEnabled = !store.IsCloudSyncing;
        ChangeCloudFolderBtn.Visibility = configured ? Visibility.Visible : Visibility.Collapsed;
        ChangeCloudFolderBtn.IsEnabled = !store.IsCloudSyncing;
        UnbindCloudFolderBtn.Visibility = configured ? Visibility.Visible : Visibility.Collapsed;
        UnbindCloudFolderBtn.IsEnabled = !store.IsCloudSyncing;
    }

    private void LoadFromStore()
    {
        _loading = true;
        try
        {
            var store = App.Store;
            var pal = SurfacePalette.ForMode(store.Prefs.ThemeMode);
            PageRoot.Background = pal.Canvas;
            foreach (var c in new[] { CloudSyncCard, BanksCard, AppearanceCard, ApiCard, SkillCard })
            {
                c.Background = pal.CardFill;
                c.BorderBrush = pal.CardBorder;
            }

            RefreshCloudSyncSection();

            ThemeCombo.SelectedIndex = store.Prefs.ThemeMode switch
            {
                AppThemeMode.System => 0,
                AppThemeMode.Dark => 1,
                AppThemeMode.Light => 2,
                _ => 3
            };
            AllShortAnswerToggle.IsOn = store.Prefs.AllShortAnswerMode;
            AutoNextToggle.IsOn = store.Prefs.AutoNext;
            DelaySlider.Value = store.Prefs.DelaySeconds;
            DelaySlider.Header = $"答对后停留时间（{store.Prefs.DelaySeconds:0.0} 秒）";
            DelaySlider.IsEnabled = store.Prefs.AutoNext;

            ApiUrlBox.Text = store.Prefs.ApiUrl;
            ApiKeyBox.Password = store.Prefs.ApiKey;
            ApiModelBox.Text = store.Prefs.ApiModel;
            ProactiveToggle.IsOn = store.Prefs.AiProactiveEnabled;
            SkillTemplateBox.Text = store.Prefs.SystemPrompt;
            RenderedPromptExpander.Header = $"预览当前科目《{store.ActiveBank.Name}》变量填充后的最终系统提示词";
            RenderedPromptText.Text = store.RenderedSystemPrompt;
            ResetWrongBookBtn.Content = $"重置《{store.ActiveBank.Name}》错题本（{store.WrongQuestions.Count} 题）";
            ResetWrongBookBtn.IsEnabled = store.WrongQuestions.Count > 0;
            ClearHistoryBtn.Content = $"清空《{store.ActiveBank.Name}》本机刷题记录";

            // 快捷预设按钮
            PresetsPanel.Children.Clear();
            foreach (var p in ApiPreset.All)
            {
                var btn = new Button { Content = p.Name, Padding = new Thickness(10, 4, 10, 4), FontSize = 12.5 };
                var preset = p;
                btn.Click += (_, _) =>
                {
                    ApiUrlBox.Text = preset.Url;
                    ApiModelBox.Text = preset.Model;
                    TestStatusText.Text = $"已填入 {preset.Name} 预设，请粘贴你的 API Key";
                };
                PresetsPanel.Children.Add(btn);
            }

            // 科目列表
            BanksHeaderText.Text = $"全科题库管理（共 {store.Banks.Count} 个科目）";
            BanksListPanel.Children.Clear();
            if (store.Banks.Count == 0)
            {
                BanksListPanel.Children.Add(new TextBlock { Text = "当前暂无科目，请点击右上角导入第一个题库。", FontSize = 13, Foreground = pal.TextSecondary });
            }
            else
            {
                foreach (var bank in store.Banks)
                {
                    var isCurrent = bank.Id == store.Prefs.ActiveBankId;
                    var row = new Grid { ColumnSpacing = 10, Padding = new Thickness(8, 6, 8, 6) };
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                    row.Children.Add(new FontIcon { Glyph = bank.DisplayGlyph, FontSize = 16, Foreground = isCurrent ? pal.Accent : pal.TextSecondary, VerticalAlignment = VerticalAlignment.Center });

                    var info = new StackPanel { Spacing = 2 };
                    info.Children.Add(new TextBlock
                    {
                        Text = bank.Name + (isCurrent ? "（当前）" : "") + (bank.IsBuiltIn ? " · 内置" : ""),
                        FontSize = 13.5,
                        FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                        Foreground = pal.TextPrimary
                    });
                    info.Children.Add(new TextBlock
                    {
                        Text = $"{bank.QuestionCount} 题 · {bank.DomainDescription}",
                        FontSize = 12,
                        Foreground = pal.TextSecondary,
                        TextTrimming = TextTrimming.CharacterEllipsis
                    });
                    Grid.SetColumn(info, 1);
                    row.Children.Add(info);

                    var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
                    var bid = bank.Id;
                    if (!isCurrent)
                    {
                        var sw = new Button { Content = "切换", Padding = new Thickness(10, 4, 10, 4) };
                        sw.Click += (_, _) => { store.SelectBank(bid); LoadFromStore(); };
                        actions.Children.Add(sw);
                    }
                    if (!bank.IsBuiltIn)
                    {
                        var del = new Button { Content = new FontIcon { Glyph = "\uE74D", FontSize = 13 }, Padding = new Thickness(8, 5, 8, 5) };
                        del.Click += async (_, _) =>
                        {
                            var dlg = new ContentDialog
                            {
                                XamlRoot = this.XamlRoot,
                                Title = $"确认删除科目《{bank.Name}》？",
                                Content = "删除后该科目的题库与刷题记录将从本机移除（开启云同步时也会同步删除）。",
                                PrimaryButtonText = "删除科目",
                                CloseButtonText = "取消"
                            };
                            if (await dlg.ShowAsync() == ContentDialogResult.Primary)
                            {
                                store.DeleteBank(bid);
                                LoadFromStore();
                            }
                        };
                        actions.Children.Add(del);
                    }
                    Grid.SetColumn(actions, 2);
                    row.Children.Add(actions);

                    BanksListPanel.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(9),
                        Background = pal.Canvas,
                        Child = row
                    });
                }
            }
        }
        finally
        {
            _loading = false;
        }
    }

    private async void PickCloudFolderBtn_Click(object sender, RoutedEventArgs e)
    {
        var picker = new FolderPicker
        {
            SuggestedStartLocation = PickerLocationId.DocumentsLibrary
        };
        picker.FileTypeFilter.Add("*");

        if (App.MainWindowInstance is not null)
        {
            var hwnd = WindowNative.GetWindowHandle(App.MainWindowInstance);
            InitializeWithWindow.Initialize(picker, hwnd);
        }

        var folder = await picker.PickSingleFolderAsync();
        if (folder is null) return;
        App.Store.BindCloudSyncFolder(folder.Path);
        LoadFromStore();
    }

    private void SyncNowBtn_Click(object sender, RoutedEventArgs e)
    {
        _ = App.Store.SyncWithCloudDriveAsync("manual");
    }

    private void UnbindCloudFolderBtn_Click(object sender, RoutedEventArgs e)
    {
        App.Store.UnbindCloudSyncFolder();
        LoadFromStore();
    }

    private void CloudAutoSyncToggle_Toggled(object sender, RoutedEventArgs e)
    {
        if (_loading) return;
        App.Store.Prefs.CloudAutoSyncEnabled = CloudAutoSyncToggle.IsOn;
        App.Store.SavePrefs();
        if (CloudAutoSyncToggle.IsOn) App.Store.StartCloudSyncMonitoring();
        else App.Store.StopCloudSyncMonitoring();
    }

    private void GoImportBtn_Click(object sender, RoutedEventArgs e) => App.MainWindowInstance?.NavigateToTag("import_bank");

    private void ThemeCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading) return;
        App.Store.Prefs.ThemeMode = ThemeCombo.SelectedIndex switch
        {
            0 => AppThemeMode.System,
            1 => AppThemeMode.Dark,
            2 => AppThemeMode.Light,
            _ => AppThemeMode.Beige
        };
        App.Store.SavePrefs();
        LoadFromStore();
    }

    private void AllShortAnswerToggle_Toggled(object sender, RoutedEventArgs e)
    {
        if (_loading) return;
        App.Store.Prefs.AllShortAnswerMode = AllShortAnswerToggle.IsOn;
        App.Store.SavePrefs();
    }

    private void AutoNextToggle_Toggled(object sender, RoutedEventArgs e)
    {
        if (_loading) return;
        App.Store.Prefs.AutoNext = AutoNextToggle.IsOn;
        DelaySlider.IsEnabled = AutoNextToggle.IsOn;
        App.Store.SavePrefs();
    }

    private void DelaySlider_ValueChanged(object sender, Microsoft.UI.Xaml.Controls.Primitives.RangeBaseValueChangedEventArgs e)
    {
        if (_loading) return;
        App.Store.Prefs.DelaySeconds = e.NewValue;
        DelaySlider.Header = $"答对后停留时间（{e.NewValue:0.0} 秒）";
        App.Store.SavePrefs();
    }

    private void ApiField_Changed(object sender, TextChangedEventArgs e)
    {
        if (_loading) return;
        App.Store.Prefs.ApiUrl = ApiUrlBox.Text ?? "";
        App.Store.Prefs.ApiModel = ApiModelBox.Text ?? "";
        App.Store.SavePrefs();
    }

    private void ApiKeyBox_PasswordChanged(object sender, RoutedEventArgs e)
    {
        if (_loading) return;
        App.Store.Prefs.ApiKey = ApiKeyBox.Password ?? "";
        App.Store.SavePrefs();
    }

    private void ProactiveToggle_Toggled(object sender, RoutedEventArgs e)
    {
        if (_loading) return;
        App.Store.Prefs.AiProactiveEnabled = ProactiveToggle.IsOn;
        App.Store.SavePrefs();
    }

    private void SkillTemplateBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        if (_loading) return;
        App.Store.Prefs.SystemPrompt = SkillTemplateBox.Text ?? "";
        App.Store.SavePrefs();
        RenderedPromptText.Text = App.Store.RenderedSystemPrompt;
    }

    private void ResetSkillBtn_Click(object sender, RoutedEventArgs e)
    {
        SkillTemplateBox.Text = PromptTemplateEngine.DefaultTemplate;
    }

    private async void TestApiBtn_Click(object sender, RoutedEventArgs e)
    {
        if (!App.Store.HasValidApiKey)
        {
            TestStatusText.Text = "请先填写 API Key";
            return;
        }
        TestApiBtn.IsEnabled = false;
        TestStatusText.Text = "正在测试连接…";
        try
        {
            var res = await AiService.SendAsync(App.Store.Prefs.ApiUrl, App.Store.Prefs.ApiKey, App.Store.Prefs.ApiModel, "", "请仅回复：连接成功", maxTokens: 32);
            TestStatusText.Text = $"✅ 连接成功（{(res.Length > 24 ? res[..24] : res)}）";
        }
        catch (Exception ex)
        {
            TestStatusText.Text = $"❌ {ex.Message}";
        }
        finally
        {
            TestApiBtn.IsEnabled = true;
        }
    }

    private async void ResetWrongBookBtn_Click(object sender, RoutedEventArgs e)
    {
        var count = App.Store.WrongQuestions.Count;
        if (count == 0) return;

        var dlg = new ContentDialog
        {
            XamlRoot = this.XamlRoot,
            Title = $"确认重置《{App.Store.ActiveBank.Name}》错题本？",
            Content = $"将把当前 {count} 道错题全部移出错题本（保留题库与历史答题次数，后续再次答错会自动重新收录）。",
            PrimaryButtonText = "确定重置",
            CloseButtonText = "取消"
        };
        if (await dlg.ShowAsync() == ContentDialogResult.Primary)
        {
            App.Store.ResetWrongBook();
            LoadFromStore();
        }
    }

    private async void ClearHistoryBtn_Click(object sender, RoutedEventArgs e)
    {
        var dlg = new ContentDialog
        {
            XamlRoot = this.XamlRoot,
            Title = $"确认清空《{App.Store.ActiveBank.Name}》刷题记录？",
            Content = "仅清空当前科目的答题记录、已掌握标记与 AI 诊断缓存（保留个人笔记与题库本身）。",
            PrimaryButtonText = "确定清空",
            CloseButtonText = "取消"
        };
        if (await dlg.ShowAsync() == ContentDialogResult.Primary)
        {
            App.Store.ClearCurrentBankHistory();
            LoadFromStore();
        }
    }
}
