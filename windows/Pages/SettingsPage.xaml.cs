using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using AIExamSlash.Models;
using AIExamSlash.Services;

namespace AIExamSlash.Pages;

public sealed partial class SettingsPage : Page
{
    private bool _loading = true;

    public SettingsPage()
    {
        this.InitializeComponent();
        Loaded += (_, _) => LoadFromStore();
    }

    private void LoadFromStore()
    {
        _loading = true;
        try
        {
            var store = App.Store;
            var pal = SurfacePalette.ForMode(store.Prefs.ThemeMode);
            PageRoot.Background = pal.Canvas;
            foreach (var c in new[] { BanksCard, AppearanceCard, ApiCard, SkillCard })
            {
                c.Background = pal.CardFill;
                c.BorderBrush = pal.CardBorder;
            }

            ThemeCombo.SelectedIndex = store.Prefs.ThemeMode switch
            {
                AppThemeMode.Dark => 0,
                AppThemeMode.Light => 1,
                _ => 2
            };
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

                    row.Children.Add(new FontIcon { Glyph = bank.Glyph, FontSize = 16, Foreground = isCurrent ? pal.Accent : pal.TextSecondary, VerticalAlignment = VerticalAlignment.Center });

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
                                Content = "删除后该科目的题库与刷题记录将从本机移除，无法恢复。",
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

    private void GoImportBtn_Click(object sender, RoutedEventArgs e) => App.MainWindowInstance?.NavigateToTag("import_bank");

    private void ThemeCombo_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading) return;
        App.Store.Prefs.ThemeMode = ThemeCombo.SelectedIndex switch
        {
            0 => AppThemeMode.Dark,
            1 => AppThemeMode.Light,
            _ => AppThemeMode.Beige
        };
        App.Store.SavePrefs();
        LoadFromStore();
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

    private async void ClearHistoryBtn_Click(object sender, RoutedEventArgs e)
    {
        var dlg = new ContentDialog
        {
            XamlRoot = this.XamlRoot,
            Title = $"确认清空《{App.Store.ActiveBank.Name}》刷题记录？",
            Content = "仅清空当前科目的答题记录、已掌握标记与 AI 诊断缓存，不会删除题库本身。",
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
