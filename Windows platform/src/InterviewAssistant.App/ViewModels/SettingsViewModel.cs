using System.Collections.ObjectModel;
using System.Net.WebSockets;
using System.Speech.Recognition;
using System.Windows.Input;
using System.Windows.Media;
using InterviewAssistant.Infrastructure;
using InterviewAssistant.Models;
using InterviewAssistant.Services;

namespace InterviewAssistant.ViewModels;

public sealed class SettingsViewModel : PageViewModel
{
    private string? _requestedSection;

    /// <summary>Jomi asked to open a sub page (api, shortcuts, feedback, storage, about); the view consumes it.</summary>
    public event Action? SectionRequested;

    public void RequestSection(string section)
    {
        _requestedSection = section;
        SectionRequested?.Invoke();
    }

    public string? TakeRequestedSection()
    {
        var section = _requestedSection;
        _requestedSection = null;
        return section;
    }

    private readonly AppDataStore _store = AppServices.Current.DataStore;
    private readonly WindowsCredentialStore _credentials = AppServices.Current.Credentials;
    private ProviderDefinition _selectedProvider = ProviderCatalog.Get(AIProvider.DeepSeek);
    private string _selectedModel = "";
    private string _apiUrl = "";
    private string _apiKey = "";
    private bool _hidePrompterFromCapture = true;
    private bool _hideTaskbarIconDuringInterview;
    private bool _captureCandidateAnswerContext;
    private bool _showShortcutHintDuringInterview;
    private string _language = "English";
    private string _theme = "Dark";
    private string _interviewerLanguageCode = "followApp";
    private string _codeLanguage = "python";
    private bool _refreshingSpeechLanguages;
    private string _screenshotMode = "Preset region";
    private string _screenshotHotkey = "Ctrl+Shift+S";
    private string _speechRecognitionEngine = "";
    private string _speechAppId = "";
    private string _speechAccessToken = "";
    private string _speechResourceId = "volc.seedasr.sauc.duration";
    private string _speechStatus = "";
    private bool _isTesting;
    private bool _isTestingVision;
    private bool _isTestingSpeech;
    private string _status = "";
    private string _visionStatus = "";
    private StatusKind _statusKind;
    private StatusKind _visionStatusKind;
    private StatusKind _speechStatusKind;
    private string _prompterBackgroundColor = "#000000";
    private string _prompterFontColor = "#FFFFFF";
    private double _prompterBackgroundOpacity = 0.91;
    private double _prompterFontSize = 16;
    private double _prompterWidth = 600;
    private double _prompterHeight = 240;

    public SettingsViewModel() : base("Settings", "Configure AI, speech, privacy and appearance.")
    {
        Providers = new ObservableCollection<ProviderDefinition>(ProviderCatalog.All);
        Models = [];
        SpeechRecognitionEngines = [];
        SaveCommand = new AsyncRelayCommand(SaveAsync);
        TestConnectionCommand = new AsyncRelayCommand(TestConnectionAsync, () => !IsTesting);
        TestVisionCommand = new AsyncRelayCommand(TestVisionAsync, () => !IsTestingVision);
        TestSpeechConnectionCommand = new AsyncRelayCommand(TestSpeechConnectionAsync, () => !IsTestingSpeech);
        SaveSpeechCommand = new AsyncRelayCommand(SaveSpeechAsync);
        RefreshModelsCommand = new AsyncRelayCommand(() => RefreshModelsAsync(showResult: true), () => !IsRefreshingModels);

        if (Enum.TryParse<AIProvider>(_store.Data.Preferences.Provider, out var provider))
        {
            _selectedProvider = ProviderCatalog.Get(provider);
        }
        LoadSelectedProvider();
        _hidePrompterFromCapture = _store.Data.Preferences.HidePrompterFromCapture;
        _hideTaskbarIconDuringInterview = _store.Data.Preferences.HideTaskbarIconDuringInterview;
        _captureCandidateAnswerContext = _store.Data.Preferences.CaptureCandidateAnswerContext;
        _showShortcutHintDuringInterview = _store.Data.Preferences.ShowShortcutHintDuringInterview;
        _language = DecodeLanguage(_store.Data.Preferences.Language);
        _theme = DecodeTheme(_store.Data.Preferences.Theme);
        _prompterBackgroundColor = _store.Data.Preferences.PrompterBackgroundColor;
        _prompterFontColor = _store.Data.Preferences.PrompterFontColor;
        _prompterBackgroundOpacity = _store.Data.Preferences.PrompterBackgroundOpacity;
        _prompterFontSize = _store.Data.Preferences.PrompterFontSize;
        _prompterWidth = _store.Data.Preferences.PrompterWidth;
        _prompterHeight = _store.Data.Preferences.PrompterHeight;
        _interviewerLanguageCode = NormalizeSpeechLanguage(_store.Data.Preferences.InterviewerLanguage);
        _codeLanguage = NormalizeCodeLanguage(_store.Data.Preferences.CodeLanguage);
        RefreshSpeechLanguages();
        _screenshotMode = DecodeScreenshotMode(_store.Data.Preferences.ScreenshotMode);
        _screenshotHotkey = _store.Data.Preferences.ScreenshotHotkey;
        RefreshSpeechRecognitionEngines(_store.Data.Preferences.SpeechRecognitionEngine);
        _speechResourceId = _store.Data.Preferences.SpeechResourceId;
        _speechAppId = _credentials.Read("speech-app-id");
        _speechAccessToken = _credentials.Read("speech-access-token");
        LocalizationManager.Instance.LanguageChanged += () =>
        {
            OnPropertyChanged(nameof(ScreenshotRegionStatus));
            OnPropertyChanged(nameof(ScreenshotRegionActionText));
            OnPropertyChanged(nameof(ScreenshotPermissionStatus));
            var engine = SpeechRecognitionEngineId;
            RefreshSpeechRecognitionEngines(engine);
            RefreshSpeechLanguages();
        };
        ResumeAIModes.Changed += () => OnPropertyChanged(nameof(ResumeAIMode));
        _store.Changed += SyncCodeLanguage;
    }

