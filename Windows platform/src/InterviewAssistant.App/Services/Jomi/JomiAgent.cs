using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace InterviewAssistant.Services.Jomi;

/// <summary>A clickable suggestion under a message: opens a help article, or sends a question.</summary>
public sealed class JomiSuggestion
{
    public string Label { get; set; } = "";
    public string? ArticleId { get; set; }
    public string? Query { get; set; }
}

/// <summary>A confirmation card. Nothing it describes happens until the user clicks its confirm button.</summary>
public sealed class JomiCard
{
    public string Kind { get; set; } = JomiCardKinds.Feedback;
    public string State { get; set; } = JomiCardStates.Draft;
    public string Issue { get; set; } = "";
    public bool IncludeLogs { get; set; } = true;
    public string? ResultCode { get; set; }
    public string? InterviewId { get; set; }
    public string? InterviewTitle { get; set; }
    public JomiInterviewDraft? InterviewDraft { get; set; }
    public bool CalendarSync { get; set; } = true;
    public bool HasConflict { get; set; }
    public List<JomiImportFilePreview>? ImportFiles { get; set; }
    public JomiImportPlan? ImportPlan { get; set; }
    public string? CompanyInfoMarkdown { get; set; }
    public string? SourceURL { get; set; }
    // kbText: pasted text for a knowledge base. KbTargetId null means "new knowledge base named KbNewName".
    public string? KbTargetId { get; set; }
    public string? KbNewName { get; set; }
    public string? KbEntryTitle { get; set; }
    public string? KbEntryContent { get; set; }
    public bool KbRecommended { get; set; }
    public bool KbBind { get; set; }
    // kbCreate: the name is KbNewName.
    public string? KbDescription { get; set; }
    /// <summary>interview: the text the draft was read from, so a follow-up ("是百度公司的") can refine it.</summary>
    public string? DraftSource { get; set; }
}

public static class JomiCardKinds
{
    public const string Feedback = "feedback";
    public const string Prepare = "prepare";
    public const string Interview = "interview";
    public const string KbImport = "kbImport";
    public const string CompanyInfo = "companyInfo";
    public const string KbText = "kbText";
    public const string KbCreate = "kbCreate";
}

public static class JomiCardStates
{
    public const string Draft = "draft";
    public const string Sending = "sending";
    public const string Sent = "sent";
    public const string Failed = "failed";
    public const string Cancelled = "cancelled";
    public const string Done = "done";
}

public static class JomiMoods
{
    public const string Idle = "idle";
    public const string Listen = "listen";
    public const string Think = "think";
    public const string Speak = "speak";
    public const string Success = "success";
    public const string Oops = "oops";
}

public sealed class JomiMessage
{
    public string Id { get; set; } = Guid.NewGuid().ToString("N");
    /// <summary>"user" or "jomi".</summary>
    public string Role { get; set; } = "jomi";
    public string Text { get; set; } = "";
    /// <summary>Source label, e.g. "Offline answer · Help: …".</summary>
    public string? Source { get; set; }
    public List<string> Actions { get; set; } = [];
    public List<JomiSuggestion> Suggestions { get; set; } = [];
    public JomiCard? Card { get; set; }
    /// <summary>Prefill for a feedback draft opened from this message (the unanswered question, or the error).</summary>
    public string? FeedbackPrefill { get; set; }
    /// <summary>Sprite mood when this message appears. Not persisted.</summary>
    [JsonIgnore] public string Mood { get; set; } = JomiMoods.Speak;
    public DateTimeOffset CreatedAt { get; set; } = DateTimeOffset.Now;
    /// <summary>What Jomi did to reach this reply ("理解你的意思：…", "请 AI 模型思考…"), shown folded under it.</summary>
    public List<string> Steps { get; set; } = [];
    public double? ThinkSeconds { get; set; }
    /// <summary>The live "thinking" bubble while Jomi works. Never saved.</summary>
    [JsonIgnore] public bool IsPending { get; set; }

    [JsonIgnore] public bool IsUser => Role == "user";

    public static JomiMessage User(string text) => new() { Role = "user", Text = text };
}

public sealed record JomiInterviewInfo(string Id, string Title, DateTime StartAt);

