using System.Collections.ObjectModel;
using System.ComponentModel;
using System.IO;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using InterviewAssistant.Infrastructure;
using InterviewAssistant.Models;
using InterviewAssistant.Services;
using InterviewAssistant.Services.Jomi;

namespace InterviewAssistant.ViewModels;

public sealed record JomiLinkOption(Guid? Id, string Title)
{
    public override string ToString() => Title;
}

/// <summary>The floating Jomi sprite and its chat panel. Offline only in this version: nothing is sent to a model.</summary>
public sealed class JomiViewModel : ObservableObject
{
    private static readonly Dictionary<string, ImageSource> Sprites = new(StringComparer.Ordinal);

    private readonly JomiCenter _center = JomiCenter.Current;
    private readonly AppDataStore _store = AppServices.Current.DataStore;
    private readonly DispatcherTimer _moodTimer = new() { Interval = TimeSpan.FromSeconds(1.6) };
    private string _inputText = "";
    private bool _isOpen;
    private bool _isExpanded;
    private string? _transientMood;
    private bool _isThinking;
    private JomiLinkOption? _selectedLink;
    private bool _suppressLinkMessage;
    private bool _loaded;

    public JomiViewModel()
    {
        _moodTimer.Tick += (_, _) => { _moodTimer.Stop(); _transientMood = null; RaiseMood(); };
        _center.PropertyChanged += Center_PropertyChanged;
        _store.Changed += RefreshLinkOptions;
        _store.DataReset += () => { Messages.Clear(); SaveConversation(); RefreshLinkOptions(); };
        LocalizationManager.Instance.LanguageChanged += RefreshTexts;

        SendCommand = new RelayCommand(() => _ = SendAsync(InputText));
        NewChatCommand = new RelayCommand(NewChat);
        ToggleExpandCommand = new RelayCommand(() => IsExpanded = !IsExpanded);
        CloseCommand = new RelayCommand(Close);
        _isExpanded = _store.Data.Preferences.JomiExpanded;
        RefreshLinkOptions();
        // Newer help from the server, a little after start-up (also checked each time the chat opens).
        _ = Task.Delay(TimeSpan.FromSeconds(8)).ContinueWith(_ => _center.CheckContentUpdateAsync(), TaskScheduler.Default);
    }

    public ObservableCollection<JomiMessageViewModel> Messages { get; } = [];
    public ObservableCollection<JomiLinkOption> LinkOptions { get; } = [];
    public ICommand SendCommand { get; }
    public ICommand NewChatCommand { get; }
    public ICommand ToggleExpandCommand { get; }
    public ICommand CloseCommand { get; }

    /// <summary>Runs a navigation action id (open_page:…, open_settings:…, open_system:…, check_updates).</summary>
    public Action<string>? Navigate { get; set; }
    /// <summary>Makes a scheduled interview current and shows the home page.</summary>
    public Action<Guid>? PrepareInterview { get; set; }
    /// <summary>Raised after a message is added so the view can scroll to it.</summary>
    public event Action? MessageAdded;

    private JomiAgent Agent => _center.Agent;
    private static bool Chinese => LocalizationManager.Instance.IsChinese;
    private string T(string key, params object[] args) => Agent.T(key, Chinese, args);

    public string InputText
    {
        get => _inputText;
        set
        {
            if (SetProperty(ref _inputText, value)) RaiseMood();
        }
    }

    public bool IsOpen
    {
        get => _isOpen;
        private set
        {
            if (!SetProperty(ref _isOpen, value)) return;
            RaiseMood();
            OnPropertyChanged(nameof(ShowTip));
        }
    }

    public bool IsExpanded
    {
        get => _isExpanded;
        set
        {
            if (!SetProperty(ref _isExpanded, value)) return;
            _store.Data.Preferences.JomiExpanded = value;
            _store.ScheduleSave();
            OnPropertyChanged(nameof(ExpandTip));
            OnPropertyChanged(nameof(ExpandGlyph));
        }
    }

    public bool IsHidden => _center.IsHidden;
    public bool HasBadge => _center.UnreadErrorCode is not null || _center.FeedbackUpdate is not null;
    public bool ShowTip => !IsOpen;
    public bool IsAIMode => KnowledgeAssistant.IsAIConfigured();

