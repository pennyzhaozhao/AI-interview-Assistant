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

    private static InvalidDataException Error(string message) => new(message);
    private sealed class ImportEnvelope { public List<JomiImportAssignment> Assignments { get; set; } = []; }
}