public sealed record JomiFeedbackInfo(string Code, string Status, string Issue, DateTimeOffset UpdatedAt);

/// <summary>What Jomi may know about the app when answering. Never API keys, logs or knowledge-base content.</summary>
public sealed class JomiContext
{
    public bool Chinese { get; init; }
    /// <summary>Online mode: an AI model is configured and the user has not switched Jomi to offline.</summary>
    public bool HasAI { get; init; }
    /// <summary>An AI model is configured (whether or not Jomi is in online mode).</summary>
    public bool AIConfigured { get; init; }
    /// <summary>"windows" or "macos": some setting names differ (taskbar / Dock).</summary>
    public string Platform { get; init; } = "windows";
    /// <summary>Current values of the settings Jomi may change (see <see cref="JomiAgent.Setting"/>). Missing keys are unsupported.</summary>
    public IReadOnlyDictionary<string, string> Settings { get; init; } = new Dictionary<string, string>();
    public string? UnreadErrorCode { get; init; }
    public string? UnreadErrorDetail { get; init; }
    public JomiInterviewInfo? Linked { get; init; }
    public IReadOnlyList<JomiInterviewInfo> Upcoming { get; init; } = [];
    public IReadOnlyList<JomiFeedbackInfo> Feedback { get; init; } = [];
    public DateTime Now { get; init; } = DateTime.Now;
}

/// <summary>Offline Jomi (phase 2): intent rules, help retrieval, error guide, feedback and prepare cards.</summary>
public sealed class JomiAgent
{
    private readonly JomiBundle _bundle;
    private readonly HelpRetriever _zh;
    private readonly HelpRetriever _en;

    public JomiAgent(JomiBundle bundle, Func<IReadOnlyList<string>, bool, float[][]?>? embed = null)
    {
        _bundle = bundle;
        _zh = new HelpRetriever(bundle.HelpZh, embed);
        _en = new HelpRetriever(bundle.HelpEn, embed);
    }

    public JomiBundle Bundle => _bundle;

    public string T(string key, bool chinese, params object[] args) => _bundle.Strings.Get(key, chinese, args);

    public HelpRetriever Help(bool chinese) => chinese ? _zh : _en;

    public string ActionLabel(string action, bool chinese)
    {
        if (ParseSettingAction(action) is { } setting) return T("setting.button", chinese, SettingValueLabel(setting.Key, setting.Value, chinese));
        // "open_kb:<id>" / "open_interview:<id>": one label per kind.
        var colon = action.IndexOf(':');
        if (colon > 0 && action[..colon] is "open_kb" or "open_interview") return T("action." + action[..colon], chinese);
        return T("action." + action, chinese);
    }

    // ───────────── Settings ─────────────

    public const string SettingActionPrefix = "set_setting:";

    public static string SettingAction(string key, string value) => SettingActionPrefix + key + ":" + value;

    /// <summary>"set_setting:capture:on" → (capture, on); null for other actions.</summary>
    public static (string Key, string Value)? ParseSettingAction(string action)
    {
        if (!action.StartsWith(SettingActionPrefix, StringComparison.Ordinal)) return null;
        var parts = action[SettingActionPrefix.Length..].Split(':');
        return parts.Length == 2 && parts[0].Length > 0 && parts[1].Length > 0 ? (parts[0], parts[1]) : null;
    }

    public string SettingName(string key, JomiContext context) =>
        key == "dock"
            ? T("setting.dock.name", context.Chinese, T("platform.dock." + context.Platform, context.Chinese))
            : T("setting." + key + ".name", context.Chinese);

    public string SettingValueLabel(string key, string value, bool chinese) => T("setting.value." + key + "." + value, chinese);

    /// <summary>True when the action is a known setting with a known value.</summary>
    public bool IsValidSetting(string key, string value) => _bundle.Intents.SettingValues(key).Contains(value);

    private string SettingNote(string key, string value, JomiContext context)
    {
        var noteKey = "setting.note." + key + "." + value;
        return _bundle.Strings.Has(noteKey) ? "\n\n" + T(noteKey, context.Chinese, T("platform.dock." + context.Platform, context.Chinese)) : "";
    }