    public string Mood
    {
        get
        {
            if (_isThinking) return JomiMoods.Think;
            if (_transientMood is not null) return _transientMood;
            if (!IsOpen) return HasBadge ? JomiMoods.Oops : JomiMoods.Idle;
            return JomiMoods.Listen;   // the panel is open: Jomi is listening
        }
    }

    public ImageSource SpriteSource => Sprite(Mood);

    public static ImageSource Sprite(string mood)
    {
        if (Sprites.TryGetValue(mood, out var cached)) return cached;
        var image = new BitmapImage();
        image.BeginInit();
        image.UriSource = new Uri($"pack://application:,,,/InterviewAssistant;component/Assets/Jomi/jomi-{mood}.png", UriKind.Absolute);
        image.CacheOption = BitmapCacheOption.OnLoad;
        image.EndInit();
        image.Freeze();
        Sprites[mood] = image;
        return image;
    }

    // Texts (all from shared/jomi/strings.json).
    public string TipText => HasBadge ? T("tip.error") : T("tip.idle");
    public string ModeLabel => IsAIMode ? T("mode.ai") : T("mode.offline");
    public string FooterText => T("footer.keys") + " · " + T("footer.offline");
    public string Placeholder => T("input.placeholder");
    public string SendText => T("input.send");
    public string NewChatTip => T("header.new");
    public string ExpandTip => IsExpanded ? T("header.shrink") : T("header.expand");
    public string ExpandGlyph => IsExpanded ? "" : "";
    public string CloseTip => T("header.close");
    public string LinkLabel => T("context.label");

    public JomiLinkOption? SelectedLink
    {
        get => _selectedLink;
        set
        {
            if (value is null || !SetProperty(ref _selectedLink, value) || _suppressLinkMessage || !_loaded) return;
            AddJomi(new JomiMessage { Text = value.Id is null ? T("context.cleared") : T("context.switched", value.Title) });
        }
    }

    public void ToggleOpen()
    {
        if (IsOpen) Close();
        else Open();
    }

    public void Open()
    {
        EnsureLoaded();
        IsOpen = true;
        _ = _center.CheckContentUpdateAsync();
        if (_center.UnreadErrorCode is { } code)
        {
            var explanation = Agent.ExplainError(code, _center.UnreadErrorDetail, Context());
            explanation.Text = T("welcome.error") + "\n\n" + explanation.Text;
            AddJomi(explanation);
            _center.MarkErrorRead();
        }
        if (_center.FeedbackUpdate is { } update)
        {
            AddJomi(new JomiMessage { Text = update, Actions = ["open_settings:feedback"] });
            _center.MarkFeedbackUpdateRead();
        }
        if (Messages.Count == 0) AddJomi(Agent.Welcome(Context()));
        MessageAdded?.Invoke();
    }

    public void Close() => IsOpen = false;

    private void EnsureLoaded()
    {
        if (_loaded) return;
        _loaded = true;
        foreach (var message in JomiConversationStore.Load(ConversationPath)) Messages.Add(new JomiMessageViewModel(message, this));
        _ = _center.CheckFeedbackUpdatesAsync();
    }

    private string ConversationPath => Path.Combine(_store.DataDirectory, "jomi-chat.json");

    private void NewChat()
    {
        Messages.Clear();
        AddJomi(new JomiMessage { Text = T("cleared") });
        AddJomi(Agent.Welcome(Context()));
    }

    public async Task SendAsync(string text)
    {
        var clean = text.Trim();
        if (clean.Length == 0 || _isThinking) return;
        if (!IsOpen) Open();
        InputText = "";
        Add(JomiMessage.User(clean));
        _isThinking = true;
        RaiseMood();
        await Task.Delay(260);   // a short beat so the reply reads as an answer, not an echo
        JomiMessage reply;
        try { reply = Agent.Respond(clean, Context()); }
        finally { _isThinking = false; }
        AddJomi(reply);
    }

    public void ShowArticle(string id, string label)
    {
        Add(JomiMessage.User(label));
        if (Agent.ArticleById(id, Context()) is { } article) AddJomi(article);
    }

