using System.Collections.ObjectModel;
using System.Windows.Input;
using InterviewAssistant.Infrastructure;
using InterviewAssistant.Models;
using InterviewAssistant.Services;

namespace InterviewAssistant.ViewModels;

public sealed class MainViewModel : ObservableObject
{
    private NavigationItemViewModel? _selectedItem;
    private PageViewModel? _currentPage;
    private bool _isSidebarCollapsed;
    private readonly HistoryViewModel _history;
    private readonly HomeViewModel _home;
    private readonly ScheduleViewModel _schedule;
    private readonly KnowledgeViewModel _knowledge;
    private readonly SettingsViewModel _settings;

    public MainViewModel()
    {
        var home = new HomeViewModel();
        _home = home;
        var history = new HistoryViewModel();
        _history = history;
        var knowledge = new KnowledgeViewModel();
        _knowledge = knowledge;
        var settings = new SettingsViewModel();
        _settings = settings;
        var schedule = new ScheduleViewModel();
        _schedule = schedule;
        Jomi = new JomiViewModel { PrepareInterview = PrepareInterview, ApplyAppSetting = ApplyJomiSetting };
        home.InterviewStarted += session =>
        {
            history.Refresh();
            InterviewStarted?.Invoke(session);
        };
        home.MockInterviewRequested += config => MockInterviewRequested?.Invoke(config);
        home.MockInterviewOptionsRequested += () => MockInterviewOptionsRequested?.Invoke();
        NavigationItems =
        [
            new("Interview", "sparkles", home),
            new("Interview Schedule", "clock", schedule),
            new("Director Mode", "director", new DirectorViewModel()),
            new("Knowledge Base", "library", knowledge),
            new("History", "clock", history),
            new("Settings", "settings", settings)
        ];
        schedule.Prepared += interview =>
        {
            home.SetCurrentInterview(interview);
            SelectedItem = NavigationItems[0];
            Jomi.FollowCurrentInterview();
        };
        home.NewInterviewRequested += () => SelectedItem = NavigationItems.First(item => ReferenceEquals(item.Page, schedule));

        home.KnowledgeSelectionRequested += () =>
        {
            SelectedItem = NavigationItems.First(item => ReferenceEquals(item.Page, knowledge));
            knowledge.FocusKnowledgeBase(home.PreferredKnowledgeBaseId);
        };
        LocalizationManager.Instance.LanguageChanged += () =>
        {
            foreach (var item in NavigationItems) item.RefreshLanguage();
        };
        AppServices.Current.DataStore.Changed += RefreshScheduleSummary;

        NavigateCommand = new RelayCommand<NavigationItemViewModel>(Navigate);
        ToggleSidebarCommand = new RelayCommand(() => IsSidebarCollapsed = !IsSidebarCollapsed);
        SelectedItem = NavigationItems[0];
        RefreshScheduleSummary();
    }

    public ObservableCollection<NavigationItemViewModel> NavigationItems { get; }
    /// <summary>The floating Jomi sprite and chat panel.</summary>
    public JomiViewModel Jomi { get; }
    public ICommand NavigateCommand { get; }
    public ICommand ToggleSidebarCommand { get; }
    public event Action<InterviewSessionModel>? InterviewStarted;
    public event Action<MockInterviewLaunchConfig>? MockInterviewRequested;
    public event Action? MockInterviewOptionsRequested;
    public void StartMockInterview(int questionCount) => _home.PrepareMockInterview(questionCount);
    public void RefreshHistory() => _history.Refresh();

    public NavigationItemViewModel? SelectedItem
    {
        get => _selectedItem;
        private set
        {
            if (!SetProperty(ref _selectedItem, value)) return;
            CurrentPage = value?.Page;
            foreach (var item in NavigationItems)
            {
                item.IsSelected = ReferenceEquals(item, value);
            }
        }
    }

    public PageViewModel? CurrentPage
    {
        get => _currentPage;
        private set => SetProperty(ref _currentPage, value);
    }

    public bool IsSidebarCollapsed
    {
        get => _isSidebarCollapsed;
        set
        {
            if (SetProperty(ref _isSidebarCollapsed, value))
            {
                OnPropertyChanged(nameof(SidebarWidth));
                OnPropertyChanged(nameof(BrandVisibility));
                OnPropertyChanged(nameof(NextInterviewVisibility));
            }
        }
    }

    public double SidebarWidth => IsSidebarCollapsed ? 76 : 280;
    public System.Windows.Visibility BrandVisibility => IsSidebarCollapsed
        ? System.Windows.Visibility.Collapsed
        : System.Windows.Visibility.Visible;
    public string NextInterviewTitle => NextInterview is { } item ? $"{item.Company} · {item.Role}" : "";
    public string NextInterviewTime => NextInterview is { } item ? item.StartAt.ToLocalTime().ToString("g") : "";
    public string NextInterviewCountdown => NextInterview is { } item ? ScheduleCountdownText(item) : "";
    public System.Windows.Visibility NextInterviewVisibility => !IsSidebarCollapsed && NextInterview is not null ? System.Windows.Visibility.Visible : System.Windows.Visibility.Collapsed;
    private ScheduledInterviewModel? NextInterview => AppServices.Current.DataStore.Data.ScheduledInterviews
        .Where(x => x.StartAt >= DateTimeOffset.Now && x.Status == ScheduledInterviewStatus.Pending).OrderBy(x => x.StartAt).FirstOrDefault();