    /// <summary>
    /// Reply to "hide the prompt board when I share my screen", "switch to dark mode", "go offline"…
    /// Nothing changes here: a change is offered as a button (set_setting:key:value) the user clicks.
    /// </summary>
    public JomiMessage Setting(string key, string? wanted, string text, JomiContext context)
    {
        var chinese = context.Chinese;
        if (!context.Settings.TryGetValue(key, out var current)) return AnswerHelp(text, context);
        var values = _bundle.Intents.SettingValues(key);
        var other = values.FirstOrDefault(value => value != current) ?? current;
        var name = SettingName(key, context);
        if (wanted is not null && !values.Contains(wanted)) wanted = null;
        if (key == "jomi" && (wanted ?? other) == "online" && wanted != current && !context.AIConfigured)
            return new JomiMessage { Text = T("mode.needsAPI", chinese), Actions = ["open_settings:api"] };
        if (wanted is null)
            return new JomiMessage
            {
                Text = T("setting.status", chinese, name, SettingValueLabel(key, current, chinese)) + SettingNote(key, current, context),
                Actions = [SettingAction(key, other)],
            };
        if (wanted == current)
            return new JomiMessage { Text = T("setting.already", chinese, name, SettingValueLabel(key, current, chinese)) + SettingNote(key, current, context), Mood = JomiMoods.Success };
        return new JomiMessage
        {
            Text = T("setting.confirm", chinese, name, SettingValueLabel(key, current, chinese), SettingValueLabel(key, wanted, chinese)),
            Actions = [SettingAction(key, wanted)],
            Mood = JomiMoods.Listen,
        };
    }

    /// <summary>Confirmation after the app applied a setting the user clicked.</summary>
    public JomiMessage SettingApplied(string key, string value, JomiContext context) => new()
    {
        Text = T("setting.done", context.Chinese, SettingName(key, context), SettingValueLabel(key, value, context.Chinese)) + SettingNote(key, value, context),
        Mood = JomiMoods.Success,
    };

    public JomiMessage Welcome(JomiContext context)
    {
        if (context.UnreadErrorCode is not null && _bundle.Errors.Get(context.UnreadErrorCode) is not null)
        {
            var explained = ExplainError(context.UnreadErrorCode, context.UnreadErrorDetail, context);
            explained.Text = T("welcome.error", context.Chinese) + "\n\n" + explained.Text;
            return explained;
        }
        var next = context.Linked ?? context.Upcoming.FirstOrDefault(item => item.StartAt >= context.Now && item.StartAt <= context.Now.AddDays(7));
        var message = new JomiMessage
        {
            Text = next is null
                ? T("welcome.default", context.Chinese)
                : T("welcome.upcoming", context.Chinese, When(next.StartAt, context), next.Title),
            Suggestions = QuickReplies(context, next is not null),
        };
        return message;
    }

    public List<JomiSuggestion> QuickReplies(JomiContext context, bool interviewFirst)
    {
        var keys = interviewFirst
            ? new[] { "quick.prepare", "quick.upcoming", "quick.ai", "quick.feedback" }
            : new[] { "quick.ai", "quick.resume", "quick.schedule", "quick.screenshot", "quick.feedback" };
        return keys.Select(key => new JomiSuggestion { Label = T(key, context.Chinese), Query = T(key, context.Chinese) }).ToList();
    }

    public JomiMessage Respond(string text, JomiContext context)
    {
        var chinese = context.Chinese;
        var intent = _bundle.Intents.Route(text, context.UnreadErrorCode is not null);
        if (intent.Setting is { } setting) return Setting(setting, intent.Value, text, context);
        switch (intent.Id)
        {
            case "greeting":
                return new JomiMessage { Text = T("greeting", chinese), Suggestions = QuickReplies(context, context.Linked is not null) };
            case "thanks":
                return new JomiMessage { Text = T("thanks", chinese), Mood = JomiMoods.Success };
            case "feedback_status":
                return FeedbackStatus(intent.Code, context);
            case "error_explain":
                return context.UnreadErrorCode is { } code ? ExplainError(code, context.UnreadErrorDetail, context) : new JomiMessage { Text = T("error.none", chinese) };
            case "feedback":
                return FeedbackDraft(FeedbackIssueFrom(text, context), context);
            case "schedule_list":
                return ScheduleList(context);
            case "prepare":
                return Prepare(context);
            default:
                if (intent.FallbackActions is { Count: > 0 } && intent.Id.StartsWith("ai_", StringComparison.Ordinal))
                    return NeedsAI(intent.FallbackActions, context);
                return AnswerHelp(text, context);
        }
    }

