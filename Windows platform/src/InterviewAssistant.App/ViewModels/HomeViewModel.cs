using System.Net;
using System.Net.Http;
using System.Collections.ObjectModel;
using System.Text.RegularExpressions;
using System.Windows.Input;
using InterviewAssistant.Infrastructure;
using InterviewAssistant.Models;
using InterviewAssistant.Services;

namespace InterviewAssistant.ViewModels;

public sealed class HomeViewModel : PageViewModel
{
    private string _role = "";
    private string _jobDescription = "";
    private string _company = "";
    private string _companyWebsite = "";
    private string _companyNotes = "";
    private string _statusMessage = "Ready when you are.";
    private readonly AppDataStore _store;
    private HomeInterviewOption? _currentInterviewOption;

    public HomeViewModel() : base("Jomi", "")
    {
        _store = AppServices.Current.DataStore;
        var draft = _store.Data.Workspace;
        _role = draft.Role;
        _jobDescription = draft.JobDescription;
        _company = draft.CompanyName;
        _companyWebsite = draft.CompanyWebsite;
        _companyNotes = draft.CompanyNotes;
        _store.Changed += RefreshFromStore;
        _store.DataReset += ReloadWorkspace;
        LocalizationManager.Instance.LanguageChanged += RefreshKnowledgeSummary;
        StartInterviewCommand = new RelayCommand(StartInterview);
        MockInterviewCommand = new RelayCommand(() => MockInterviewOptionsRequested?.Invoke());
        ParseWebsiteCommand = new AsyncRelayCommand(ParseWebsiteAsync, () => !IsParsingWebsite);
        ChooseKnowledgeCommand = new RelayCommand(() => KnowledgeSelectionRequested?.Invoke());
        NewInterviewCommand = new RelayCommand(() => NewInterviewRequested?.Invoke());
        RefreshFromStore();
        ReloadWorkspace();
    }

    public string Role
    {
        get => _role;
        set
        {
            if (!SetProperty(ref _role, value)) return;
            if (CurrentInterview is { } interview) { interview.Role = value; interview.UpdatedAt = DateTimeOffset.Now; }
            else _store.Data.Workspace.Role = value;
            _store.ScheduleSave();
        }
    }

    public string JobDescription
    {
        get => _jobDescription;
        set
        {
            if (!SetProperty(ref _jobDescription, value)) return;
            if (CurrentInterview is { } interview) { interview.JobDescription = value; interview.UpdatedAt = DateTimeOffset.Now; }
            else _store.Data.Workspace.JobDescription = value;
            _store.ScheduleSave();
        }
    }

    public string Company
    {
        get => _company;
        set
        {
            if (!SetProperty(ref _company, value)) return;
            if (CurrentInterview is { } interview) { interview.Company = value; interview.UpdatedAt = DateTimeOffset.Now; }
            else _store.Data.Workspace.CompanyName = value;
            _store.ScheduleSave();
        }
    }

    public string CompanyWebsite
    {
        get => _companyWebsite;
        set
        {
            if (!SetProperty(ref _companyWebsite, value)) return;
            _store.Data.Workspace.CompanyWebsite = value;
            _store.ScheduleSave();
        }
    }

    public string CompanyNotes
    {
        get => _companyNotes;
        set
        {
            if (!SetProperty(ref _companyNotes, value)) return;
            if (CurrentInterview is { } interview) { interview.CompanyInfo = value; interview.UpdatedAt = DateTimeOffset.Now; }
            else _store.Data.Workspace.CompanyNotes = value;
            _store.ScheduleSave();
        }
    }

    private ScheduledInterviewModel? CurrentInterview => _store.Data.Preferences.CurrentScheduledInterviewId is { } id
        ? _store.Data.ScheduledInterviews.FirstOrDefault(x => x.Id == id) : null;
    private IReadOnlyCollection<Guid> ActiveKnowledgeIds => CurrentInterview is { } interview
        ? interview.KnowledgeBaseIds
        : _store.Data.Workspace.ActiveKnowledgeBaseIds;
    public int ActiveKnowledgeBaseCount => ActiveKnowledgeIds.Count;
    public Guid? PreferredKnowledgeBaseId => _store.Data.KnowledgeBases
        .FirstOrDefault(item => ActiveKnowledgeIds.Contains(item.Id))?.Id;
    public string KnowledgeCountText => LocalizationManager.Instance.IsChinese
        ? $"{ActiveKnowledgeBaseCount} 个知识库"
        : $"{ActiveKnowledgeBaseCount} {(ActiveKnowledgeBaseCount == 1 ? "knowledge base" : "knowledge bases")}";
    private List<KnowledgeBaseModel> ActiveKnowledgeBases => _store.Data.KnowledgeBases
        .Where(item => ActiveKnowledgeIds.Contains(item.Id)).ToList();
    // Same wording as the macOS home screen: no selection → "Choose Knowledge", one → its name,
    // several → the count; the subtitle counts the enabled sources.
    public string KnowledgePickerTitle => ActiveKnowledgeBases switch
    {
        [] => LocalizationManager.Text("Choose Knowledge"),
        [var single] => single.Name,
        _ => KnowledgeCountText
    };
    public string KnowledgePickerSubtitle
    {
        get
        {
            var bases = ActiveKnowledgeBases;
            if (bases.Count == 0) return LocalizationManager.Text("No knowledge selected");
            var sources = bases.Sum(item => item.Entries.Count(entry => entry.IsEnabled));
            return LocalizationManager.Instance.IsChinese ? $"{sources} 个来源" : $"{sources} {(sources == 1 ? "source" : "sources")}";
        }
    }
    public string KnowledgeActionText => LocalizationManager.Text(ActiveKnowledgeBaseCount == 0 ? "Choose Knowledge" : "Manage Knowledge");