    public ObservableCollection<ProviderDefinition> Providers { get; }
    public ObservableCollection<string> Models { get; }
    public ICommand SaveCommand { get; }
    public ICommand TestConnectionCommand { get; }
    public ICommand TestVisionCommand { get; }
    public ICommand RefreshModelsCommand { get; }

    private bool _isRefreshingModels;
    public bool IsRefreshingModels
    {
        get => _isRefreshingModels;
        private set { if (SetProperty(ref _isRefreshingModels, value)) CommandManager.InvalidateRequerySuggested(); }
    }

    private string _modelListStatus = "";
    /// <summary>Caption under the model picker: where the list came from, or the last refresh result.</summary>
    public string ModelListStatus
    {
        get => _modelListStatus;
        private set => SetProperty(ref _modelListStatus, value);
    }
    public ICommand TestSpeechConnectionCommand { get; }
    public ICommand SaveSpeechCommand { get; }
    public IReadOnlyList<string> Languages { get; } = ["English", "简体中文"];
    public int CodeVerificationMode
    {
        get => _store.Data.Preferences.CodeVerificationMode;
        set { if (value is >= 0 and <= 2) SavePreference(p => p.CodeVerificationMode = value); }
    }

    public IReadOnlyList<string> CodeLanguages { get; } =
    [
        "C++", "Java", "Python3", "Python", "JavaScript", "TypeScript", "C#", "C",
        "Go", "Kotlin", "Swift", "Rust", "Ruby", "PHP", "Dart", "Scala", "Elixir", "Erlang", "Racket"
    ];
    public IReadOnlyList<string> Themes { get; } = ["Dark", "Light"];
    /// <summary>Display names, localized like the macOS MockInterviewLanguage titles. Order matches SpeechLanguageCodes.</summary>
    public ObservableCollection<string> SpeechLanguages { get; } = [];
    private static readonly string[] SpeechLanguageCodes = ["followApp", "auto", "zh-Hans", "en"];
    /// <summary>Resume upload: ask / always AI / original only. Order matches ResumeAIModeCodes.</summary>
    public ObservableCollection<string> ResumeAIModeNames { get; } = [];
    private static readonly string[] ResumeAIModeCodes = [ResumeAIModes.Ask, ResumeAIModes.AI, ResumeAIModes.Raw];

    public string ResumeAIMode
    {
        get
        {
            var index = Array.IndexOf(ResumeAIModeCodes, _store.Data.Preferences.ResumeAIProcessing);
            return ResumeAIModeNames.Count == 0 ? "" : ResumeAIModeNames[Math.Max(0, index) % ResumeAIModeNames.Count];
        }
        set
        {
            if (_refreshingSpeechLanguages) return;
            var index = ResumeAIModeNames.IndexOf(value);
            if (index < 0 || ResumeAIModeCodes[index] == _store.Data.Preferences.ResumeAIProcessing) return;
            SavePreference(p => p.ResumeAIProcessing = ResumeAIModeCodes[index]);
            OnPropertyChanged();
        }
    }
    public string SpeechTurnPauseSeconds
    {
        get => Math.Clamp(_store.Data.Preferences.SpeechTurnEndPauseSeconds, 0.5, 30)
            .ToString("0.#", System.Globalization.CultureInfo.InvariantCulture);
        set
        {
            var normalized = value?.Trim().Replace(',', '.');
            if (!double.TryParse(normalized, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var seconds)
                || !double.IsFinite(seconds))
            {
                OnPropertyChanged();
                return;
            }
            seconds = Math.Clamp(Math.Round(seconds, 1), 0.5, 30);
            if (Math.Abs(seconds - _store.Data.Preferences.SpeechTurnEndPauseSeconds) < 0.01) return;
            SavePreference(p => p.SpeechTurnEndPauseSeconds = seconds);
            OnPropertyChanged();
        }
    }

