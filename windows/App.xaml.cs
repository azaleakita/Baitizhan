using Microsoft.UI.Xaml;
using AIExamSlash.Services;

namespace AIExamSlash;

public partial class App : Application
{
    public static ExamStore Store { get; } = new();
    public static MainWindow? MainWindowInstance { get; private set; }

    public App()
    {
        this.InitializeComponent();
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        MainWindowInstance = new MainWindow();
        MainWindowInstance.Activate();
    }
}