    public string StatusMessage
    {
        get => _statusMessage;
        private set => SetProperty(ref _statusMessage, value);
    }

    public ICommand StartInterviewCommand { get; }
    public ICommand MockInterviewCommand { get; }
    public ICommand ParseWebsiteCommand { get; }
    public ICommand ChooseKnowledgeCommand { get; }
    public ICommand NewInterviewCommand { get; }
    public event Action<InterviewSessionModel>? InterviewStarted;
    public event Action<MockInterviewLaunchConfig>? MockInterviewRequested;
    public event Action? MockInterviewOptionsRequested;
    public event Action? KnowledgeSelectionRequested;
    public event Action? NewInterviewRequested;
    public ObservableCollection<HomeInterviewOption> InterviewOptions { get; } = [];
    public ObservableCollection<HomeKnowledgeChoiceViewModel> KnowledgeChoices { get; } = [];
    public HomeInterviewOption? CurrentInterviewOption
    {
        get => _currentInterviewOption;
        set
        {
            if (!SetProperty(ref _currentInterviewOption, value) || value is null) return;
            _store.Data.Preferences.CurrentScheduledInterviewId = value.Id;
            _store.ScheduleSave();
            ReloadWorkspace();
        }
    }
    public string AutoSaveText => CurrentInterview is null ? "" : LocalizationManager.Text("Changes save automatically to this interview");

    private void RefreshKnowledgeSummary()
    {
        OnPropertyChanged(nameof(ActiveKnowledgeBaseCount));
        OnPropertyChanged(nameof(KnowledgeCountText));
        OnPropertyChanged(nameof(KnowledgePickerTitle));
        OnPropertyChanged(nameof(KnowledgePickerSubtitle));
        OnPropertyChanged(nameof(KnowledgeActionText));
        LoadKnowledgeChoices();
    }

    private void RefreshFromStore()
    {
        RefreshInterviewOptions();
        RefreshKnowledgeSummary();
    }

    private void RefreshInterviewOptions()
    {
        var selected = _store.Data.Preferences.CurrentScheduledInterviewId;
        InterviewOptions.Clear();
        InterviewOptions.Add(new(null, LocalizationManager.Text("No Interview (Free Draft)")));
        foreach (var item in _store.Data.ScheduledInterviews.Where(x => x.StartAt >= DateTimeOffset.Now && x.Status == ScheduledInterviewStatus.Pending).OrderBy(x => x.StartAt))
            InterviewOptions.Add(new(item.Id, $"{item.Company} · {item.Role} · {item.Round}"));
        _currentInterviewOption = InterviewOptions.FirstOrDefault(x => x.Id == selected) ?? InterviewOptions[0];
        OnPropertyChanged(nameof(CurrentInterviewOption));
        OnPropertyChanged(nameof(AutoSaveText));
    }

    private void LoadKnowledgeChoices()
    {
        KnowledgeChoices.Clear();
        var selected = ActiveKnowledgeIds.ToHashSet();
        foreach (var item in _store.Data.KnowledgeBases)
            KnowledgeChoices.Add(new(item.Id, item.Name, selected.Contains(item.Id), ToggleKnowledge));
    }

    private void ToggleKnowledge(Guid id, bool enabled)
    {
        if (CurrentInterview is { } interview)
        {
            if (enabled && !interview.KnowledgeBaseIds.Contains(id)) interview.KnowledgeBaseIds.Add(id);
            if (!enabled) interview.KnowledgeBaseIds.Remove(id);
            interview.UpdatedAt = DateTimeOffset.Now;
        }
        else
        {
            if (enabled) _store.Data.Workspace.ActiveKnowledgeBaseIds.Add(id);
            else _store.Data.Workspace.ActiveKnowledgeBaseIds.Remove(id);
        }
        _store.ScheduleSave();
    }