    public IReadOnlyList<string> ScreenshotModes { get; } = ["Preset region", "Select region each time"];
    public ObservableCollection<string> SpeechRecognitionEngines { get; }
    public IReadOnlyList<string> SpeechResourceIds { get; } =
    [
        "volc.seedasr.sauc.duration",
        "volc.seedasr.sauc.concurrent",
        "volc.bigasr.sauc.duration"
    ];
    public string DataDirectory => _store.DataDirectory;

    public async Task ChangeDataDirectoryAsync(string directory)
    {
        await _store.ChangeDataDirectoryAsync(directory);
        OnPropertyChanged(nameof(DataDirectory));
        Status = LocalizationManager.Instance.IsChinese
            ? "数据已复制，新的存储位置已生效。"
            : "Data copied. The new storage location is active.";
    }

    public string Language
    {
        get => _language;
        set
        {
            if (!SetProperty(ref _language, value)) return;
            var storedValue = value == "简体中文" ? "zh-Hans" : "en";
            SavePreference(p => p.Language = storedValue);
            LocalizationManager.Apply(storedValue);
        }
    }

    public string Theme
    {
        get => _theme;
        set
        {
            if (!SetProperty(ref _theme, value)) return;
            var storedValue = value.ToLowerInvariant();
            SavePreference(p => p.Theme = storedValue);
            ThemeManager.Apply(storedValue, animate: true);
        }
    }

    public string PrompterBackgroundColor
    {
        get => _prompterBackgroundColor;
        set
        {
            var normalized = NormalizeHex(value);
            if (!SetProperty(ref _prompterBackgroundColor, normalized)) return;
            SavePreference(p => p.PrompterBackgroundColor = normalized);
            OnPropertyChanged(nameof(PrompterPreviewBrush));
        }
    }

    public double PrompterBackgroundOpacity
    {
        get => _prompterBackgroundOpacity;
        set
        {
            value = Math.Clamp(value, 0.2, 1);
            if (!SetProperty(ref _prompterBackgroundOpacity, value)) return;
            SavePreference(p => p.PrompterBackgroundOpacity = value);
            OnPropertyChanged(nameof(PrompterPreviewBrush));
        }
    }

    public string PrompterFontColor
    {
        get => _prompterFontColor;
        set
        {
            var normalized = NormalizeHex(value, "#FFFFFF");
            if (!SetProperty(ref _prompterFontColor, normalized)) return;
            SavePreference(p => p.PrompterFontColor = normalized);
            OnPropertyChanged(nameof(PrompterFontPreviewBrush));
            OnPropertyChanged(nameof(PrompterSecondaryPreviewBrush));
        }
    }

    public double PrompterFontSize
    {
        get => _prompterFontSize;
        set { value = Math.Clamp(value, 12, 30); if (SetProperty(ref _prompterFontSize, value)) SavePreference(p => p.PrompterFontSize = value); }
    }

    public double PrompterWidth
    {
        get => _prompterWidth;
        set { value = Math.Clamp(value, 360, 1000); if (SetProperty(ref _prompterWidth, value)) SavePreference(p => p.PrompterWidth = value); }
    }

    public double PrompterHeight
    {
        get => _prompterHeight;
        set { value = Math.Clamp(value, 180, 620); if (SetProperty(ref _prompterHeight, value)) SavePreference(p => p.PrompterHeight = value); }
    }

    public Brush PrompterPreviewBrush
    {
        get
        {
            var color = (Color)ColorConverter.ConvertFromString(NormalizeHex(PrompterBackgroundColor));
            color.A = (byte)Math.Round(PrompterBackgroundOpacity * 255);
            return new SolidColorBrush(color);
        }
    }

    public Brush PrompterFontPreviewBrush => new SolidColorBrush((Color)ColorConverter.ConvertFromString(NormalizeHex(PrompterFontColor, "#FFFFFF")));
    public Brush PrompterSecondaryPreviewBrush
    {
        get
        {
            var color = (Color)ColorConverter.ConvertFromString(NormalizeHex(PrompterFontColor, "#FFFFFF"));
            color.A = 174;
            return new SolidColorBrush(color);
        }
    }

    private static string NormalizeHex(string? value, string fallback = "#000000")
    {
        var clean = (value ?? "").Trim();
        if (!clean.StartsWith('#')) clean = "#" + clean;
        try { _ = (Color)ColorConverter.ConvertFromString(clean); return clean.ToUpperInvariant(); }
        catch { return fallback; }
    }

    public bool TranslateEnglishQuestions
    {
        get => _store.Data.Preferences.TranslateEnglishQuestions;
        set
        {
            if (value == TranslateEnglishQuestions) return;
            SavePreference(p => p.TranslateEnglishQuestions = value);
            OnPropertyChanged();
        }
    }

    public IReadOnlyList<QuestionTranslationLanguage> QuestionTranslationSources => QuestionTranslationLanguages.Sources;
    public IReadOnlyList<QuestionTranslationLanguage> QuestionTranslationTargets => QuestionTranslationLanguages.Targets;