    /// <summary>An online-only request while offline: offer to go online (when a model is set up) and the manual route.</summary>
    public JomiMessage NeedsAI(IEnumerable<string> fallbackActions, JomiContext context) => context.AIConfigured
        ? new JomiMessage { Text = T("needsAI.offline", context.Chinese), Actions = [SettingAction("jomi", "online"), .. fallbackActions] }
        : new JomiMessage { Text = T("needsAI", context.Chinese), Actions = ["open_settings:api", .. fallbackActions] };

    public JomiMessage AnswerHelp(string text, JomiContext context)
    {
        var result = Help(context.Chinese).Search(text);
        if (result.Answer is { } article) return Article(article, context);
        if (result.Suggestions.Count > 0)
        {
            return new JomiMessage
            {
                Text = T("didyoumean", context.Chinese),
                Suggestions = result.Suggestions.Select(item => new JomiSuggestion { Label = item.Title, ArticleId = item.Id }).ToList(),
                Actions = ["feedback_draft"],
                FeedbackPrefill = text.Trim(),
                Mood = JomiMoods.Speak,
            };
        }
        return new JomiMessage { Text = T("nomatch", context.Chinese), Actions = ["feedback_draft"], FeedbackPrefill = text.Trim(), Mood = JomiMoods.Oops };
    }

    public JomiMessage? ArticleById(string id, JomiContext context) =>
        Help(context.Chinese).Find(id) is { } article ? Article(article, context) : null;

    public JomiMessage Article(HelpArticle article, JomiContext context) => new()
    {
        Text = article.Body,
        Source = T("source.help", context.Chinese, article.Title),
        Actions = [.. article.Actions.Where(action => action != "feedback_draft" || article.Id == "feedback")],
    };

    public JomiMessage ExplainError(string code, string? detail, JomiContext context)
    {
        var chinese = context.Chinese;
        var entry = _bundle.Errors.Get(code);
        if (entry is null) return new JomiMessage { Text = T("error.none", chinese) };
        var text = new StringBuilder();
        text.Append("**").Append(T("error.title", chinese, entry.Where(chinese))).Append("**\n\n");
        text.Append(T("error.cause", chinese)).Append(chinese ? "：" : ": ").Append(entry.Cause(chinese)).Append("\n\n");
        text.Append(T("error.steps", chinese)).Append(chinese ? "：" : ":").Append('\n');
        var steps = entry.Steps(chinese);
        for (var index = 0; index < steps.Count; index++) text.Append(index + 1).Append(". ").Append(steps[index]).Append('\n');
        var actions = entry.Actions.Select(action => action == "feedback_draft" ? "feedback_report" : action).ToList();
        return new JomiMessage
        {
            Text = text.ToString().TrimEnd(),
            Source = T("source.error", chinese, T("error.code", chinese, code)),
            Actions = actions,
            FeedbackPrefill = T("feedback.errorPrefix", chinese, entry.Where(chinese), code) + (string.IsNullOrWhiteSpace(detail) ? "" : "\n" + Truncate(detail.Trim(), 300)),
            Mood = JomiMoods.Oops,
        };
    }

    public JomiMessage FeedbackDraft(string issue, JomiContext context) => new()
    {
        Text = T("feedback.intro", context.Chinese),
        Card = new JomiCard { Kind = JomiCardKinds.Feedback, Issue = issue, IncludeLogs = true },
        Mood = JomiMoods.Listen,
    };