    private void ReloadWorkspace()
    {
        var draft = _store.Data.Workspace;
        var interview = CurrentInterview;
        _role = interview?.Role ?? draft.Role;
        _jobDescription = interview?.JobDescription ?? draft.JobDescription;
        _company = interview?.Company ?? draft.CompanyName;
        _companyWebsite = draft.CompanyWebsite;
        _companyNotes = interview?.CompanyInfo ?? draft.CompanyNotes;
        OnPropertyChanged(nameof(Role));
        OnPropertyChanged(nameof(JobDescription));
        OnPropertyChanged(nameof(Company));
        OnPropertyChanged(nameof(CompanyWebsite));
        OnPropertyChanged(nameof(CompanyNotes));
        RefreshKnowledgeSummary();
        OnPropertyChanged(nameof(AutoSaveText));
    }

    public void PrepareMockInterview(int questionCount)
    {
        MockInterviewRequested?.Invoke(new MockInterviewLaunchConfig(
            string.IsNullOrWhiteSpace(Role)
                ? (LocalizationManager.Instance.IsChinese ? "通用面试" : "General Interview")
                : Role.Trim(),
            JobDescription.Trim(),
            ActiveKnowledgeIds.ToArray(),
            _store.Data.Preferences.InterviewerLanguage,
            Math.Clamp(questionCount, 3, 10),
            CurrentInterview?.Id));
    }

    private bool _isParsingWebsite;

    public bool IsParsingWebsite
    {
        get => _isParsingWebsite;
        private set { if (SetProperty(ref _isParsingWebsite, value)) CommandManager.InvalidateRequerySuggested(); }
    }

    /// <summary>Same flow as the macOS SetupView.parseCompanyWebsite(): AI research summary appended to the notes.</summary>
    private async Task ParseWebsiteAsync()
    {
        var input = CompanyWebsite.Trim();
        if (input.Length == 0 || IsParsingWebsite)
        {
            if (input.Length == 0) StatusMessage = LocalizationManager.Text("Enter a valid company website first.");
            return;
        }
        IsParsingWebsite = true;
        StatusMessage = LocalizationManager.Text("Parsing the company website and generating a research summary...");
        try
        {
            var summary = await WebsiteResearchService.ResearchCompanyAsync(
                input,
                CurrentAIConfig(),
                InterviewPromptBuilder.AnswerLanguageCode(_store.Data.Preferences));
            var block = $"{LocalizationManager.Text("Website research summary (please review manually):")}\n{summary}";
            var existing = CompanyNotes.Trim();
            CompanyNotes = existing.Length == 0 ? block : $"{existing}\n\n{block}";
            StatusMessage = LocalizationManager.Text("Company research summary generated. Please review it quickly before the interview.");
        }
        catch (Exception exception)
        {
            StatusMessage = string.Format(LocalizationManager.Text("Parsing failed: {0}. You can fill in the company notes manually."), exception.Message.TrimEnd('.', '。'));
        }
        finally
        {
            IsParsingWebsite = false;
        }
    }

    private AIConfig CurrentAIConfig()
    {
        if (!Enum.TryParse<AIProvider>(_store.Data.Preferences.Provider, true, out var provider)) provider = AIProvider.DeepSeek;
        var settings = _store.GetProviderSettings(provider);
        var key = AppServices.Current.Credentials.Read(provider.ToString().ToLowerInvariant());
        return new AIConfig(provider, settings.ApiUrl, key, settings.Model);
    }

    private void StartInterview()
    {
        var session = _store.CreateFormalSession();
        StatusMessage = string.IsNullOrWhiteSpace(Role)
            ? LocalizationManager.Text("Interview workspace is ready.")
            : string.Format(LocalizationManager.Text("Interview workspace for {0} is ready."), Role.Trim());
        InterviewStarted?.Invoke(session);
    }

    public void SetCurrentInterview(ScheduledInterviewModel interview)
    {
        _store.Data.Preferences.CurrentScheduledInterviewId = interview.Id;
        _store.ScheduleSave();
        RefreshInterviewOptions();
        ReloadWorkspace();
        StatusMessage = string.Format(LocalizationManager.Text("Loaded “{0} · {1}”. Good luck!"), interview.Company, interview.Round);
    }
}

public sealed record HomeInterviewOption(Guid? Id, string Title);

public sealed class HomeKnowledgeChoiceViewModel : ObservableObject
{
    private readonly Action<Guid, bool> _changed;
    private bool _isSelected;
    public HomeKnowledgeChoiceViewModel(Guid id, string name, bool selected, Action<Guid, bool> changed)
    { Id = id; Name = name; _isSelected = selected; _changed = changed; }
    public Guid Id { get; }
    public string Name { get; }
    public bool IsSelected { get => _isSelected; set { if (SetProperty(ref _isSelected, value)) _changed(Id, value); } }
}