    public string QuestionTranslationSource
    {
        get => QuestionTranslationLanguages.Source(_store.Data.Preferences.QuestionTranslationSource).Code;
        set
        {
            var next = QuestionTranslationLanguages.Source(value).Code;
            if (next == QuestionTranslationSource) return;
            var previous = QuestionTranslationSource;
            SavePreference(p =>
            {
                p.QuestionTranslationSource = next;
                if (next == p.QuestionTranslationTarget)
                    p.QuestionTranslationTarget = previous == "auto" ? (next == "en" ? "zh-Hans" : "en") : previous;
            });
            OnPropertyChanged();
            OnPropertyChanged(nameof(QuestionTranslationTarget));
        }
    }

    public string QuestionTranslationTarget
    {
        get => QuestionTranslationLanguages.Target(_store.Data.Preferences.QuestionTranslationTarget).Code;
        set
        {
            var next = QuestionTranslationLanguages.Target(value).Code;
            if (next == QuestionTranslationTarget) return;
            var previous = QuestionTranslationTarget;
            SavePreference(p =>
            {
                p.QuestionTranslationTarget = next;
                if (next == p.QuestionTranslationSource)
                    p.QuestionTranslationSource = QuestionTranslationLanguages.Sources.Any(item => item.Code == previous) ? previous : "auto";
            });
            OnPropertyChanged();
            OnPropertyChanged(nameof(QuestionTranslationSource));
        }
    }

    public string InterviewerLanguage
    {
        get => SpeechLanguageName(_interviewerLanguageCode);
        set
        {
            var code = SpeechLanguageCode(value);
            if (code is null || code == _interviewerLanguageCode) return;
            _interviewerLanguageCode = code;
            OnPropertyChanged();
            SavePreference(p => p.InterviewerLanguage = code);
        }
    }

    public string CodeLanguage
    {
        get => _codeLanguage;
        set
        {
            var normalized = NormalizeCodeLanguage(value);
            if (!SetProperty(ref _codeLanguage, normalized)) return;
            SavePreference(p => p.CodeLanguage = normalized);
        }
    }

    private void SyncCodeLanguage()
    {
        var normalized = NormalizeCodeLanguage(_store.Data.Preferences.CodeLanguage);
        if (string.Equals(_codeLanguage, normalized, StringComparison.Ordinal)) return;
        _codeLanguage = normalized;
        OnPropertyChanged(nameof(CodeLanguage));
    }

    private static string NormalizeCodeLanguage(string? value) => (value ?? "").Trim().ToLowerInvariant() switch
    {
        "c++" or "cpp" => "C++",
        "java" => "Java",
        "python3" => "Python3",
        "python" or "" => "Python",
        "javascript" or "js" => "JavaScript",
        "typescript" or "ts" => "TypeScript",
        "c#" or "csharp" => "C#",
        "c" => "C",
        "go" or "golang" => "Go",
        "kotlin" => "Kotlin",
        "swift" => "Swift",
        "rust" => "Rust",
        "ruby" => "Ruby",
        "php" => "PHP",
        "dart" => "Dart",
        "scala" => "Scala",
        "elixir" => "Elixir",
        "erlang" => "Erlang",
        "racket" => "Racket",
        _ => "Python"
    };

    private void RefreshSpeechLanguages()
    {
        _refreshingSpeechLanguages = true;
        var chinese = LocalizationManager.Instance.IsChinese;
        string[] names = chinese ? ["跟随 App 语言", "自动（跟随面试官，中英）", "中文", "English"] : ["Follow App Language", "Auto (follow interviewer, Chinese/English)", "Chinese", "English"];
        if (!SpeechLanguages.SequenceEqual(names))
        {
            SpeechLanguages.Clear();
            foreach (var name in names) SpeechLanguages.Add(name);
        }
        string[] modes = chinese ? ["每次询问", "总是用 AI 整理", "只保存原文"] : ["Ask each time", "Always organize with AI", "Save original only"];
        if (!ResumeAIModeNames.SequenceEqual(modes))
        {
            ResumeAIModeNames.Clear();
            foreach (var mode in modes) ResumeAIModeNames.Add(mode);
        }
        _refreshingSpeechLanguages = false;
        OnPropertyChanged(nameof(InterviewerLanguage));
        OnPropertyChanged(nameof(ResumeAIMode));
        OnPropertyChanged(nameof(SpeechTurnPauseSeconds));
    }

    private string SpeechLanguageName(string code)
    {
        var index = Array.IndexOf(SpeechLanguageCodes, code);
        return index >= 0 && index < SpeechLanguages.Count ? SpeechLanguages[index] : SpeechLanguages.FirstOrDefault() ?? "";
    }

    private string? SpeechLanguageCode(string? name)
    {
        // While the list is being rebuilt the ComboBox briefly reports null; never persist that.
        if (_refreshingSpeechLanguages || string.IsNullOrEmpty(name)) return null;
        var index = SpeechLanguages.IndexOf(name);
        return index >= 0 ? SpeechLanguageCodes[index] : null;
    }

    private static string NormalizeSpeechLanguage(string? value) => value switch
    {
        "en" => "en",
        "auto" => "auto",
        "zh-Hans" or "zh-CN" or "zh" => "zh-Hans",
        _ => "followApp"
    };