    /// <summary>The user's message minus the request itself; empty when it was only "I want to give feedback".</summary>
    public string FeedbackIssueFrom(string text, JomiContext context)
    {
        var clean = JomiIntentRouter.Clean(text);
        var significant = clean.Count(character => char.IsLetterOrDigit(character));
        var trimmed = text.Trim();
        if (significant <= 8 || _bundle.Strings.Get("quick.feedback", true) == trimmed || _bundle.Strings.Get("quick.feedback", false) == trimmed)
            return context.UnreadErrorCode is { } code && _bundle.Errors.Get(code) is { } entry
                ? T("feedback.errorPrefix", context.Chinese, entry.Where(context.Chinese), code)
                : "";
        return trimmed;
    }

    public JomiMessage FeedbackStatus(string? code, JomiContext context)
    {
        var chinese = context.Chinese;
        if (code is not null)
        {
            var record = context.Feedback.FirstOrDefault(item => string.Equals(item.Code, code, StringComparison.OrdinalIgnoreCase));
            if (record is null) return new JomiMessage { Text = T("feedback.status.notFound", chinese, code), Actions = ["open_settings:feedback"] };
            return new JomiMessage { Text = T("feedback.status.title", chinese) + "\n" + FeedbackLine(record, chinese), Actions = ["open_settings:feedback"] };
        }
        if (context.Feedback.Count == 0) return new JomiMessage { Text = T("feedback.status.none", chinese), Actions = ["feedback_draft"] };
        var lines = context.Feedback.OrderByDescending(item => item.UpdatedAt).Take(3).Select(item => "- " + FeedbackLine(item, chinese));
        return new JomiMessage { Text = T("feedback.status.title", chinese) + "\n" + string.Join("\n", lines), Actions = ["open_settings:feedback"] };
    }

    public string StatusLabel(string status, bool chinese) => status switch
    {
        "review" => T("status.review", chinese),
        "resolved" => T("status.resolved", chinese),
        _ => T("status.new", chinese),
    };

    private string FeedbackLine(JomiFeedbackInfo record, bool chinese) =>
        T("feedback.status.line", chinese, "`" + record.Code + "`", StatusLabel(record.Status, chinese), Truncate(record.Issue.ReplaceLineEndings(" "), 40));

    public JomiMessage ScheduleList(JomiContext context)
    {
        var chinese = context.Chinese;
        var upcoming = context.Upcoming.Where(item => item.StartAt >= context.Now.AddHours(-2)).OrderBy(item => item.StartAt).Take(5).ToList();
        if (upcoming.Count == 0) return new JomiMessage { Text = T("schedule.none", chinese), Actions = ["open_page:schedule"] };
        var lines = upcoming.Select(item => "- " + item.Title + " · " + When(item.StartAt, context));
        return new JomiMessage { Text = T("schedule.list", chinese) + "\n" + string.Join("\n", lines), Actions = ["open_page:schedule"] };
    }

    public JomiMessage Prepare(JomiContext context)
    {
        if (context.Linked is not { } linked) return new JomiMessage { Text = T("prepare.none", context.Chinese), Actions = ["open_page:schedule"] };
        return new JomiMessage
        {
            Text = T("prepare.confirm", context.Chinese, linked.Title),
            Card = new JomiCard { Kind = JomiCardKinds.Prepare, InterviewId = linked.Id, InterviewTitle = linked.Title },
            Mood = JomiMoods.Listen,
        };
    }

    /// <summary>"今天 14:00", "明天 09:30", "3 天后" — relative to <see cref="JomiContext.Now"/>.</summary>
    public string When(DateTime start, JomiContext context)
    {
        var chinese = context.Chinese;
        var time = start.ToString("HH:mm", CultureInfo.InvariantCulture);
        var days = (start.Date - context.Now.Date).Days;
        if (start < context.Now) return T("time.passed", chinese);
        return days switch
        {
            0 => T("time.today", chinese, time),
            1 => T("time.tomorrow", chinese, time),
            _ => T("time.days", chinese, days),
        };
    }

    private static string Truncate(string value, int maximum) => value.Length <= maximum ? value : value[..maximum] + "…";
}

/// <summary>Local chat history: JSON next to the app data, at most <see cref="Limit"/> messages, never uploaded.</summary>
public static class JomiConversationStore
{
    public const int Limit = 200;
    private static readonly JsonSerializerOptions Options = new() { WriteIndented = false };