    public void RunAction(string action, JomiMessageViewModel source)
    {
        switch (action)
        {
            case "feedback_draft":
            case "feedback_report":
                AddJomi(Agent.FeedbackDraft(source.Model.FeedbackPrefill ?? "", Context()));
                break;
            default:
                Navigate?.Invoke(action);
                break;
        }
    }

    public async Task SubmitFeedbackAsync(JomiCardViewModel card)
    {
        if (card.Issue.Trim().Length == 0)
        {
            card.Hint = T("feedback.empty");
            return;
        }
        card.Hint = "";
        card.State = JomiCardStates.Sending;
        SaveConversation();
        try
        {
            // Only here, after the user clicked "Send", does anything leave the device.
            var record = await SupportLogUploader.SubmitFeedbackAsync(card.Issue, card.IncludeLogs);
            card.ResultCode = record.Code;
            card.State = JomiCardStates.Sent;
            Flash(JomiMoods.Success);
            AddJomi(new JomiMessage { Text = T("feedback.sent", "`" + record.Code + "`"), Actions = ["open_settings:feedback"], Mood = JomiMoods.Success });
        }
        catch (Exception error)
        {
            card.State = JomiCardStates.Failed;
            AddJomi(new JomiMessage { Text = T("feedback.failed", error.Message), Mood = JomiMoods.Oops });
        }
        SaveConversation();
    }

    public void CancelCard(JomiCardViewModel card)
    {
        card.State = JomiCardStates.Cancelled;
        AddJomi(new JomiMessage { Text = T("feedback.cancelled") });
    }

    public void ConfirmPrepare(JomiCardViewModel card)
    {
        if (!Guid.TryParse(card.Model.InterviewId, out var id) || _store.Data.ScheduledInterviews.All(item => item.Id != id))
        {
            card.State = JomiCardStates.Cancelled;
            return;
        }
        card.State = JomiCardStates.Done;
        PrepareInterview?.Invoke(id);
        Flash(JomiMoods.Success);
        AddJomi(new JomiMessage { Text = T("prepare.done", card.Model.InterviewTitle ?? ""), Mood = JomiMoods.Success });
    }

    public void CardChanged() => SaveConversation();

    private void AddJomi(JomiMessage message)
    {
        Add(message);
        Flash(message.Mood == JomiMoods.Speak || message.Mood == JomiMoods.Listen ? JomiMoods.Speak : message.Mood);
    }

    private void Add(JomiMessage message)
    {
        Messages.Add(new JomiMessageViewModel(message, this));
        while (Messages.Count > JomiConversationStore.Limit) Messages.RemoveAt(0);
        SaveConversation();
        MessageAdded?.Invoke();
    }

    private void SaveConversation()
    {
        if (_loaded) JomiConversationStore.Save(ConversationPath, Messages.Select(item => item.Model));
    }

    private void Flash(string mood)
    {
        _transientMood = mood;
        _moodTimer.Stop();
        _moodTimer.Start();
        RaiseMood();
    }

    private JomiContext Context()
    {
        var now = DateTimeOffset.Now;
        JomiInterviewInfo Info(ScheduledInterviewModel item) => new(item.Id.ToString(), Title(item), item.StartAt.ToLocalTime().DateTime);
        var linked = SelectedLink?.Id is { } id ? _store.Data.ScheduledInterviews.FirstOrDefault(item => item.Id == id) : null;
        return new JomiContext
        {
            Chinese = Chinese,
            HasAI = IsAIMode,
            UnreadErrorCode = _center.UnreadErrorCode,
            UnreadErrorDetail = _center.UnreadErrorDetail,
            Linked = linked is null ? null : Info(linked),
            Upcoming = _store.Data.ScheduledInterviews
                .Where(item => item.Status == ScheduledInterviewStatus.Pending && item.StartAt >= now.AddHours(-2))
                .OrderBy(item => item.StartAt).Select(Info).ToList(),
            Feedback = SupportLogUploader.LoadHistory().Select(item => new JomiFeedbackInfo(item.Code, item.Status, item.Issue, item.UpdatedAt)).ToList(),
            Now = now.LocalDateTime,
        };
    }

    private static string Title(ScheduledInterviewModel item) =>
        string.Join(" · ", new[] { item.Company, item.Role, item.Round }.Where(part => !string.IsNullOrWhiteSpace(part)));