    public string ScreenshotMode
    {
        get => _screenshotMode;
        set
        {
            if (!SetProperty(ref _screenshotMode, value)) return;
            SavePreference(p => p.ScreenshotMode = EncodeScreenshotMode(value));
            OnPropertyChanged(nameof(IsPresetRegion));
            OnPropertyChanged(nameof(IsManualRegion));
        }
    }

    public bool IsPresetRegion
    {
        get => ScreenshotMode == "Preset region";
        set { if (value) ScreenshotMode = "Preset region"; }
    }

    public bool IsManualRegion
    {
        get => ScreenshotMode == "Select region each time";
        set { if (value) ScreenshotMode = "Select region each time"; }
    }

    public bool HasScreenshotRegion => _store.Data.Preferences.ScreenshotRegionWidth >= 24 && _store.Data.Preferences.ScreenshotRegionHeight >= 24;
    public string ScreenshotRegionStatus => LocalizationManager.Text(HasScreenshotRegion ? "Screenshot region set" : "Screenshot region not set");
    public string ScreenshotRegionActionText => LocalizationManager.Text(HasScreenshotRegion ? "Reset" : "Set Region");
    public string ScreenshotPermissionStatus => LocalizationManager.Text("Screen capture is available");

    public void SetScreenshotRegion(System.Windows.Rect region)
    {
        SavePreference(preferences =>
        {
            preferences.ScreenshotRegionX = region.X;
            preferences.ScreenshotRegionY = region.Y;
            preferences.ScreenshotRegionWidth = region.Width;
            preferences.ScreenshotRegionHeight = region.Height;
            preferences.ScreenshotRegionUsesPhysicalPixels = true;
        });
        OnPropertyChanged(nameof(HasScreenshotRegion));
        OnPropertyChanged(nameof(ScreenshotRegionStatus));
        OnPropertyChanged(nameof(ScreenshotRegionActionText));
    }

    public void ClearScreenshotRegion()
    {
        SavePreference(preferences =>
        {
            preferences.ScreenshotRegionX = 0;
            preferences.ScreenshotRegionY = 0;
            preferences.ScreenshotRegionWidth = 0;
            preferences.ScreenshotRegionHeight = 0;
            preferences.ScreenshotRegionUsesPhysicalPixels = true;
        });
        OnPropertyChanged(nameof(HasScreenshotRegion));
        OnPropertyChanged(nameof(ScreenshotRegionStatus));
        OnPropertyChanged(nameof(ScreenshotRegionActionText));
    }

    public string ScreenshotHotkey
    {
        get => _screenshotHotkey;
        set { if (SetProperty(ref _screenshotHotkey, value)) SavePreference(p => p.ScreenshotHotkey = value); }
    }

    public bool HideTaskbarIconDuringInterview
    {
        get => _hideTaskbarIconDuringInterview;
        set { if (SetProperty(ref _hideTaskbarIconDuringInterview, value)) SavePreference(p => p.HideTaskbarIconDuringInterview = value); }
    }

    public bool CaptureCandidateAnswerContext
    {
        get => _captureCandidateAnswerContext;
        set
        {
            if (!SetProperty(ref _captureCandidateAnswerContext, value)) return;
            SavePreference(p => p.CaptureCandidateAnswerContext = value);
        }
    }

    public bool ShowShortcutHintDuringInterview
    {
        get => _showShortcutHintDuringInterview;
        set
        {
            if (!SetProperty(ref _showShortcutHintDuringInterview, value)) return;
            SavePreference(p => p.ShowShortcutHintDuringInterview = value);
        }
    }

    public string SpeechRecognitionEngine
    {
        get => _speechRecognitionEngine;
        set { if (SetProperty(ref _speechRecognitionEngine, value)) SavePreference(p => p.SpeechRecognitionEngine = SpeechRecognitionEngineId); }
    }
    private string SpeechRecognitionEngineId => _speechRecognitionEngine.StartsWith("Windows", StringComparison.OrdinalIgnoreCase) ? "windows" : "volcano";

    public string SpeechAppId { get => _speechAppId; set => SetProperty(ref _speechAppId, value); }
    public string SpeechAccessToken { get => _speechAccessToken; set => SetProperty(ref _speechAccessToken, value); }
    public string SpeechResourceId { get => _speechResourceId; set => SetProperty(ref _speechResourceId, value); }
    public string SpeechStatus
    {
        get => _speechStatus;
        private set => SetProperty(ref _speechStatus, value);
    }

    public StatusKind SpeechStatusKind
    {
        get => _speechStatusKind;
        private set => SetProperty(ref _speechStatusKind, value);
    }

    public bool IsTestingSpeech
    {
        get => _isTestingSpeech;
        private set { if (SetProperty(ref _isTestingSpeech, value)) CommandManager.InvalidateRequerySuggested(); }
    }

    public StatusKind StatusKind
    {
        get => _statusKind;
        private set => SetProperty(ref _statusKind, value);
    }

    private void SetSpeechStatus(string text, StatusKind kind)
    {
        SpeechStatus = text;
        SpeechStatusKind = kind;
    }

