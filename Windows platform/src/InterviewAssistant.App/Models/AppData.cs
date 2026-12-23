namespace InterviewAssistant.Models;

public sealed class AppData
{
    public int SchemaVersion { get; set; } = 2;
    public WorkspaceDraft Workspace { get; set; } = new();
    public AppPreferences Preferences { get; set; } = new();
    public Dictionary<string, ProviderSettings> ProviderSettings { get; set; } = new(StringComparer.OrdinalIgnoreCase);
    public List<KnowledgeBaseModel> KnowledgeBases { get; set; } = [];
    public List<InterviewSessionModel> Sessions { get; set; } = [];
    public List<ScheduledInterviewModel> ScheduledInterviews { get; set; } = [];
}

public sealed class WorkspaceDraft
{
    public string Role { get; set; } = "";
    public string JobDescription { get; set; } = "";
    public string CompanyName { get; set; } = "";
    public string CompanyWebsite { get; set; } = "";
    public string CompanyNotes { get; set; } = "";
    public HashSet<Guid> ActiveKnowledgeBaseIds { get; set; } = [];
}

public sealed class AppPreferences
{
    public Guid? CurrentScheduledInterviewId { get; set; }
    /// <summary>Jomi sprite edge ("right" or "left") and vertical position (0 = top, 1 = bottom).</summary>
    public string JomiSide { get; set; } = "right";
    public double JomiVerticalRatio { get; set; } = 1;
    public bool JomiExpanded { get; set; }
    public bool JomiAIFilePrivacyShown { get; set; }
    /// <summary>The user switched Jomi to offline: no AI calls even when a model is configured.</summary>
    public bool JomiOffline { get; set; }
    public string Language { get; set; } = "en";
    public string Theme { get; set; } = "dark";
    public string Provider { get; set; } = AIProvider.DeepSeek.ToString();
    public string MockInterviewLanguage { get; set; } = "followApp";
    public string InterviewerLanguage { get; set; } = "followApp";
    public bool TranslateEnglishQuestions { get; set; }
    public string QuestionTranslationSource { get; set; } = "en";
    public string QuestionTranslationTarget { get; set; } = "zh-Hans";
    /// <summary>Default language used for coding questions. Shared with the prompt-board picker.</summary>
    public string CodeLanguage { get; set; } = "python";
    public bool HidePrompterFromCapture { get; set; } = true;
    public bool HideTaskbarIconDuringInterview { get; set; }
    public bool ShowShortcutHintDuringInterview { get; set; } = false;
    public bool ShortcutHintDefaultOffMigrated { get; set; }
    /// <summary>Seconds the floating answer stays visible; 0 keeps it visible.</summary>
    public double FloatingTextHideSeconds { get; set; } = 5;
    /// <summary>Floating-answer font size in device-independent pixels.</summary>
    public double FloatingTextFontSize { get; set; } = 22;
    public string ScreenshotMode { get; set; } = "presetRegion";
    public string ScreenshotHotkey { get; set; } = "Ctrl+Shift+S";
    public double ScreenshotRegionX { get; set; }
    public double ScreenshotRegionY { get; set; }
    public double ScreenshotRegionWidth { get; set; }
    public double ScreenshotRegionHeight { get; set; }
    public bool ScreenshotRegionUsesPhysicalPixels { get; set; }
    public string SpeechRecognitionEngine { get; set; } = "volcano";
    public string PrompterAudioMode { get; set; } = "SystemAudio";
    public string PrompterBackgroundColor { get; set; } = "#000000";
    public string PrompterFontColor { get; set; } = "#FFFFFF";
    public double PrompterBackgroundOpacity { get; set; } = 0.91;
    public double PrompterFontSize { get; set; } = 16;
    public double PrompterWidth { get; set; } = 600;
    public double PrompterHeight { get; set; } = 240;
    public List<string> PrompterRecentBackgroundColors { get; set; } = [];
    public List<string> PrompterRecentFontColors { get; set; } = [];
    public string SpeechResourceId { get; set; } = "volc.seedasr.sauc.duration";
    /// <summary>0…1, higher is stricter when deciding whether a speaker is the candidate (macOS default 0.5).</summary>
    public double SpeakerRecognitionSensitivity { get; set; } = 0.5;
    /// <summary>Resume upload: "ask" each time, always "ai" (Markdown + summary + skills + projects) or "raw" (original text only).</summary>
    public string ResumeAIProcessing { get; set; } = ResumeAIModes.Ask;
    /// <summary>Microphone mode: drop transcripts that read like the candidate's own answer. off / relaxed / standard / strict.</summary>
    public string SpeechContentFilterLevel { get; set; } = "strict";
    /// <summary>Seconds of silence that end an interviewer turn before the AI answers (macOS default 3.5).</summary>
    public double SpeechTurnEndPauseSeconds { get; set; } = 3.5;
    /// <summary>Transcribe the candidate microphone into a bounded, session-only follow-up context. System audio remains the only answer trigger.</summary>
    public bool CaptureCandidateAnswerContext { get; set; }
    /// <summary>Model lists last fetched from each provider (key: AIProvider name), newest first.</summary>
    public Dictionary<string, List<string>> FetchedModels { get; set; } = [];
    public Dictionary<string, DateTimeOffset> FetchedModelsAt { get; set; } = [];
    // Prompter shortcuts (Settings › Keyboard Shortcuts). The screenshot shortcut is ScreenshotHotkey above.
    public string HotkeyScrollUp { get; set; } = "Ctrl+Up";
    public string HotkeyScrollDown { get; set; } = "Ctrl+Down";
    public string HotkeyPreviousQuestion { get; set; } = "Ctrl+Left";
    public string HotkeyNextQuestion { get; set; } = "Ctrl+Right";
    public string HotkeyAnswerNewQuestion { get; set; } = "Ctrl+N";
    public string HotkeyDeleteScreenshot { get; set; } = "Ctrl+Back";
    public string HotkeySubmitScreenshots { get; set; } = "Ctrl+Enter";
    public string HotkeyCycleAudioMode { get; set; } = "Ctrl+Shift+A";
    public string HotkeyFloatingTextLighter { get; set; } = "Ctrl+Shift+[";
    public string HotkeyFloatingTextDarker { get; set; } = "Ctrl+Shift+]";
    public string HotkeyExitDualDeviceMode { get; set; } = "Ctrl+Alt+Shift+X";
}

