using System.Collections.ObjectModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Input;
using System.Windows.Threading;
using InterviewAssistant.Infrastructure;
using InterviewAssistant.Models;
using InterviewAssistant.Services;
using InterviewAssistant.Windows;
using Microsoft.Win32;

namespace InterviewAssistant.ViewModels;

public sealed class ScheduleViewModel : PageViewModel
{
    private readonly AppDataStore _store = AppServices.Current.DataStore;
    private readonly DispatcherTimer _timer = new() { Interval = TimeSpan.FromMinutes(1) };
    private string _filter = "upcoming";
    private bool _isEditorOpen;
    private Guid? _editingId;
    private string _company = "";
    private string _role = "";
    private string _round = "";
    private ScheduledInterviewStatus _status;
    private DateTime _date = DateTime.Today.AddDays(1);
    private string _time = "09:00";
    private int _durationMinutes = 60;
    private ScheduledInterviewMode _mode;
    private string _location = "";
    private string _jobDescription = "";
    private string _companyInfo = "";
    private string _notes = "";

    public ScheduleViewModel() : base("Interview Schedule", "Keep every interview, preparation note, and follow-up in one place.")
    {
        NewCommand = new RelayCommand(OpenNew);
        SaveCommand = new RelayCommand(Save, () => !string.IsNullOrWhiteSpace(Company) && !string.IsNullOrWhiteSpace(Role));
        CancelCommand = new RelayCommand(() => IsEditorOpen = false);
        EditCommand = new RelayCommand<ScheduleItemViewModel>(item => OpenEdit(item.Model));
        PrepareCommand = new RelayCommand<ScheduleItemViewModel>(Prepare);
        CopyCommand = new RelayCommand<ScheduleItemViewModel>(Copy);
        DeleteCommand = new RelayCommand<ScheduleItemViewModel>(Delete);
        ExportCommand = new RelayCommand<ScheduleItemViewModel>(Export);
        JoinCommand = new RelayCommand<ScheduleItemViewModel>(Join);
        FilterCommand = new RelayCommand<string>(value => { _filter = value; Refresh(); });
        _store.Changed += Refresh;
        LocalizationManager.Instance.LanguageChanged += Refresh;
        _timer.Tick += (_, _) => Refresh();
        _timer.Start();
        Refresh();
    }

    public ObservableCollection<ScheduleGroupViewModel> Groups { get; } = [];
    public ObservableCollection<KnowledgeChoiceViewModel> KnowledgeChoices { get; } = [];
    public IReadOnlyList<int> Durations { get; } = [30, 45, 60, 90, 120];
    public IReadOnlyList<ScheduleOption<ScheduledInterviewStatus>> StatusOptions => Enum.GetValues<ScheduledInterviewStatus>()
        .Select(x => new ScheduleOption<ScheduledInterviewStatus>(x, LocalizationManager.Text(x.ToString()))).ToList();
    public IReadOnlyList<ScheduleOption<ScheduledInterviewMode>> ModeOptions => Enum.GetValues<ScheduledInterviewMode>()
        .Select(x => new ScheduleOption<ScheduledInterviewMode>(x, LocalizationManager.Text(x.ToString()))).ToList();
    public event Action<ScheduledInterviewModel>? Prepared;

    public ICommand NewCommand { get; }
    public RelayCommand SaveCommand { get; }
    public ICommand CancelCommand { get; }
    public ICommand EditCommand { get; }
    public ICommand PrepareCommand { get; }
    public ICommand CopyCommand { get; }
    public ICommand DeleteCommand { get; }
    public ICommand ExportCommand { get; }
    public ICommand JoinCommand { get; }
    public ICommand FilterCommand { get; }

