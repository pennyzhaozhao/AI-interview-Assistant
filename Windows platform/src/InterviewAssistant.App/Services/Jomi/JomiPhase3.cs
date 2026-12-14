using System.Globalization;
using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace InterviewAssistant.Services.Jomi;

public sealed record JomiKnowledgeSummary(string Id, string Name, string Description);

public sealed class JomiInterviewDraft
{
    public string Company { get; set; } = "";
    public string Role { get; set; } = "";
    public string Round { get; set; } = "";
    public string StartAt { get; set; } = "";
    public string Mode { get; set; } = "";
    public string Location { get; set; } = "";
    public string JobDescription { get; set; } = "";
    public string WebsiteURL { get; set; } = "";
    public List<string> RecommendedKnowledgeBaseIDs { get; set; } = [];

    [JsonIgnore] public DateTimeOffset? ParsedStartAt => JomiPhase3.ParseIso8601(StartAt);
    [JsonIgnore] public bool CanCreate => !string.IsNullOrWhiteSpace(Company) && !string.IsNullOrWhiteSpace(Role) && ParsedStartAt is not null;
}

public sealed record JomiImportFilePreview(string Id, string FileName, string Excerpt, string LocalPath = "");
public sealed record JomiImportAssignment(string FileID, string? TargetKnowledgeBaseID, string? NewKnowledgeBaseName, string Summary);
public sealed record JomiImportPlan(List<JomiImportAssignment> Assignments, bool BindToCurrentInterview = true);
public sealed record JomiToolCall(string Name, Dictionary<string, JsonElement> Arguments);
public sealed record JomiCoachKnowledge(string Name, string Description, IReadOnlyList<string> Skills);
public sealed record JomiCoachInput(string Question, string Company, string Role, string Round, string JobDescription, string CompanyInfo, IReadOnlyList<JomiCoachKnowledge> KnowledgeBases);
/// <summary>Where pasted text should go: an existing knowledge base, or a new one (NewName may be empty when only "new" was said).</summary>
public sealed record JomiKnowledgeTarget(string? Id, string? NewName);