    private void SetStatus(string text, StatusKind kind)
    {
        Status = text;
        StatusKind = kind;
    }

    public ProviderDefinition SelectedProvider
    {
        get => _selectedProvider;
        set
        {
            if (value is null || !SetProperty(ref _selectedProvider, value)) return;
            _store.Data.Preferences.Provider = value.Provider.ToString();
            LoadSelectedProvider();
            _store.ScheduleSave();
        }
    }

    public string SelectedModel
    {
        get => _selectedModel;
        set => SetProperty(ref _selectedModel, value ?? "");
    }

    public string ApiUrl
    {
        get => _apiUrl;
        set => SetProperty(ref _apiUrl, value);
    }

    public string ApiKey
    {
        get => _apiKey;
        set => SetProperty(ref _apiKey, value);
    }

    public bool HidePrompterFromCapture
    {
        get => _hidePrompterFromCapture;
        set
        {
            if (!SetProperty(ref _hidePrompterFromCapture, value)) return;
            _store.Data.Preferences.HidePrompterFromCapture = value;
            _store.ScheduleSave();
        }
    }

    public bool IsTesting
    {
        get => _isTesting;
        private set { if (SetProperty(ref _isTesting, value)) CommandManager.InvalidateRequerySuggested(); }
    }

    public bool IsTestingVision
    {
        get => _isTestingVision;
        private set { if (SetProperty(ref _isTestingVision, value)) CommandManager.InvalidateRequerySuggested(); }
    }

    public string Status
    {
        get => _status;
        private set => SetProperty(ref _status, value);
    }

    public string VisionStatus
    {
        get => _visionStatus;
        private set => SetProperty(ref _visionStatus, value);
    }

    public StatusKind VisionStatusKind
    {
        get => _visionStatusKind;
        private set => SetProperty(ref _visionStatusKind, value);
    }

    public async Task ClearLocalDataAsync()
    {
        var entries = _store.Data.KnowledgeBases.SelectMany(kb => kb.Entries).ToList();
        _store.Data.Workspace = new WorkspaceDraft();
        _store.Data.KnowledgeBases.Clear();
        _store.Data.Sessions.Clear();
        await _store.SaveAsync();
        _store.ReleaseImportedFiles(entries);
        _store.NotifyDataReset();
        Status = LocalizationManager.Instance.IsChinese
            ? "本地面试数据已清空。"
            : "Local interview data was cleared.";
    }

    private void LoadSelectedProvider()
    {
        var settings = _store.GetProviderSettings(SelectedProvider.Provider);
        _selectedModel = string.IsNullOrWhiteSpace(settings.Model) ? SelectedProvider.DefaultModel : settings.Model;
        RebuildModelList();
        _apiUrl = string.IsNullOrWhiteSpace(settings.ApiUrl) ? SelectedProvider.DefaultUrl : settings.ApiUrl;
        _apiKey = _credentials.Read(SelectedProvider.Provider.ToString().ToLowerInvariant());
        OnPropertyChanged(nameof(SelectedModel));
        OnPropertyChanged(nameof(ApiUrl));
        OnPropertyChanged(nameof(ApiKey));
        _ = RefreshModelsIfStaleAsync();
    }

    /// <summary>Models fetched from the provider (newest first), then the built-in ones, plus the current choice.</summary>
    private void RebuildModelList()
    {
        var key = SelectedProvider.Provider.ToString();
        var fetched = _store.Data.Preferences.FetchedModels.TryGetValue(key, out var list) ? list : [];
        var names = fetched.Concat(SelectedProvider.Models).Append(_selectedModel)
            .Select(name => name.Trim()).Where(name => name.Length > 0).Distinct(StringComparer.Ordinal).ToList();
        var selected = _selectedModel;
        Models.Clear();
        foreach (var name in names) Models.Add(name);
        _selectedModel = selected;
        OnPropertyChanged(nameof(SelectedModel));
        var chinese = LocalizationManager.Instance.IsChinese;
        ModelListStatus = _store.Data.Preferences.FetchedModelsAt.TryGetValue(key, out var at)
            ? (chinese
                ? $"模型列表已于 {at.LocalDateTime:yyyy-MM-dd HH:mm} 从 {SelectedProvider.DisplayName} 更新，也可以直接输入其他模型名。"
                : $"Model list updated from {SelectedProvider.DisplayName} on {at.LocalDateTime:yyyy-MM-dd HH:mm}. You can also type any model name.")
            : (chinese
                ? "当前为内置模型列表。点击“刷新列表”可获取服务商的最新模型，也可以直接输入任意模型名。"
                : "Built-in model list. Refresh it to load the provider's newest models, or type any model name.");
    }

    /// <summary>Refreshes the provider's model list at most once a day when settings are shown.</summary>
    private async Task RefreshModelsIfStaleAsync()
    {
        if (SelectedProvider.RequiresApiKey && string.IsNullOrWhiteSpace(ApiKey)) return;
        if (_store.Data.Preferences.FetchedModelsAt.TryGetValue(SelectedProvider.Provider.ToString(), out var at)
            && DateTimeOffset.Now - at < TimeSpan.FromHours(24)) return;
        await RefreshModelsAsync(showResult: false);
    }