    public bool IsEditorOpen { get => _isEditorOpen; set { if (SetProperty(ref _isEditorOpen, value)) OnPropertyChanged(nameof(EditorVisibility)); } }
    public Visibility EditorVisibility => IsEditorOpen ? Visibility.Visible : Visibility.Collapsed;
    public string EditorTitle => LocalizationManager.Text(_editingId is null ? "New Interview" : "Edit Interview");
    public string Company { get => _company; set { if (SetProperty(ref _company, value)) SaveCommand.NotifyCanExecuteChanged(); } }
    public string Role { get => _role; set { if (SetProperty(ref _role, value)) SaveCommand.NotifyCanExecuteChanged(); } }
    public string Round { get => _round; set => SetProperty(ref _round, value); }
    public ScheduledInterviewStatus Status { get => _status; set => SetProperty(ref _status, value); }
    public DateTime Date { get => _date; set { if (SetProperty(ref _date, value)) OnPropertyChanged(nameof(WarningText)); } }
    public string Time { get => _time; set { if (SetProperty(ref _time, value)) OnPropertyChanged(nameof(WarningText)); } }
    public int DurationMinutes { get => _durationMinutes; set => SetProperty(ref _durationMinutes, value); }
    public ScheduledInterviewMode Mode { get => _mode; set => SetProperty(ref _mode, value); }
    public string Location { get => _location; set => SetProperty(ref _location, value); }
    public string JobDescription { get => _jobDescription; set => SetProperty(ref _jobDescription, value); }
    public string CompanyInfo { get => _companyInfo; set => SetProperty(ref _companyInfo, value); }
    public string Notes { get => _notes; set => SetProperty(ref _notes, value); }
    public string UpcomingCountText => string.Format(LocalizationManager.Text("{0} upcoming"), _store.Data.ScheduledInterviews.Count(x => x.StartAt >= DateTimeOffset.Now && x.Status == ScheduledInterviewStatus.Pending));
    public string EmptyText => LocalizationManager.Text("Your interview schedule is empty.");
    public Visibility EmptyVisibility => Groups.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
    public string WarningText
    {
        get
        {
            if (!TryStart(out var start)) return LocalizationManager.Text("Enter time as HH:mm.");
            var warnings = new List<string>();
            if (_editingId is null && start < DateTimeOffset.Now) warnings.Add(LocalizationManager.Text("This time has already passed. Save anyway?"));
            if (ScheduleLogic.HasConflict(start, _editingId, _store.Data.ScheduledInterviews)) warnings.Add(LocalizationManager.Text("Another interview starts within 2 hours. You can still save this one."));
            return string.Join("  ", warnings);
        }
    }

    public void Refresh()
    {
        var now = DateTimeOffset.Now;
        IEnumerable<ScheduledInterviewModel> source = _store.Data.ScheduledInterviews;
        source = _filter switch
        {
            "upcoming" => source.Where(x => x.StartAt >= now && x.Status == ScheduledInterviewStatus.Pending),
            "past" => source.Where(x => x.StartAt < now || x.Status != ScheduledInterviewStatus.Pending).OrderByDescending(x => x.StartAt),
            _ => source.OrderBy(x => x.StartAt)
        };
        Groups.Clear();
        foreach (var group in source.GroupBy(x => ScheduleLogic.Group(x.StartAt, now)).OrderBy(x => x.Key))
            Groups.Add(new ScheduleGroupViewModel(GroupTitle(group.Key), group.Select(x => new ScheduleItemViewModel(x, _store)).ToList()));
        OnPropertyChanged(nameof(UpcomingCountText));
        OnPropertyChanged(nameof(EmptyVisibility));
    }

    private void OpenNew()
    {
        _editingId = null; Company = Role = Location = JobDescription = CompanyInfo = Notes = "";
        Round = LocalizationManager.Text("First Round"); Status = ScheduledInterviewStatus.Pending;
        Date = DateTime.Today.AddDays(1); Time = "09:00"; DurationMinutes = 60; Mode = ScheduledInterviewMode.Online;
        LoadKnowledgeChoices([]); OnPropertyChanged(nameof(EditorTitle)); OnPropertyChanged(nameof(WarningText)); IsEditorOpen = true;
    }

    /// <summary>Opens one interview in the editor (Jomi: "帮我看看百度的面试").</summary>
    public void ShowInterview(Guid id)
    {
        if (_store.Data.ScheduledInterviews.FirstOrDefault(item => item.Id == id) is { } value) OpenEdit(value);
    }