    public static List<JomiMessage> Load(string path)
    {
        try
        {
            if (!File.Exists(path)) return [];
            var messages = JsonSerializer.Deserialize<List<JomiMessage>>(File.ReadAllText(path), Options) ?? [];
            foreach (var message in messages.Where(item => item.Card?.State == JomiCardStates.Sending)) message.Card!.State = JomiCardStates.Failed;
            return Trim(messages);
        }
        catch
        {
            return [];
        }
    }

    public static void Save(string path, IEnumerable<JomiMessage> messages)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            var temporary = path + ".tmp";
            File.WriteAllText(temporary, JsonSerializer.Serialize(Trim(messages.ToList()), Options));
            File.Move(temporary, path, overwrite: true);
        }
        catch
        {
            // Chat history is a convenience: never let a write failure reach the UI.
        }
    }

    public static List<JomiMessage> Trim(List<JomiMessage> messages) =>
        messages.Count <= Limit ? messages : messages.Skip(messages.Count - Limit).ToList();
}

/// <summary>Placement of the sprite and the chat panel inside the content area (coordinates relative to that area).</summary>
public static class JomiLayout
{
    public const double SpriteSize = 78;
    public const double EdgeMargin = 18;
    public const double DragThreshold = 5;
    public const double PanelGap = 12;
    public const double PanelMargin = 16;
    public const double CompactWidth = 390;
    public const double CompactMaxHeight = 600;
    public const double ExpandedMaxWidth = 760;

    public readonly record struct Rect(double X, double Y, double Width, double Height)
    {
        public double Right => X + Width;
        public double Bottom => Y + Height;
    }

    /// <summary>Sprite position for a saved side and vertical ratio (0 = top, 1 = bottom of the free range).</summary>
    public static Rect Sprite(bool right, double ratio, double areaWidth, double areaHeight)
    {
        var x = right ? Math.Max(EdgeMargin, areaWidth - EdgeMargin - SpriteSize) : EdgeMargin;
        var range = Math.Max(0, areaHeight - 2 * EdgeMargin - SpriteSize);
        var y = EdgeMargin + Math.Clamp(double.IsFinite(ratio) ? ratio : 1, 0, 1) * range;
        return new Rect(x, y, SpriteSize, SpriteSize);
    }

    /// <summary>Where a released sprite snaps: nearest left/right edge, keeping its height. Returns (right, ratio).</summary>
    public static (bool Right, double Ratio) Snap(double x, double y, double areaWidth, double areaHeight)
    {
        var right = x + SpriteSize / 2 >= areaWidth / 2;
        var range = Math.Max(1, areaHeight - 2 * EdgeMargin - SpriteSize);
        return (right, Math.Clamp((y - EdgeMargin) / range, 0, 1));
    }

    /// <summary>Panel next to the sprite on the side with more room, bottom aligned with it, kept inside the area.</summary>
    public static Rect Panel(Rect sprite, bool expanded, double areaWidth, double areaHeight)
    {
        var roomLeft = sprite.X - PanelGap - PanelMargin;
        var roomRight = areaWidth - sprite.Right - PanelGap - PanelMargin;
        var toLeft = roomLeft >= roomRight;
        var room = Math.Max(0, toLeft ? roomLeft : roomRight);
        var maxHeight = Math.Max(160, areaHeight - 2 * PanelMargin);
        var width = expanded ? Math.Min(ExpandedMaxWidth, room) : Math.Min(CompactWidth, room);
        width = Math.Max(Math.Min(300, areaWidth - 2 * PanelMargin), width);
        var height = expanded ? maxHeight : Math.Min(CompactMaxHeight, maxHeight);
        var x = toLeft ? sprite.X - PanelGap - width : sprite.Right + PanelGap;
        x = Math.Clamp(x, PanelMargin, Math.Max(PanelMargin, areaWidth - PanelMargin - width));
        var y = expanded ? PanelMargin : sprite.Bottom - height;
        y = Math.Clamp(y, PanelMargin, Math.Max(PanelMargin, areaHeight - PanelMargin - height));
        return new Rect(x, y, width, height);
    }
}