    /// <summary>"Linked interview" choices: none, plus upcoming pending interviews. Defaults to the home page's current one.</summary>
    private void RefreshLinkOptions()
    {
        var keep = _selectedLink?.Id;
        var options = new List<JomiLinkOption> { new(null, T("context.none")) };
        options.AddRange(_store.Data.ScheduledInterviews
            .Where(x => x.Status == ScheduledInterviewStatus.Pending && x.StartAt >= DateTimeOffset.Now.AddHours(-2))
            .OrderBy(x => x.StartAt)
            .Select(item => new JomiLinkOption(item.Id, Title(item))));
        // The store raises Changed on every save: rebuild only when the choices really changed.
        if (_selectedLink is not null && options.SequenceEqual(LinkOptions)) return;
        _suppressLinkMessage = true;
        LinkOptions.Clear();
        foreach (var option in options) LinkOptions.Add(option);
        var preferred = keep ?? _store.Data.Preferences.CurrentScheduledInterviewId;
        _selectedLink = LinkOptions.FirstOrDefault(option => option.Id == preferred) ?? LinkOptions[0];
        OnPropertyChanged(nameof(SelectedLink));
        _suppressLinkMessage = false;
    }

    /// <summary>The home page switched its current interview: follow it.</summary>
    public void FollowCurrentInterview()
    {
        _selectedLink = null;
        RefreshLinkOptions();
    }

    private void RefreshTexts()
    {
        foreach (var name in new[] { nameof(TipText), nameof(ModeLabel), nameof(FooterText), nameof(Placeholder), nameof(SendText), nameof(NewChatTip), nameof(ExpandTip), nameof(CloseTip), nameof(LinkLabel) })
            OnPropertyChanged(name);
        RefreshLinkOptions();
    }

    public void RefreshMode() => OnPropertyChanged(nameof(ModeLabel));

    private void Center_PropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        switch (e.PropertyName)
        {
            case nameof(JomiCenter.Agent):
                RefreshTexts();   // newer help downloaded: texts may have changed
                break;
            case nameof(JomiCenter.IsHidden):
                if (_center.IsHidden) Close();
                OnPropertyChanged(nameof(IsHidden));
                break;
            case nameof(JomiCenter.UnreadErrorCode):
            case nameof(JomiCenter.FeedbackUpdate):
                OnPropertyChanged(nameof(HasBadge));
                OnPropertyChanged(nameof(TipText));
                // Already chatting: explain right away instead of waiting for the next open.
                if (IsOpen && _center.UnreadErrorCode is not null) Open();
                RaiseMood();
                break;
        }
    }

    private void RaiseMood()
    {
        OnPropertyChanged(nameof(Mood));
        OnPropertyChanged(nameof(SpriteSource));
    }

    // Position: which edge and how far down (0 = top, 1 = bottom), restored proportionally on resize.
    public bool SpriteOnRight => _store.Data.Preferences.JomiSide != "left";
    public double SpriteRatio => _store.Data.Preferences.JomiVerticalRatio;

    public void SavePosition(bool right, double ratio)
    {
        _store.Data.Preferences.JomiSide = right ? "right" : "left";
        _store.Data.Preferences.JomiVerticalRatio = Math.Round(ratio, 4);
        _store.ScheduleSave();
    }
}

public sealed class JomiMessageViewModel
{
    public JomiMessageViewModel(JomiMessage model, JomiViewModel owner)
    {
        Model = model;
        var chinese = LocalizationManager.Instance.IsChinese;
        var agent = JomiCenter.Current.Agent;
        Actions = model.Actions.Select(action => new JomiButtonViewModel(agent.ActionLabel(action, chinese), () => owner.RunAction(action, this))).ToList();
        Suggestions = model.Suggestions.Select(item => new JomiButtonViewModel(item.Label, () =>
        {
            if (item.ArticleId is { } id) owner.ShowArticle(id, item.Label);
            else if (item.Query is { } query) _ = owner.SendAsync(query);
        })).ToList();
        Card = model.Card is null ? null : new JomiCardViewModel(model.Card, owner);
    }