    private async Task RefreshModelsAsync(bool showResult)
    {
        if (IsRefreshingModels) return;
        IsRefreshingModels = true;
        var provider = SelectedProvider;
        var chinese = LocalizationManager.Instance.IsChinese;
        try
        {
            var names = await AppServices.Current.AI.FetchModelsAsync(CurrentConfig());
            if (names.Count == 0) throw new InvalidOperationException(chinese ? "该服务商未返回模型列表。" : "This provider did not return a model list.");
            _store.Data.Preferences.FetchedModels[provider.Provider.ToString()] = names.ToList();
            _store.Data.Preferences.FetchedModelsAt[provider.Provider.ToString()] = DateTimeOffset.Now;
            _store.ScheduleSave();
            if (!ReferenceEquals(provider, SelectedProvider)) return;
            RebuildModelList();
            if (showResult) ModelListStatus = chinese ? $"已从 {provider.DisplayName} 获取 {names.Count} 个模型。" : $"Loaded {names.Count} models from {provider.DisplayName}.";
        }
        catch (Exception exception)
        {
            if (showResult && ReferenceEquals(provider, SelectedProvider))
                ModelListStatus = (chinese ? "该服务商未返回模型列表：" : "This provider did not return a model list: ") + exception.Message;
        }
        finally
        {
            IsRefreshingModels = false;
        }
    }

    private async Task SaveAsync()
    {
        PersistFields();
        await _store.SaveAsync();
        SetStatus(LocalizationManager.Instance.IsChinese ? "设置已保存在本机。" : "Settings saved on this device.", StatusKind.Success);
    }

    private async Task TestConnectionAsync()
    {
        IsTesting = true;
        var chinese = LocalizationManager.Instance.IsChinese;
        SetStatus(chinese ? "正在测试连接…" : "Testing connection…", StatusKind.Testing);
        try
        {
            PersistFields();
            await AppServices.Current.AI.TestConnectionAsync(CurrentConfig());
            var message = chinese ? $"{SelectedProvider.DisplayName} 连接成功。" : $"{SelectedProvider.DisplayName} connection successful.";
            SetStatus(message, StatusKind.Success);
            var balance = await AppServices.Current.AI.BalanceSummaryAsync(CurrentConfig(), chinese);
            if (balance is not null) message += "\n" + balance;
            else if (SelectedProvider.Provider != AIProvider.Ollama)
                message += chinese ? "\n该服务商未提供可用 API Key 查询余额的接口，请到其控制台查看余额。" : "\nThis provider has no balance API for API keys; check the balance in its console.";
            SetStatus(message, StatusKind.Success);
            await RefreshModelsAsync(showResult: false);
        }
        catch (Exception exception)
        {
            SetStatus((chinese ? "连接失败：" : "Connection failed: ") + exception.Message, StatusKind.Error);
        }
        finally
        {
            IsTesting = false;
        }
    }

    private void SetVisionStatus(string text, StatusKind kind)
    {
        VisionStatus = text;
        VisionStatusKind = kind;
    }