public static class ResumeAIModes
{
    public const string Ask = "ask";
    public const string AI = "ai";
    public const string Raw = "raw";

    /// <summary>Raised when the choice changes (from the upload dialog or Settings).</summary>
    public static event Action? Changed;

    public static void NotifyChanged() => Changed?.Invoke();
}

public sealed class ProviderSettings
{
    public string ApiUrl { get; set; } = "";
    public string Model { get; set; } = "";
}

public sealed class KnowledgeBaseModel
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "";
    public string Description { get; set; } = "";
    public DateTimeOffset CreatedAt { get; set; } = DateTimeOffset.Now;
    public DateTimeOffset UpdatedAt { get; set; } = DateTimeOffset.Now;
    public List<KnowledgeEntryModel> Entries { get; set; } = [];
    /// <summary>Skills for this role; extracted from the resume by AI and editable by the user.</summary>
    public List<string> Skills { get; set; } = [];
    /// <summary>The user's own answer preferences for this role, appended to the system prompt.</summary>
    public string CustomInstructions { get; set; } = "";
}

public sealed class KnowledgeEntryModel
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Title { get; set; } = "";
    public string Content { get; set; } = "";
    public string Source { get; set; } = "manual";
    /// <summary>"resume", "project" (GitHub repository) or "material". Empty for data saved by older versions.</summary>
    public string Kind { get; set; } = "";
    /// <summary>AI summary (resume / project). Content keeps the full original text (Markdown for resumes).</summary>
    public string Summary { get; set; } = "";
    /// <summary>Short metadata line, e.g. "Python · ★ 12" for a GitHub project.</summary>
    public string Meta { get; set; } = "";
    public bool IsEnabled { get; set; } = true;
    public DateTimeOffset CreatedAt { get; set; } = DateTimeOffset.Now;
    public DateTimeOffset UpdatedAt { get; set; } = DateTimeOffset.Now;
}

public sealed class InterviewSessionModel
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Title { get; set; } = "";
    public string Role { get; set; } = "";
    public string Context { get; set; } = "";
    public List<Guid> ActiveKnowledgeBaseIds { get; set; } = [];
    public string Kind { get; set; } = "formal";
    public int OverallScore { get; set; }
    public string SummaryFeedback { get; set; } = "";
    public string StrengthsText { get; set; } = "";
    public string ImprovementsText { get; set; } = "";
    public DateTimeOffset StartedAt { get; set; } = DateTimeOffset.Now;
    public DateTimeOffset? EndedAt { get; set; }
    public DateTimeOffset UpdatedAt { get; set; } = DateTimeOffset.Now;
    public Guid? ScheduledInterviewId { get; set; }
    public List<ConversationTurnModel> Turns { get; set; } = [];
}

public enum ScheduledInterviewStatus { Pending, Completed, AwaitingResult, Passed, Failed, Offer, Withdrawn }
public enum ScheduledInterviewMode { Online, Offline }
public enum ScheduledInterviewCreator { User, Jomi }