    private void RefreshScheduleSummary()
    {
        var count = AppServices.Current.DataStore.Data.ScheduledInterviews.Count(x => x.StartAt >= DateTimeOffset.Now && x.Status == ScheduledInterviewStatus.Pending);
        var item = NavigationItems.FirstOrDefault(x => ReferenceEquals(x.Page, _schedule));
        if (item is not null) item.BadgeText = count == 0 ? "" : count.ToString();
        OnPropertyChanged(nameof(NextInterviewTitle)); OnPropertyChanged(nameof(NextInterviewTime)); OnPropertyChanged(nameof(NextInterviewCountdown)); OnPropertyChanged(nameof(NextInterviewVisibility));
    }

    private static string ScheduleCountdownText(ScheduledInterviewModel item)
    {
        var value = ScheduleLogic.Countdown(item.StartAt, item.DurationMinutes, DateTimeOffset.Now);
        return value.Kind switch
        {
            ScheduleCountdownKind.Days => string.Format(LocalizationManager.Text("in {0} days"), value.Value),
            ScheduleCountdownKind.Hours => string.Format(LocalizationManager.Text("in {0} hours"), value.Value),
            ScheduleCountdownKind.Minutes => string.Format(LocalizationManager.Text("in {0} minutes"), value.Value),
            ScheduleCountdownKind.Started => LocalizationManager.Text("In progress"),
            _ => LocalizationManager.Text("Ended")
        };
    }

    public void OpenSchedule() => SelectedItem = NavigationItems.First(item => ReferenceEquals(item.Page, _schedule));

    /// <summary>Jomi "open_page:…" / "open_settings:…" actions. Returns false for actions the window must handle.</summary>
    public bool OpenJomiTarget(string action)
    {
        var parts = action.Split(':', 2);
        var target = parts.Length > 1 ? parts[1] : "";
        switch (parts[0])
        {
            case "open_page":
                PageViewModel? page = target switch
                {
                    "interview" => _home,
                    "schedule" => _schedule,
                    "knowledge" => _knowledge,
                    "history" => _history,
                    _ => null,
                };
                if (page is null) return false;
                SelectedItem = NavigationItems.First(item => ReferenceEquals(item.Page, page));
                return true;
            case "open_settings":
                _settings.RequestSection(target);
                SelectedItem = NavigationItems.First(item => ReferenceEquals(item.Page, _settings));
                return true;
            case "open_kb" when Guid.TryParse(target, out var kbId):
                SelectedItem = NavigationItems.First(item => ReferenceEquals(item.Page, _knowledge));
                _knowledge.FocusKnowledgeBase(kbId);
                return true;
            case "open_interview" when Guid.TryParse(target, out var interviewId):
                SelectedItem = NavigationItems.First(item => ReferenceEquals(item.Page, _schedule));
                _schedule.ShowInterview(interviewId);
                return true;
            case "check_updates":
                _settings.RequestSection("about");
                SelectedItem = NavigationItems.First(item => ReferenceEquals(item.Page, _settings));
                return true;
            default:
                return false;
        }
    }

    /// <summary>A setting the user confirmed in Jomi. Goes through the Settings page so its controls stay in sync.</summary>
    private bool ApplyJomiSetting(string key, string value)
    {
        switch (key)
        {
            case "capture":
                _settings.HidePrompterFromCapture = value == "on";
                return true;
            case "dock":
                _settings.HideTaskbarIconDuringInterview = value == "on";
                return true;
            case "theme":
                _settings.Theme = value == "light" ? "Light" : "Dark";
                return true;
            case "language":
                _settings.Language = value == "zh" ? "简体中文" : "English";
                return true;
            default:
                return false;
        }
    }

        private void PrepareInterview(Guid id)
    {
        var interview = AppServices.Current.DataStore.Data.ScheduledInterviews.FirstOrDefault(item => item.Id == id);
        if (interview is null) return;
        _home.SetCurrentInterview(interview);
        SelectedItem = NavigationItems[0];
    }

    private void Navigate(NavigationItemViewModel item) => SelectedItem = item;

    public void NavigateTo(string? title)
    {
        var item = NavigationItems.FirstOrDefault(candidate =>
            string.Equals(candidate.Title, title, StringComparison.OrdinalIgnoreCase) ||
            string.Equals(candidate.Key, title, StringComparison.OrdinalIgnoreCase));
        if (item is not null) SelectedItem = item;
    }
}

public sealed class NavigationItemViewModel(string title, string icon, PageViewModel page) : ObservableObject
{
    private bool _isSelected;
    private string _badgeText = "";

    public string Key { get; } = title;
    public string Title => LocalizationManager.Text(Key);
    public string Icon { get; } = icon;
    public PageViewModel Page { get; } = page;
    public string BadgeText { get => _badgeText; set => SetProperty(ref _badgeText, value); }

    public bool IsSelected
    {
        get => _isSelected;
        set => SetProperty(ref _isSelected, value);
    }

    public void RefreshLanguage() => OnPropertyChanged(nameof(Title));
}