    /// <summary>
    /// Sends a generated image with a known digit to the configured model and checks that it reads the
    /// digit back. Separate from <see cref="TestConnectionAsync"/> so text-only models can still pass the
    /// plain connection test while the vision result is reported on its own.
    /// </summary>
    private async Task TestVisionAsync()
    {
        IsTestingVision = true;
        var chinese = LocalizationManager.Instance.IsChinese;
        SetVisionStatus(chinese ? "正在测试图片理解…" : "Testing image understanding…", StatusKind.Testing);
        try
        {
            PersistFields();
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(30));
            var target = $"{SelectedProvider.DisplayName} / {SelectedModel}";
            var answer = await AppServices.Current.AI.TestImageAsync(
                CurrentConfig(),
                Services.VisionTestImage.CreatePng(),
                $"Read the single large digit in this image and reply with only that digit. Do not explain.",
                timeout.Token);
            var normalized = answer.Trim();
            if (normalized == Services.VisionTestImage.ExpectedDigit)
            {
                SetVisionStatus(chinese
                    ? $"{target} 可以理解图片：模型正确识别了测试图片中的数字 {Services.VisionTestImage.ExpectedDigit}。"
                    : $"{target} understands images: the model read the test digit {Services.VisionTestImage.ExpectedDigit} correctly.", StatusKind.Success);
            }
            else
            {
                var preview = answer.Length > 120 ? answer[..120] + "…" : answer;
                SetVisionStatus(chinese
                    ? $"模型返回了内容但未正确识别测试数字（期望 {Services.VisionTestImage.ExpectedDigit}）：{preview}"
                    : $"The model replied but did not read the test digit correctly (expected {Services.VisionTestImage.ExpectedDigit}): {preview}", StatusKind.Error);
            }
        }
        catch (Exception exception)
        {
            SetVisionStatus(chinese
                ? "当前模型或服务商不支持图片输入，或图片请求失败：" + exception.Message
                : "This model or provider does not accept image input, or the image request failed: " + exception.Message, StatusKind.Error);
        }
        finally
        {
            IsTestingVision = false;
        }
    }

    private void PersistFields()
    {
        var settings = _store.GetProviderSettings(SelectedProvider.Provider);
        settings.ApiUrl = ApiUrl.Trim();
        settings.Model = SelectedModel.Trim();
        _store.Data.Preferences.Provider = SelectedProvider.Provider.ToString();
        _credentials.Write(SelectedProvider.Provider.ToString().ToLowerInvariant(), ApiKey.Trim());
        _store.ScheduleSave(TimeSpan.Zero);
    }

    private async Task SaveSpeechAsync()
    {
        _store.Data.Preferences.SpeechResourceId = SpeechResourceId.Trim();
        _credentials.Write("speech-app-id", SpeechAppId.Trim());
        _credentials.Write("speech-access-token", SpeechAccessToken.Trim());
        await _store.SaveAsync();
        var chinese = LocalizationManager.Instance.IsChinese;
        SetSpeechStatus(SpeechRecognitionEngineId == "windows"
            ? (chinese ? "已选择 Windows 本地语音识别。" : "Windows speech recognition selected.")
            : (chinese ? "语音识别凭证已安全保存。" : "Speech recognition credentials saved securely."), StatusKind.Success);
    }

    private async Task TestSpeechConnectionAsync()
    {
        IsTestingSpeech = true;
        try { await TestSpeechConnectionCoreAsync(); }
        finally { IsTestingSpeech = false; }
    }

    private async Task TestSpeechConnectionCoreAsync()
    {
        var chinese = LocalizationManager.Instance.IsChinese;
        await SaveSpeechAsync();
        SetSpeechStatus(chinese ? "正在测试连接…" : "Testing connection…", StatusKind.Testing);

        if (SpeechRecognitionEngineId == "windows")
        {
            var available = System.Speech.Recognition.SpeechRecognitionEngine.InstalledRecognizers().Count > 0;
            if (available) SetSpeechStatus(chinese ? "Windows 本地语音识别可用。" : "Windows on-device speech recognition is available.", StatusKind.Success);
            else SetSpeechStatus(chinese ? "未找到 Windows 语音识别语言包，请先在系统设置中安装。" : "No Windows speech recognizer is installed. Install a speech language in Windows Settings first.", StatusKind.Error);
            return;
        }

        var appId = SpeechAppId.Trim();
        var accessToken = SpeechAccessToken.Trim();
        var resourceId = SpeechResourceId.Trim();
        if (string.IsNullOrWhiteSpace(appId) || string.IsNullOrWhiteSpace(accessToken) || string.IsNullOrWhiteSpace(resourceId))
        {
            SetSpeechStatus(chinese
                ? "请先填写豆包语音 App ID、Access Token 并选择识别模型。"
                : "Enter the Doubao Voice App ID, Access Token, and recognition model first.", StatusKind.Error);
            return;
        }

        try
        {
            await DoubaoSpeechRecognitionService.TestConnectionAsync(appId, accessToken, resourceId, CancellationToken.None);
            SetSpeechStatus(chinese ? "豆包语音连接成功。" : "Doubao Voice connection successful.", StatusKind.Success);
        }
        catch (Exception exception)
        {
            SetSpeechStatus(chinese
                ? $"豆包语音连接失败：{DoubaoSpeechRecognitionService.FriendlyError(exception)}"
                : $"Doubao Voice connection failed: {DoubaoSpeechRecognitionService.FriendlyError(exception)}", StatusKind.Error);
        }
    }

    private void SavePreference(Action<AppPreferences> update)
    {
        update(_store.Data.Preferences);
        _store.ScheduleSave();
    }

    private void RefreshSpeechRecognitionEngines(string selectedId)
    {
        var chinese = LocalizationManager.Instance.IsChinese;
        SpeechRecognitionEngines.Clear();
        SpeechRecognitionEngines.Add(chinese ? "豆包流式语音识别 2.0" : "Doubao streaming speech 2.0");
        SpeechRecognitionEngines.Add(chinese ? "Windows 本地语音识别" : "Windows on-device speech");
        _speechRecognitionEngine = selectedId == "windows" ? SpeechRecognitionEngines[1] : SpeechRecognitionEngines[0];
        OnPropertyChanged(nameof(SpeechRecognitionEngine));
    }

    private static string DecodeLanguage(string value) => value.StartsWith("zh", StringComparison.OrdinalIgnoreCase) ? "简体中文" : "English";
    private static string DecodeTheme(string value) => value.ToLowerInvariant() switch { "light" => "Light", "system" => "System", _ => "Dark" };
    private static string DecodeScreenshotMode(string value) => value is "selectRegion" or "manualSelect" ? "Select region each time" : "Preset region";
    private static string EncodeScreenshotMode(string value) => value == "Select region each time" ? "manualSelect" : "presetRegion";

    private AIConfig CurrentConfig() => new(SelectedProvider.Provider, ApiUrl.Trim(), ApiKey.Trim(), SelectedModel.Trim());
}
