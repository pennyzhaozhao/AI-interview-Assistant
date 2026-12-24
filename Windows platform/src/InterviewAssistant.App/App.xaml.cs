using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using InterviewAssistant.Services;

namespace InterviewAssistant;

public partial class App : Application
{
    private int _fatalErrorReported;
    private const string InstanceMutexName = "Local\\Jomi.InterviewAssistant.SingleInstance";
    private const string ActivateEventName = "Local\\Jomi.InterviewAssistant.Activate";
    private Mutex? _instanceMutex;
    private EventWaitHandle? _activateEvent;
    private RegisteredWaitHandle? _activateRegistration;

    private static readonly string LogDirectory = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "InterviewAssistant",
        "Logs");

    private static readonly string LogPath = Path.Combine(LogDirectory, "startup.log");

    protected override void OnExit(ExitEventArgs e)
    {
        _activateRegistration?.Unregister(null);
        _activateEvent?.Dispose();
        if (_instanceMutex is not null)
        {
            try { _instanceMutex.ReleaseMutex(); } catch { }
            _instanceMutex.Dispose();
        }
        // Stop background indexing and close the local index (a half-finished batch is simply redone next launch).
        try { AppServices.Current.KnowledgeIndex?.Dispose(); } catch (Exception) { }
        base.OnExit(e);
    }

    protected override async void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        _instanceMutex = new Mutex(initiallyOwned: true, InstanceMutexName, out var isFirstInstance);
        _activateEvent = new EventWaitHandle(false, EventResetMode.AutoReset, ActivateEventName);
        if (!isFirstInstance)
        {
            _activateEvent.Set();
            _activateEvent.Dispose();
            _activateEvent = null;
            _instanceMutex.Dispose();
            _instanceMutex = null;
            Shutdown();
            return;
        }
        _activateRegistration = ThreadPool.RegisterWaitForSingleObject(
            _activateEvent,
            (_, _) => Dispatcher.BeginInvoke(new Action(() =>
                (Application.Current.MainWindow as global::InterviewAssistant.MainWindow)?.ShowFromExternalActivation())),
            null,
            Timeout.Infinite,
            executeOnlyOnce: false);

        // Keep hover text from appearing above screen shares and avoid a visual
        // style the app does not use. Registering once at the application level
        // also covers controls created later in code-behind and secondary windows.
        EventManager.RegisterClassHandler(
            typeof(FrameworkElement),
            ToolTipService.ToolTipOpeningEvent,
            new ToolTipEventHandler(SuppressToolTip));

        DispatcherUnhandledException += OnDispatcherUnhandledException;
        // Crashes off the UI thread (native/background) otherwise leave no trace in startup.log.
        AppDomain.CurrentDomain.UnhandledException += (_, args) =>
            WriteLog($"FATAL (non-UI thread, terminating={args.IsTerminating}):{Environment.NewLine}{args.ExceptionObject}");
        TaskScheduler.UnobservedTaskException += (_, args) =>
            WriteLog($"Unobserved task exception:{Environment.NewLine}{args.Exception}");
        ShutdownMode = ShutdownMode.OnExplicitShutdown;

        try
        {
            WriteLog($"Application starting. Runtime: {Environment.Version}; OS: {Environment.OSVersion}");
            await AppServices.Current.InitializeAsync();
            WriteLog($"Local data loaded from {AppServices.Current.DataStore.DataPath}.");
            LocalizationManager.Apply(AppServices.Current.DataStore.Data.Preferences.Language);
            WriteLog("Language applied.");
            ThemeManager.Apply(AppServices.Current.DataStore.Data.Preferences.Theme);
            WriteLog("Theme applied.");

            var window = new MainWindow
            {
                Topmost = true
            };

            WriteLog("Main window created.");
            MainWindow = window;
            ShutdownMode = ShutdownMode.OnMainWindowClose;
            window.ContentRendered += async (_, _) =>
            {
                window.Activate();
                window.Focus();
                window.Topmost = false;
                WriteLog($"Main window rendered at {window.Left:0},{window.Top:0} ({window.ActualWidth:0}x{window.ActualHeight:0}).");
                await AfterLaunchAsync(window, e.Args);
            };

            window.Show();
            WriteLog("Main window Show() completed.");
        }
        catch (Exception exception)
        {
            ReportFatalError("Jomi could not open its main window.", exception);
            Shutdown(-1);
        }
    }

    private static void SuppressToolTip(object sender, ToolTipEventArgs e) => e.Handled = true;

    private static async Task AfterLaunchAsync(Window owner, string[] args)
    {
        _ = UpdateInstaller.CleanupAsync();
        if (UpdateInstaller.UpdatedFrom(args) is { } previous)
        {
            // Launched by the in-app updater: confirm instead of checking again.
            InterviewAssistant.Windows.AppDialog.Show(owner,
                LocalizationManager.Text("Update successful"),
                string.Format(LocalizationManager.Text("Jomi was updated from {0} to {1}."), previous, UpdateChecker.CurrentVersion),
                InterviewAssistant.Windows.DialogTone.Success);
            return;
        }
        var result = await UpdateChecker.CheckAsync();
        if (!result.Succeeded || !result.UpdateAvailable) return;
        InterviewAssistant.Windows.UpdateWindow.ShowFor(owner, result);
    }

    private void OnDispatcherUnhandledException(object sender, DispatcherUnhandledExceptionEventArgs e)
    {
        e.Handled = true;

        if (Interlocked.Exchange(ref _fatalErrorReported, 1) != 0)
        {
            WriteLog($"Additional UI error during shutdown:{Environment.NewLine}{e.Exception}");
            return;
        }

        ReportFatalError("Jomi encountered an unexpected UI error.", e.Exception);
        Shutdown(-1);
    }

    private static void ReportFatalError(string message, Exception exception)
    {
        WriteLog($"FATAL: {message}{Environment.NewLine}{exception}");
        MessageBox.Show(
            $"{message}\n\n{exception.Message}\n\nLog: {LogPath}",
            "Jomi",
            MessageBoxButton.OK,
            MessageBoxImage.Error);
    }

    internal static void WriteLog(string message)
    {
        try
        {
            Directory.CreateDirectory(LogDirectory);
            File.AppendAllText(
                LogPath,
                $"[{DateTimeOffset.Now:O}] {message}{Environment.NewLine}");
        }
        catch
        {
            // Logging must never prevent the application from starting.
        }
    }
}