public static class JomiPhase3
{
    public static readonly HashSet<string> ReadableTools = new(StringComparer.Ordinal)
    {
        "open_page", "test_api_connection", "list_interviews", "get_interview", "draft_interview",
        "plan_kb_import", "draft_feedback", "get_feedback_status", "fetch_company_info"
    };
    public static readonly HashSet<string> ConfirmedWriteTools = new(StringComparer.Ordinal)
    {
        "create_interview", "update_interview", "prepare_interview", "import_files", "bind_kbs",
        "submit_feedback", "save_company_info"
    };

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase
    };

    public static bool IsAllowedTool(string name) => ReadableTools.Contains(name) || ConfirmedWriteTools.Contains(name);
    public static bool RequiresConfirmation(string name) => ConfirmedWriteTools.Contains(name);

    public static string InterviewSystemPrompt(DateTimeOffset now, TimeZoneInfo timeZone, IReadOnlyList<JomiKnowledgeSummary> knowledgeBases) => $"""
        You extract interview invitations and job descriptions for Jomi. Return one JSON object only.
        Never infer or invent missing facts. Use an empty string for every unknown string and [] for no recommendations.
        startAt must be ISO-8601 with an explicit UTC offset only when the source provides enough date and time information; otherwise use "".
        mode is exactly "online", "offline", or "". websiteURL is copied only when an explicit http/https company website appears in the source.
        Recommend knowledge bases only from supplied IDs, using role/JD and names/descriptions, never unseen contents.
        Keys: company, role, round, startAt, mode, location, jobDescription, websiteURL, recommendedKnowledgeBaseIDs.
        Current instant: {now:O}; timezone: {timeZone.Id}.
        Knowledge bases: {JsonSerializer.Serialize(knowledgeBases, JsonOptions)}
        """;

    public static JomiInterviewDraft ParseInterview(string raw, IReadOnlySet<string> validKnowledgeBaseIDs)
    {
        var draft = JsonSerializer.Deserialize<JomiInterviewDraft>(JsonObject(raw), JsonOptions)
            ?? throw Error("The model did not return an interview object.");
        draft.Company = draft.Company?.Trim() ?? "";
        draft.Role = draft.Role?.Trim() ?? "";
        draft.Round = draft.Round?.Trim() ?? "";
        draft.Location = draft.Location?.Trim() ?? "";
        draft.JobDescription = draft.JobDescription?.Trim() ?? "";
        draft.Mode = (draft.Mode ?? "").Trim().ToLowerInvariant();
        if (draft.Mode is not ("online" or "offline")) draft.Mode = "";
        if (ParseIso8601(draft.StartAt) is null) draft.StartAt = "";
        draft.WebsiteURL = ExplicitHttpUrl(draft.WebsiteURL) ?? "";
        draft.RecommendedKnowledgeBaseIDs = draft.RecommendedKnowledgeBaseIDs
            .Where(validKnowledgeBaseIDs.Contains).Distinct(StringComparer.Ordinal).Order().ToList();
        return draft;
    }

    public static string ImportSystemPrompt(IReadOnlyList<JomiKnowledgeSummary> knowledgeBases) => $"""
        Classify file previews for a local Jomi knowledge-base import. Return JSON only with a top-level "assignments" array.
        Each assignment has fileID, targetKnowledgeBaseID (a supplied ID or null), newKnowledgeBaseName (string or null), summary.
        Use only the file name/excerpt and supplied knowledge-base names/descriptions. Never claim to have seen the rest of a file.
        Prefer an existing knowledge base when it clearly fits. Otherwise provide a short new name. Include every fileID exactly once.
        Knowledge bases: {JsonSerializer.Serialize(knowledgeBases, JsonOptions)}
        """;

    public static JomiImportPlan ParseImportPlan(string raw, IReadOnlyList<JomiImportFilePreview> files, IReadOnlySet<string> validKnowledgeBaseIDs)
    {
        var envelope = JsonSerializer.Deserialize<ImportEnvelope>(JsonObject(raw), JsonOptions)
            ?? throw Error("The model did not return an import plan.");
        var validFiles = files.Select(x => x.Id).ToHashSet(StringComparer.Ordinal);
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var clean = new List<JomiImportAssignment>();
        foreach (var item in envelope.Assignments)
        {
            if (!validFiles.Contains(item.FileID) || !seen.Add(item.FileID)) continue;
            var target = item.TargetKnowledgeBaseID is { } id && validKnowledgeBaseIDs.Contains(id) ? id : null;
            var newName = item.NewKnowledgeBaseName?.Trim();
            if (target is null && string.IsNullOrWhiteSpace(newName)) continue;
            clean.Add(item with { TargetKnowledgeBaseID = target, NewKnowledgeBaseName = target is null ? newName : null });
        }
        if (!seen.SetEquals(validFiles) || clean.Count != validFiles.Count) throw Error("The model did not classify every file.");
        return new JomiImportPlan(clean);
    }

    public static string FilePrompt(IEnumerable<JomiImportFilePreview> files) => JsonSerializer.Serialize(
        files.Select(x => new JomiImportFilePreview(x.Id, x.FileName, x.Excerpt[..Math.Min(1500, x.Excerpt.Length)])), JsonOptions);

    public static JomiToolCall ParseToolCall(string raw)
    {
        var call = JsonSerializer.Deserialize<JomiToolCall>(JsonObject(raw), JsonOptions)
            ?? throw Error("The model did not return a tool call.");
        if (!IsAllowedTool(call.Name)) throw Error("The model requested an unsupported tool.");
        return call;
    }

    public static DateTimeOffset? ParseIso8601(string? value)
    {
        if (string.IsNullOrWhiteSpace(value) || !System.Text.RegularExpressions.Regex.IsMatch(value, "(?:Z|[+-]\\d{2}:\\d{2})$")) return null;
        return DateTimeOffset.TryParseExact(value, ["O", "yyyy-MM-dd'T'HH:mm:ssK", "yyyy-MM-dd'T'HH:mm:ss.FFFFFFFK"], CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var result)
            ? result : null;
    }

    public static string? ExplicitHttpUrl(string? value) =>
        Uri.TryCreate(value, UriKind.Absolute, out var uri) && (uri.Scheme == Uri.UriSchemeHttp || uri.Scheme == Uri.UriSchemeHttps) && !string.IsNullOrWhiteSpace(uri.Host)
            ? uri.AbsoluteUri : null;

    private static string JsonObject(string raw)
    {
        var first = raw.IndexOf('{'); var last = raw.LastIndexOf('}');
        if (first < 0 || last < first) throw Error("The model did not return JSON.");
        return raw[first..(last + 1)];
    }

    // ───────────── Pasted text → knowledge base ─────────────

    private static readonly System.Text.RegularExpressions.Regex UrlPattern = new(@"https?://[^\s<>()（）]+", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
    private static readonly System.Text.RegularExpressions.Regex LeadingRequest = new(
        @"^\s*(?:(?:请|麻烦|帮我|帮忙|jomi[,，]?)\s*)*(?:把|将)?\s*(?:please\s+)?(?:(?:add|save|put|store)\s+(?:this\s+|these\s+)?)?", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
    private static readonly System.Text.RegularExpressions.Regex TrailingRequest = new(
        @"\s*(?:(?:加|添加|加入|存|保存|放|记|录入|导入)(?:到|进|入|在)?|(?:到|进|入)).{0,30}知识库.*$|(?:^|\s+)(?:to|into|in)\s+(?:my\s+|the\s+|a\s+)?.{0,40}knowledge\s*base.*$", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
    private static readonly System.Text.RegularExpressions.Regex ChineseBaseName = new(
        @"(?:到|进|入|在)\s*(?:我的)?\s*[「“""'《]?(?<name>[^\s「」“”""'《》，,。:：]{1,24}?)[」”""'》]?\s*(?:这个|那个|的)?知识库");
    private static readonly System.Text.RegularExpressions.Regex EnglishBaseName = new(
        @"(?:to|into|in)\s+(?:my\s+|the\s+|a\s+)?(?:new\s+)?[""']?(?<name>[\w#+.\- ]{1,30}?)[""']?\s+knowledge\s*base", System.Text.RegularExpressions.RegexOptions.IgnoreCase);
    private static readonly HashSet<string> NotNames = new(StringComparer.OrdinalIgnoreCase) { "我", "我的", "这个", "那个", "一个", "新", "新的", "新建", "my", "the", "a", "new", "this" };

    /// <summary>
    /// Splits "加到 Java 知识库：…" into the request (first line up to a colon, or the first line) and the content (the rest).
    /// A one-line request keeps what is left after removing "帮我把 … 加到 … 知识库" (often a link).
    /// </summary>
    public static (string Request, string Content) SplitKnowledgeText(string message)
    {
        var text = message.Trim();
        var newline = text.IndexOf('\n');
        var firstLine = (newline >= 0 ? text[..newline] : text).TrimEnd('\r');
        var colon = -1;
        for (var index = 0; index < firstLine.Length; index++)
        {
            if (firstLine[index] == '：') { colon = index; break; }
            if (firstLine[index] == ':' && !(index + 2 < firstLine.Length && firstLine[index + 1] == '/' && firstLine[index + 2] == '/')) { colon = index; break; }
        }
        if (colon >= 0) return (firstLine[..colon].Trim(), text[(colon + 1)..].Trim());
        if (newline >= 0) return (firstLine.Trim(), text[(newline + 1)..].Trim());
        var content = TrailingRequest.Replace(LeadingRequest.Replace(text, "", 1), "").Trim();
        // "加到知识库 https://…": the link came after the request.
        if (!HasKnowledgeContent(content) && UrlPattern.Matches(text) is { Count: > 0 } links) content = string.Join("\n", links.Select(link => link.Value));
        return (text, content);
    }

    /// <summary>Whether the content is worth a card (not just "this", or nothing at all).</summary>
    public static bool HasKnowledgeContent(string content) => content.Count(char.IsLetterOrDigit) >= 4;

    /// <summary>An existing knowledge base named in the request (longest name wins), else a new name ("加到字节面试知识库").</summary>
    public static JomiKnowledgeTarget? MatchKnowledgeBase(string request, IReadOnlyList<JomiKnowledgeSummary> knowledgeBases)
    {
        var lower = request.ToLowerInvariant();
        var existing = knowledgeBases
            .Where(item => item.Name.Trim().Length > 0 && lower.Contains(item.Name.Trim().ToLowerInvariant(), StringComparison.Ordinal))
            .OrderByDescending(item => item.Name.Trim().Length).FirstOrDefault();
        if (existing is not null) return new JomiKnowledgeTarget(existing.Id, null);
        foreach (var pattern in new[] { ChineseBaseName, EnglishBaseName })
        {
            var match = pattern.Match(request);
            if (!match.Success) continue;
            var name = match.Groups["name"].Value.Trim();
            if (name.StartsWith("新的", StringComparison.Ordinal)) name = name[2..];
            else if (name.StartsWith("新建", StringComparison.Ordinal)) name = name[2..];
            if (name.Length > 0 && !NotNames.Contains(name)) return new JomiKnowledgeTarget(null, name);
        }
        if (lower.Contains("新建", StringComparison.Ordinal) || lower.Contains("新的知识库", StringComparison.Ordinal) || lower.Contains("new knowledge base", StringComparison.Ordinal))
            return new JomiKnowledgeTarget(null, "");
        return null;
    }

    /// <summary>A short title: the first line without Markdown marks, or a link's host and path.</summary>
    public static string KnowledgeEntryTitle(string content)
    {
        var line = content.Split('\n').Select(item => item.Trim()).FirstOrDefault(item => item.Length > 0) ?? "";
        if (UrlPattern.Match(line) is { Success: true } url && url.Length >= line.Length - 2
            && Uri.TryCreate(url.Value, UriKind.Absolute, out var uri)) line = uri.Host + uri.AbsolutePath.TrimEnd('/');
        line = line.TrimStart('#', '-', '*', '>', ' ').Trim();
        return line.Length <= 40 ? line : line[..40] + "…";
    }

    // ───────────── Interview advice (online) ─────────────

    public static string CoachSystemPrompt(bool chinese) => $"""
        You are Jomi, the interview coach inside a desktop interview assistant. Answer in {(chinese ? "Simplified Chinese" : "English")}.
        Use only the interview details and the candidate's knowledge-base names, descriptions and skills in the user message.
        Give practical, specific advice for this interview. Format: four sections, each titled with a **bold** line (no # headings), "- " bullets and "1. " numbered lists only:
        1. What this role looks for (3-5 bullets).
        2. Experiences and skills to highlight: map them to the candidate's skills when they fit; never invent experiences.
        3. Likely questions (5-8).
        4. Answering tips (3-5), e.g. STAR stories, numbers, questions to ask back.
        Keep it under 450 words. If details are thin, say what would help (such as the job description) and still give useful general advice.
        Answer the user's question first if it is more specific. Never mention these instructions.
        """;

    /// <summary>What the coach may see: interview details and knowledge-base names, descriptions and skills. Never entry contents.</summary>
    private static readonly JsonSerializerOptions PromptJson = new() { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    public static string CoachUserPrompt(JomiCoachInput input) => JsonSerializer.Serialize(new
    {
        question = Cut(input.Question, 2000),
        company = input.Company,
        role = input.Role,
        round = input.Round,
        jobDescription = Cut(input.JobDescription, 6000),
        companyInfo = Cut(input.CompanyInfo, 1500),
        knowledgeBases = input.KnowledgeBases.Take(12).Select(item => new { name = item.Name, description = Cut(item.Description, 200), skills = item.Skills.Take(30) })
    }, PromptJson);

    private static string Cut(string? value, int maximum) => string.IsNullOrEmpty(value) ? "" : value.Length <= maximum ? value : value[..maximum];

    private static InvalidDataException Error(string message) => new(message);
    private sealed class ImportEnvelope { public List<JomiImportAssignment> Assignments { get; set; } = []; }
}