    private void OpenEdit(ScheduledInterviewModel value)
    {
        _editingId = value.Id; Company = value.Company; Role = value.Role; Round = value.Round; Status = value.Status;
        Date = value.StartAt.LocalDateTime.Date; Time = value.StartAt.LocalDateTime.ToString("HH:mm"); DurationMinutes = value.DurationMinutes;
        Mode = value.Mode; Location = value.Location; JobDescription = value.JobDescription; CompanyInfo = value.CompanyInfo; Notes = value.Notes;
        LoadKnowledgeChoices(value.KnowledgeBaseIds); OnPropertyChanged(nameof(EditorTitle)); OnPropertyChanged(nameof(WarningText)); IsEditorOpen = true;
    }

    private void LoadKnowledgeChoices(IEnumerable<Guid> selected)
    {
        var ids = selected.ToHashSet(); KnowledgeChoices.Clear();
        foreach (var item in _store.Data.KnowledgeBases) KnowledgeChoices.Add(new(item.Id, item.Name, ids.Contains(item.Id)));
    }

    private void Save()
    {
        if (!TryStart(out var start))
        {
            AppDialog.Show(null, LocalizationManager.Text("Check the Time"), LocalizationManager.Text("Enter time as HH:mm."), DialogTone.Warning);
            return;
        }
        if (_editingId is null && start < DateTimeOffset.Now && !AppDialog.Show(null, LocalizationManager.Text("Time Has Passed"),
                LocalizationManager.Text("This time has already passed. Save anyway?"), DialogTone.Warning,
                LocalizationManager.Text("Save Anyway"), LocalizationManager.Text("Cancel"))) return;
        var value = _editingId is { } id ? _store.Data.ScheduledInterviews.First(x => x.Id == id) : new ScheduledInterviewModel();
        value.Company = Company.Trim(); value.Role = Role.Trim(); value.Round = Round.Trim(); value.Status = Status; value.StartAt = start;
        value.DurationMinutes = DurationMinutes; value.Mode = Mode; value.Location = Location.Trim(); value.JobDescription = JobDescription;
        value.CompanyInfo = CompanyInfo; value.Notes = Notes; value.KnowledgeBaseIds = KnowledgeChoices.Where(x => x.IsSelected).Select(x => x.Id).ToList(); value.UpdatedAt = DateTimeOffset.Now;
        if (_editingId is null) _store.Data.ScheduledInterviews.Add(value);
        _store.ScheduleSave(); IsEditorOpen = false; Refresh();
    }

    private void Prepare(ScheduleItemViewModel item)
    {
        _store.Data.Preferences.CurrentScheduledInterviewId = item.Model.Id; _store.ScheduleSave(); Prepared?.Invoke(item.Model);
    }

    private void Copy(ScheduleItemViewModel item)
    {
        var copy = ScheduleLogic.DuplicateForNextRound(item.Model, DateTimeOffset.Now); _store.Data.ScheduledInterviews.Add(copy); _store.ScheduleSave(); OpenEdit(copy);
    }

    private void Delete(ScheduleItemViewModel item)
    {
        if (!AppDialog.Show(null, LocalizationManager.Text("Delete Schedule"), LocalizationManager.Text("This removes the schedule item but keeps its interview history."),
                DialogTone.Danger, LocalizationManager.Text("Delete"), LocalizationManager.Text("Cancel"), destructive: true)) return;
        foreach (var session in _store.Data.Sessions.Where(x => x.ScheduledInterviewId == item.Model.Id)) session.ScheduledInterviewId = null;
        if (_store.Data.Preferences.CurrentScheduledInterviewId == item.Model.Id) _store.Data.Preferences.CurrentScheduledInterviewId = null;
        _store.Data.ScheduledInterviews.Remove(item.Model); _store.ScheduleSave(); Refresh();
    }

    private void Export(ScheduleItemViewModel item)
    {
        var dialog = new SaveFileDialog { Filter = "iCalendar (*.ics)|*.ics", FileName = $"{item.Model.Company}-{item.Model.Round}.ics" };
        if (dialog.ShowDialog() != true) return;
        var names = _store.Data.KnowledgeBases.Where(x => item.Model.KnowledgeBaseIds.Contains(x.Id)).Select(x => x.Name);
        File.WriteAllBytes(dialog.FileName, ICalendarExporter.CreateBytes(item.Model, names));
        Process.Start(new ProcessStartInfo(dialog.FileName) { UseShellExecute = true });
    }

