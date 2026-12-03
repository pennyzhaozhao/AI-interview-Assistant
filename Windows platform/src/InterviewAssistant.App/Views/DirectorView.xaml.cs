using System.Windows;
using System.Windows.Controls;
using InterviewAssistant.Services;
using InterviewAssistant.Models;
namespace InterviewAssistant.Views;
public partial class DirectorView : UserControl
{
    private ViewModels.DirectorViewModel? _subscribedViewModel;
    private Windows.PrompterWindow? _prompterWindow;

    public DirectorView() => InitializeComponent();

    private async void DirectorView_Loaded(object sender, System.Windows.RoutedEventArgs e)
    {
        if (DataContext is not ViewModels.DirectorViewModel viewModel) return;
        if (!ReferenceEquals(_subscribedViewModel, viewModel))
        {
            if (_subscribedViewModel is not null) _subscribedViewModel.HostBoardRequested -= OpenHostBoard;
            if (_subscribedViewModel is not null) _subscribedViewModel.HostPacketReceived -= ApplyHostPacket;
            _subscribedViewModel = viewModel;
            viewModel.HostBoardRequested += OpenHostBoard;
            viewModel.HostPacketReceived += ApplyHostPacket;
        }
        await viewModel.StartWebControllerAsync();
    }

    private void OpenHostBoard()
    {
        var main = Application.Current.MainWindow as MainWindow;
        var previous = _prompterWindow;
        var session = new InterviewSessionModel
        {
            Title = "Director Mode",
            Role = "Director Mode",
            Kind = "director"
        };
        AppServices.Current.DataStore.Data.Sessions.Insert(0, session);
        AppServices.Current.DataStore.ScheduleSave();
        var prompter = new Windows.PrompterWindow(session);
        _prompterWindow = prompter;
        prompter.DirectorQuestionCaptured += OnDirectorQuestionCaptured;
        prompter.DirectorScreenshotCaptured += OnDirectorScreenshotCaptured;
        prompter.DirectorModeChanged += OnDirectorModeChanged;
        // The main window steps aside while the host board is open (same as an interview).
        main?.BeginInterviewWindow();
        prompter.Closed += (_, _) =>
        {
            if (!ReferenceEquals(_prompterWindow, prompter)) { main?.EndInterviewWindow(); return; }
            if (_subscribedViewModel is not null) _subscribedViewModel.PublishHostState(false, "director");
            _prompterWindow = null;
            main?.EndInterviewWindow();
        };
        previous?.Close();
        prompter.Show();
        _subscribedViewModel?.PublishHostState(true, "director");
    }

    private void OnDirectorQuestionCaptured(string text) => _subscribedViewModel?.PublishHostQuestion(text);
    private void OnDirectorScreenshotCaptured(string path) => _subscribedViewModel?.PublishHostScreenshot(path);
    private void OnDirectorModeChanged(bool isDirector) => _subscribedViewModel?.PublishHostState(true, isDirector ? "director" : "ai");
    private void ApplyHostPacket(DirectorPacket packet) => _prompterWindow?.ApplyDirectorPacket(packet);

    private void DirectorScreenshot_Click(object sender, RoutedEventArgs e)
    {
        var base64 = _subscribedViewModel?.SelectedQuestion?.ImageBase64;
        if (string.IsNullOrWhiteSpace(base64)) return;
        try
        {
            var path = System.IO.Path.Combine(System.IO.Path.GetTempPath(), $"interview-director-{Guid.NewGuid():N}.png");
            System.IO.File.WriteAllBytes(path, Convert.FromBase64String(base64));
            _ = new Windows.ImagePreviewWindow(path) { Owner = Window.GetWindow(this) }.ShowDialog();
        }
        catch { }
    }
}