public sealed class ScheduledInterviewModel
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Company { get; set; } = "";
    public string Role { get; set; } = "";
    public string Round { get; set; } = "一面";
    public DateTimeOffset StartAt { get; set; } = DateTimeOffset.Now;
    public int DurationMinutes { get; set; } = 60;
    public ScheduledInterviewMode Mode { get; set; } = ScheduledInterviewMode.Online;
    public string Location { get; set; } = "";
    public ScheduledInterviewStatus Status { get; set; } = ScheduledInterviewStatus.Pending;
    public List<Guid> KnowledgeBaseIds { get; set; } = [];
    public string JobDescription { get; set; } = "";
    public string CompanyInfo { get; set; } = "";
    public string Notes { get; set; } = "";
    public bool CalendarSyncEnabled { get; set; } = true;
    public string? CalendarEventId { get; set; }
    public ScheduledInterviewCreator CreatedBy { get; set; } = ScheduledInterviewCreator.User;
    public DateTimeOffset CreatedAt { get; set; } = DateTimeOffset.Now;
    public DateTimeOffset UpdatedAt { get; set; } = DateTimeOffset.Now;
}

public sealed class ConversationTurnModel
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Question { get; set; } = "";
    public string Answer { get; set; } = "";
    public string Category { get; set; } = "";
    public string Feedback { get; set; } = "";
    public string SuggestedAnswer { get; set; } = "";
    public int Score { get; set; }
    public string SpeakerLabel { get; set; } = "unknown";
    public string? ScreenshotPath { get; set; }
    public List<string> ScreenshotPaths { get; set; } = [];
    public DateTimeOffset CreatedAt { get; set; } = DateTimeOffset.Now;
}

public enum AIProvider
{
    Ollama,
    DeepSeek,
    OpenAI,
    Claude,
    Gemini,
    Volcano
}

public sealed record ProviderDefinition(
    AIProvider Provider,
    string DisplayName,
    string DefaultUrl,
    string DefaultModel,
    IReadOnlyList<string> Models,
    bool RequiresApiKey)
{
    public override string ToString() => DisplayName;
}

public static class ProviderCatalog
{
    public static IReadOnlyList<ProviderDefinition> All { get; } =
    [
        new(AIProvider.Ollama, "Ollama local", "http://localhost:11434/v1", "qwen2.5:7b", ["qwen2.5:7b", "llama3.1:8b", "qwen2.5:14b"], false),
        new(AIProvider.DeepSeek, "DeepSeek", "https://api.deepseek.com", "deepseek-flash", ["deepseek-flash", "deepseek-v4-pro"], true),
        new(AIProvider.OpenAI, "OpenAI / ChatGPT", "https://api.openai.com/v1", "gpt-4.1-mini", ["gpt-4.1-mini", "gpt-4.1", "gpt-4o-mini", "gpt-4o"], true),
        new(AIProvider.Claude, "Claude (Anthropic)", "https://api.anthropic.com/v1/messages", "claude-sonnet-4-5", ["claude-sonnet-4-5", "claude-opus-4-1", "claude-haiku-4-5"], true),
        new(AIProvider.Gemini, "Gemini", "https://generativelanguage.googleapis.com/v1beta", "gemini-2.0-flash", ["gemini-2.0-flash", "gemini-2.5-pro"], true),
        new(AIProvider.Volcano, "Volcano Ark", "https://ark.cn-beijing.volces.com/api/v3", "doubao-seed-1-8-251228", ["doubao-seed-1-8-251228", "doubao-seed-1-6-250615"], true)
    ];

    public static ProviderDefinition Get(AIProvider provider) => All.First(item => item.Provider == provider);
}

public sealed record AIConfig(AIProvider Provider, string ApiUrl, string ApiKey, string Model);

public static class KnowledgeEntryKinds
{
    public const string Resume = "resume";
    public const string Project = "project";
    public const string Material = "material";
    public const string QuestionBank = "questionBank";

    /// <summary>Kind of an entry, inferring it for entries saved before kinds existed.</summary>
    public static string Of(KnowledgeEntryModel entry)
    {
        if (!string.IsNullOrWhiteSpace(entry.Kind)) return entry.Kind;
        return entry.Source.Contains("github.com/", StringComparison.OrdinalIgnoreCase) ? Project : Material;
    }

    public static KnowledgeEntryModel Clone(KnowledgeEntryModel entry) => new()
    {
        Title = entry.Title,
        Content = entry.Content,
        Source = entry.Source,
        Kind = Of(entry),
        Summary = entry.Summary,
        Meta = entry.Meta,
        IsEnabled = entry.IsEnabled
    };
}
