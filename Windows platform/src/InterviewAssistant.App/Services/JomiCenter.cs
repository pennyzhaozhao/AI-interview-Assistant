using System.IO;
using System.Reflection;
using System.Windows;
using InterviewAssistant.Infrastructure;
using InterviewAssistant.Services.Jomi;

namespace InterviewAssistant.Services;

/// <summary>
/// App-wide Jomi state: the bundled help and spec files, the unread error (red dot) and whether an
/// interview is running (Jomi hides). Any thread may report; changes are raised on the UI thread.
/// </summary>
public sealed class JomiCenter : ObservableObject
{
    private readonly Lazy<JomiAgent> _agent;
    private string? _unreadErrorCode;
    private string? _unreadErrorDetail;
    private bool _interviewActive;
    private bool _mockInterviewActive;
    private string? _feedbackUpdate;

    private JomiCenter()
    {
        _agent = new Lazy<JomiAgent>(CreateAgent);
        AIService.RequestFailed += (error, cancelled) =>
        {
            if (JomiErrorCatalog.CodeForAIException(error, cancelled) is { } code) Report(code, error.Message);
        };
    }

    public static JomiCenter Current { get; } = new();

    public JomiAgent Agent => _agent.Value;

    /// <summary>False when the bundled help/spec files could not be loaded: Jomi then stays hidden.</summary>
    public bool IsAvailable
    {
        get
        {
            _ = _agent.Value;   // loading decides it
            return _available;
        }
    }

    private bool _available = true;

    /// <summary>Never throws: a broken or missing bundle hides Jomi instead of stopping the app from starting.</summary>
    private JomiAgent CreateAgent()
    {
        try
        {
            var bundle = LoadBundle();
            if (bundle.HelpZh.Count == 0 || bundle.HelpEn.Count == 0) throw new InvalidDataException("No help articles are embedded (shared/help was missing at build time).");
            return new JomiAgent(bundle, EmbedForHelp);
        }
        catch (Exception error)
        {
            _available = false;
            App.WriteLog($"Jomi disabled: could not load its help bundle:{Environment.NewLine}{error}");
            return new JomiAgent(JomiBundle.Empty());
        }
    }

    public string? UnreadErrorCode { get => _unreadErrorCode; private set => SetProperty(ref _unreadErrorCode, value); }
    public string? UnreadErrorDetail => _unreadErrorDetail;

    /// <summary>A formal interview's prompter is open.</summary>
    public bool InterviewActive { get => _interviewActive; set => OnUi(() => { if (SetProperty(ref _interviewActive, value)) OnPropertyChanged(nameof(IsHidden)); }); }

    /// <summary>The embedded mock interview is open.</summary>
    public bool MockInterviewActive { get => _mockInterviewActive; set => OnUi(() => { if (SetProperty(ref _mockInterviewActive, value)) OnPropertyChanged(nameof(IsHidden)); }); }

    public bool IsHidden => _interviewActive || _mockInterviewActive || !IsAvailable;

    /// <summary>A feedback record changed status since the user last looked (text for the chat), or null.</summary>
    public string? FeedbackUpdate { get => _feedbackUpdate; private set => SetProperty(ref _feedbackUpdate, value); }

    /// <summary>Records an error for Jomi to explain. Unknown codes are ignored. Never opens the chat by itself.</summary>
    public void Report(string code, string? detail = null)
    {
        OnUi(() =>
        {
            if (Agent.Bundle.Errors.Get(code) is null) return;
            _unreadErrorDetail = detail;
            UnreadErrorCode = code;
            OnPropertyChanged(nameof(UnreadErrorDetail));
        });
    }

    public void MarkErrorRead() => OnUi(() => { _unreadErrorDetail = null; UnreadErrorCode = null; });

    public void MarkFeedbackUpdateRead() => OnUi(() => FeedbackUpdate = null);

    /// <summary>Checks submitted feedback once (on start). A status change shows the red dot with a line for the chat.</summary>
    public async Task CheckFeedbackUpdatesAsync()
    {
        try
        {
            var before = SupportLogUploader.LoadHistory().ToDictionary(item => item.Code, item => item.Status);
            if (before.Count == 0) return;
            var after = await SupportLogUploader.RefreshHistoryAsync();
            var changed = after.FirstOrDefault(item => before.TryGetValue(item.Code, out var status) && status != item.Status);
            if (changed is null) return;
            var chinese = LocalizationManager.Instance.IsChinese;
            OnUi(() => FeedbackUpdate = Agent.T("feedback.status.updated", chinese, changed.Code, Agent.StatusLabel(changed.Status, chinese)));
        }
        catch
        {
            // Offline: try again next launch.
        }
    }

    private static float[][]? EmbedForHelp(IReadOnlyList<string> texts, bool asQueries) =>
        AppServices.Current.KnowledgeIndex?.EmbedTexts(texts, asQueries);

    /// <summary>shared/help and shared/jomi are embedded at build time (see the csproj).</summary>
    private static JomiBundle LoadBundle()
    {
        var assembly = Assembly.GetExecutingAssembly();
        var names = assembly.GetManifestResourceNames();
        string Read(string name)
        {
            using var stream = assembly.GetManifestResourceStream(name) ?? throw new FileNotFoundException(name);
            using var reader = new StreamReader(stream);
            return reader.ReadToEnd();
        }
        return JomiBundle.Load(
            name => Read("JomiSpec." + name),
            language => names.Where(name => name.StartsWith("JomiHelp." + language + ".", StringComparison.Ordinal)).Order(StringComparer.Ordinal).Select(Read).ToList());
    }

    private static void OnUi(Action action)
    {
        var dispatcher = Application.Current?.Dispatcher;
        if (dispatcher is null || dispatcher.CheckAccess()) action();
        else dispatcher.BeginInvoke(action);
    }
}