    public JomiMessage Model { get; }
    public bool IsUser => Model.IsUser;
    public string Text => Model.Text;
    public string? Source => Model.Source;
    public bool HasSource => !string.IsNullOrEmpty(Model.Source);
    public IReadOnlyList<JomiButtonViewModel> Actions { get; }
    public IReadOnlyList<JomiButtonViewModel> Suggestions { get; }
    public bool HasActions => Actions.Count > 0;
    public bool HasSuggestions => Suggestions.Count > 0;
    public JomiCardViewModel? Card { get; }
    public bool HasCard => Card is not null;
}

public sealed class JomiButtonViewModel(string label, Action run)
{
    public string Label { get; } = label;
    public ICommand Command { get; } = new RelayCommand(run);
}

/// <summary>Feedback draft or prepare confirmation. Editing is allowed only while it is a draft.</summary>
public sealed class JomiCardViewModel : ObservableObject
{
    private readonly JomiViewModel _owner;
    private string _hint = "";

    public JomiCardViewModel(JomiCard model, JomiViewModel owner)
    {
        Model = model;
        _owner = owner;
        SubmitCommand = new RelayCommand(() => _ = _owner.SubmitFeedbackAsync(this), () => IsDraft || State == JomiCardStates.Failed);
        CancelCommand = new RelayCommand(() => _owner.CancelCard(this), () => IsDraft || State == JomiCardStates.Failed);
        ConfirmCommand = new RelayCommand(() => _owner.ConfirmPrepare(this), () => IsDraft);
    }

    public JomiCard Model { get; }
    public ICommand SubmitCommand { get; }
    public ICommand CancelCommand { get; }
    public ICommand ConfirmCommand { get; }

    private static string T(string key, params object[] args) => JomiCenter.Current.Agent.T(key, LocalizationManager.Instance.IsChinese, args);

    public bool IsFeedback => Model.Kind == JomiCardKinds.Feedback;
    public bool IsPrepare => Model.Kind == JomiCardKinds.Prepare;
    public bool IsDraft => Model.State == JomiCardStates.Draft;
    public bool IsEditable => IsDraft || Model.State == JomiCardStates.Failed;
    public bool ShowButtons => IsEditable;

    public string State
    {
        get => Model.State;
        set
        {
            if (Model.State == value) return;
            Model.State = value;
            OnPropertyChanged();
            foreach (var name in new[] { nameof(IsDraft), nameof(IsEditable), nameof(ShowButtons), nameof(StatusText), nameof(HasStatus), nameof(SubmitText) })
                OnPropertyChanged(name);
            ((RelayCommand)SubmitCommand).NotifyCanExecuteChanged();
            ((RelayCommand)CancelCommand).NotifyCanExecuteChanged();
            ((RelayCommand)ConfirmCommand).NotifyCanExecuteChanged();
        }
    }

    public string Issue
    {
        get => Model.Issue;
        set
        {
            if (Model.Issue == value) return;
            Model.Issue = value.Length > 2000 ? value[..2000] : value;
            OnPropertyChanged();
            _owner.CardChanged();
        }
    }

    public bool IncludeLogs
    {
        get => Model.IncludeLogs;
        set
        {
            if (Model.IncludeLogs == value) return;
            Model.IncludeLogs = value;
            OnPropertyChanged();
            _owner.CardChanged();
        }
    }

    public string? ResultCode { get => Model.ResultCode; set => Model.ResultCode = value; }

    public string Hint { get => _hint; set { if (SetProperty(ref _hint, value)) OnPropertyChanged(nameof(HasHint)); } }
    public bool HasHint => _hint.Length > 0;

    public string Title => IsFeedback ? T("feedback.title") : T("prepare.title");
    public string Placeholder => T("feedback.placeholder");
    public string IncludeLogsText => T("feedback.includeLogs");
    public string PrivacyText => T("feedback.privacy");
    public string SubmitText => State == JomiCardStates.Sending ? T("feedback.sending") : T("feedback.send");
    public string CancelText => T("feedback.cancel");
    public string ConfirmText => T("prepare.ok");
    public string InterviewTitle => Model.InterviewTitle ?? "";

    public string StatusText => Model.State switch
    {
        JomiCardStates.Sending => T("feedback.sending"),
        JomiCardStates.Sent => "✅ " + (Model.ResultCode ?? ""),
        JomiCardStates.Done => "✅",
        JomiCardStates.Cancelled => "—",
        _ => "",
    };

    public bool HasStatus => StatusText.Length > 0;
}