    private static void Join(ScheduleItemViewModel item)
    {
        if (Uri.TryCreate(item.Model.Location, UriKind.Absolute, out var uri)) Process.Start(new ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true });
    }

    private bool TryStart(out DateTimeOffset start)
    {
        if (TimeSpan.TryParseExact(Time.Trim(), ["h\\:mm", "hh\\:mm"], CultureInfo.InvariantCulture, TimeSpanStyles.None, out var time))
        { start = new DateTimeOffset(Date.Date.Add(time), TimeZoneInfo.Local.GetUtcOffset(Date.Date.Add(time))); return true; }
        start = default; return false;
    }

    private static string GroupTitle(ScheduleGroup group) => LocalizationManager.Text(group switch
    { ScheduleGroup.Today => "Today", ScheduleGroup.Tomorrow => "Tomorrow", ScheduleGroup.WithinSevenDays => "Within 7 Days", ScheduleGroup.Later => "Later", _ => "Ended" });
}

public sealed record ScheduleGroupViewModel(string Title, IReadOnlyList<ScheduleItemViewModel> Items);
public sealed record ScheduleOption<T>(T Value, string Title);

public sealed class ScheduleItemViewModel
{
    private readonly AppDataStore _store;
    public ScheduleItemViewModel(ScheduledInterviewModel model, AppDataStore store) { Model = model; _store = store; }
    public ScheduledInterviewModel Model { get; }
    public string CompanyRole => $"{Model.Company} · {Model.Role}";
    public string Round => Model.Round;
    public string CurrentText => LocalizationManager.Text("Current");
    public Visibility CurrentVisibility => _store.Data.Preferences.CurrentScheduledInterviewId == Model.Id ? Visibility.Visible : Visibility.Collapsed;
    public string DateText => Model.StartAt.ToLocalTime().ToString("MMM dd\nddd");
    public string Detail => $"{Model.StartAt.ToLocalTime():t}  ·  {(Model.Mode == ScheduledInterviewMode.Online ? LocalizationManager.Text("Online") : LocalizationManager.Text("Offline"))}  ·  {Model.Location}";
    public string Status => LocalizationManager.Text(Model.Status.ToString());
    public string Countdown { get { var value = ScheduleLogic.Countdown(Model.StartAt, Model.DurationMinutes, DateTimeOffset.Now); return value.Kind switch { ScheduleCountdownKind.Days => string.Format(LocalizationManager.Text("in {0} days"), value.Value), ScheduleCountdownKind.Hours => string.Format(LocalizationManager.Text("in {0} hours"), value.Value), ScheduleCountdownKind.Minutes => string.Format(LocalizationManager.Text("in {0} minutes"), value.Value), ScheduleCountdownKind.Started => LocalizationManager.Text("In progress"), _ => LocalizationManager.Text("Ended") }; } }
    public string KnowledgeText => string.Join("  ", _store.Data.KnowledgeBases.Where(x => Model.KnowledgeBaseIds.Contains(x.Id)).Select(x => x.Name));
    public string WarningText => Model.StartAt < DateTimeOffset.Now && Model.Status == ScheduledInterviewStatus.Pending
        ? LocalizationManager.Text("Interview ended — remember to update the status.") : "";
    public bool CanJoin => ScheduleLogic.CanJoinMeeting(Model, DateTimeOffset.Now);
    public Visibility JoinVisibility => CanJoin ? Visibility.Visible : Visibility.Collapsed;
    public Visibility PrepareVisibility => Model.StartAt >= DateTimeOffset.Now ? Visibility.Visible : Visibility.Collapsed;
    public Visibility UpdateVisibility => Model.StartAt < DateTimeOffset.Now ? Visibility.Visible : Visibility.Collapsed;
}

public sealed class KnowledgeChoiceViewModel(Guid id, string name, bool isSelected) : ObservableObject
{
    private bool _isSelected = isSelected;
    public Guid Id { get; } = id;
    public string Name { get; } = name;
    public bool IsSelected { get => _isSelected; set => SetProperty(ref _isSelected, value); }
}
