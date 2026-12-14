using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace InterviewAssistant.Services.Jomi;

/// <summary>Jomi's chat and panel text from shared/jomi/strings.json.</summary>
public sealed class JomiStrings
{
    private readonly Dictionary<string, string> _zh;
    private readonly Dictionary<string, string> _en;

    public JomiStrings(string json)
    {
        using var document = JsonDocument.Parse(json);
        _zh = Read(document.RootElement, "zh");
        _en = Read(document.RootElement, "en");
    }

    private static Dictionary<string, string> Read(JsonElement root, string language)
    {
        var result = new Dictionary<string, string>(StringComparer.Ordinal);
        if (root.TryGetProperty(language, out var table))
            foreach (var property in table.EnumerateObject()) result[property.Name] = property.Value.GetString() ?? "";
        return result;
    }

    public IReadOnlyCollection<string> Keys(bool chinese) => (chinese ? _zh : _en).Keys;

    public bool Has(string key) => _zh.ContainsKey(key) || _en.ContainsKey(key);

    public string Get(string key, bool chinese, params object[] args)
    {
        var table = chinese ? _zh : _en;
        if (!table.TryGetValue(key, out var value) && !_en.TryGetValue(key, out value)) value = key;
        for (var index = 0; index < args.Length; index++) value = value.Replace("{" + index + "}", args[index]?.ToString() ?? "", StringComparison.Ordinal);
        return value;
    }
}

public sealed record JomiErrorEntry(
    string Code,
    string WhereZh, string WhereEn,
    string CauseZh, string CauseEn,
    IReadOnlyList<string> StepsZh, IReadOnlyList<string> StepsEn,
    IReadOnlyList<string> Actions,
    string? HelpId)
{
    public string Where(bool chinese) => chinese ? WhereZh : WhereEn;
    public string Cause(bool chinese) => chinese ? CauseZh : CauseEn;
    public IReadOnlyList<string> Steps(bool chinese) => chinese ? StepsZh : StepsEn;
}

/// <summary>shared/jomi/errors.json, plus the mapping from app failures to catalog codes.</summary>
public sealed class JomiErrorCatalog
{
    private readonly Dictionary<string, JomiErrorEntry> _entries = new(StringComparer.Ordinal);

    public JomiErrorCatalog(string json)
    {
        using var document = JsonDocument.Parse(json);
        foreach (var item in document.RootElement.GetProperty("errors").EnumerateArray())
        {
            var code = item.GetProperty("code").GetString() ?? "";
            _entries[code] = new JomiErrorEntry(
                code,
                Text(item, "where", "zh"), Text(item, "where", "en"),
                Text(item, "cause", "zh"), Text(item, "cause", "en"),
                List(item.GetProperty("steps"), "zh"), List(item.GetProperty("steps"), "en"),
                item.TryGetProperty("actions", out var actions) ? actions.EnumerateArray().Select(value => value.GetString() ?? "").Where(value => value.Length > 0).ToList() : [],
                item.TryGetProperty("helpId", out var help) ? help.GetString() : null);
        }
    }

    private static string Text(JsonElement item, string property, string language) =>
        item.TryGetProperty(property, out var value) && value.TryGetProperty(language, out var text) ? text.GetString() ?? "" : "";

    private static List<string> List(JsonElement item, string language) =>
        item.TryGetProperty(language, out var list) ? list.EnumerateArray().Select(value => value.GetString() ?? "").ToList() : [];

    public IReadOnlyCollection<string> Codes => _entries.Keys;

    public JomiErrorEntry? Get(string? code) => code is not null && _entries.TryGetValue(code, out var entry) ? entry : null;

    /// <summary>401/403 → ai.401, 402/429 → ai.429, 5xx → ai.server. Other statuses are not explained.</summary>
    public static string? CodeForHttpStatus(int status) => status switch
    {
        401 or 403 => "ai.401",
        402 or 429 => "ai.429",
        >= 500 and <= 599 => "ai.server",
        _ => null,
    };

    /// <summary>Maps an AI request failure to a catalog code; null for cancellations and errors Jomi cannot explain.</summary>
    public static string? CodeForAIException(Exception error, bool cancelledByCaller)
    {
        if (cancelledByCaller) return null;
        switch (error)
        {
            case TaskCanceledException:
            case TimeoutException:
                return "ai.timeout";   // HttpClient's own timeout surfaces as TaskCanceledException
            case OperationCanceledException:
                return null;
            case HttpRequestException http when http.StatusCode is { } status:
                return CodeForHttpStatus((int)status);
            case HttpRequestException http:
                var match = Regex.Match(http.Message, @"\((\d{3})\)|HTTP (\d{3})");
                if (match.Success) return CodeForHttpStatus(int.Parse(match.Groups[1].Success ? match.Groups[1].Value : match.Groups[2].Value));
                return http.InnerException is SocketException or IOException || http.HttpRequestError is HttpRequestError.NameResolutionError or HttpRequestError.ConnectionError
                    ? "ai.timeout" : null;
            default:
                return null;
        }
    }
}

/// <param name="Setting">For a settings request: the setting key (jomi, capture, dock, theme, language).</param>
/// <param name="Value">The value the user asked for, or null when they only asked about it.</param>
public sealed record JomiIntent(string Id, string? Code = null, IReadOnlyList<string>? FallbackActions = null, string? Setting = null, string? Value = null)
{
    public static JomiIntent Help { get; } = new("help");
}

/// <summary>shared/jomi/intents.json: ordered keyword rules that run before help retrieval.</summary>
public sealed class JomiIntentRouter
{
    private sealed record Rule(string Id, bool Exact, IReadOnlyList<string> Patterns, Regex? Code, bool RequiresUnreadError, bool SkipWhenHow, bool NeedsAI, IReadOnlyList<string> FallbackActions,
        string? Setting, IReadOnlyList<(string Value, IReadOnlyList<string> Words)> Values);

    private readonly List<Rule> _rules = [];
    private readonly List<string> _howWords;
    private readonly List<string> _questionWords = [];
    private readonly List<string> _commandWords = [];

    public JomiIntentRouter(string json)
    {
        using var document = JsonDocument.Parse(json);
        var root = document.RootElement;
        _howWords = root.GetProperty("howWords").EnumerateArray().Select(value => value.GetString() ?? "").Where(value => value.Length > 0).ToList();
        if (root.TryGetProperty("settingWords", out var settingWords))
        {
            // Kept with their spaces: "will " must not match "willing".
            _questionWords = RawWords(settingWords, "question");
            _commandWords = RawWords(settingWords, "command");
        }
        foreach (var item in root.GetProperty("intents").EnumerateArray())
        {
            _rules.Add(new Rule(
                item.GetProperty("id").GetString() ?? "",
                Bool(item, "exact"),
                item.GetProperty("patterns").EnumerateArray().Select(value => JomiText.Normalize(value.GetString() ?? "")).Where(value => value.Length > 0).ToList(),
                item.TryGetProperty("codePattern", out var code) ? new Regex(code.GetString() ?? "$^", RegexOptions.CultureInvariant) : null,
                Bool(item, "requiresUnreadError"),
                Bool(item, "skipWhenHowQuestion"),
                Bool(item, "needsAI"),
                item.TryGetProperty("fallbackActions", out var actions) ? actions.EnumerateArray().Select(value => value.GetString() ?? "").ToList() : [],
                item.TryGetProperty("setting", out var setting) ? setting.GetString() : null,
                item.TryGetProperty("values", out var values) && values.ValueKind == JsonValueKind.Object
                    ? values.EnumerateObject().Select(value => (value.Name, (IReadOnlyList<string>)Words(item.GetProperty("values"), value.Name))).ToList()
                    : []));
        }
    }

    private static List<string> Words(JsonElement parent, string name) =>
        parent.TryGetProperty(name, out var list) && list.ValueKind == JsonValueKind.Array
            ? list.EnumerateArray().Select(value => value.GetString() ?? "").Select(JomiText.Normalize).Where(value => value.Length > 0).ToList()
            : [];

    private static List<string> RawWords(JsonElement parent, string name) =>
        parent.TryGetProperty(name, out var list) && list.ValueKind == JsonValueKind.Array
            ? list.EnumerateArray().Select(value => (value.GetString() ?? "").ToLowerInvariant()).Where(value => value.Length > 0).ToList()
            : [];

    /// <summary>The values a setting can take, in the order intents.json lists them.</summary>
    public IReadOnlyList<string> SettingValues(string setting) =>
        _rules.FirstOrDefault(rule => rule.Setting == setting)?.Values.Select(value => value.Value).ToList() ?? [];

    /// <summary>
    /// The value a settings request asks for: the value whose longest word appears in the text ("取消隐藏" beats "隐藏").
    /// Null when no value word appears, or when the text is only a question ("共享屏幕会被看到吗？").
    /// </summary>
    private string? WantedValue(Rule rule, string text)
    {
        if (rule.Values.Count == 0) return null;
        var lower = " " + JomiText.Normalize(text) + " ";
        var asking = _questionWords.Any(word => lower.Contains(word, StringComparison.Ordinal));
        var commanding = _commandWords.Any(word => lower.Contains(word, StringComparison.Ordinal));
        if (asking && !commanding) return null;
        string? best = null;
        var bestLength = 0;
        foreach (var (value, words) in rule.Values)
            foreach (var word in words)
                if (word.Length > bestLength && ContainsWord(lower, word)) { best = value; bestLength = word.Length; }
        return best;
    }

    private static bool Bool(JsonElement item, string name) => item.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.True;

    /// <summary>Lower-cased, trimmed, without trailing punctuation.</summary>
    public static string Clean(string text) => JomiText.Normalize(text).TrimEnd('?', '？', '!', '！', '.', '。', '~', '～', ',', '，', ' ');

    /// <summary>The request part of a message: its first line, up to a colon ("加到 Java 知识库：HashMap 是什么？" → "加到 Java 知识库").</summary>
    public static string Head(string text)
    {
        var head = text.Trim();
        var newline = head.IndexOf('\n');
        if (newline >= 0) head = head[..newline];
        for (var index = 0; index < head.Length; index++)
        {
            if (head[index] == '：' || (head[index] == ':' && !(index + 2 < head.Length && head[index + 1] == '/' && head[index + 2] == '/')))
                return index == 0 ? head : head[..index];
        }
        return head;
    }

    /// <summary>"How / where / why" in the request part only: pasted content may well contain "是什么".</summary>
    public bool IsHowQuestion(string text)
    {
        var padded = " " + Clean(Head(text)) + " ";
        return _howWords.Any(word => HasHowWord(padded, word));
    }

    /// <summary>English how-words need a word start: "show me" is not "how ".</summary>
    private static bool HasHowWord(string padded, string word)
    {
        if (word.Length == 0 || !char.IsAsciiLetter(word[0])) return padded.Contains(word, StringComparison.Ordinal);
        for (var i = padded.IndexOf(word, StringComparison.Ordinal); i >= 0; i = padded.IndexOf(word, i + 1, StringComparison.Ordinal))
            if (i == 0 || !char.IsAsciiLetterOrDigit(padded[i - 1])) return true;
        return false;
    }

    public JomiIntent Route(string text, bool hasUnreadError)
    {
        var clean = Clean(text);
        if (clean.Length == 0) return JomiIntent.Help;
        var how = IsHowQuestion(text);
        foreach (var rule in _rules)
        {
            if (rule.RequiresUnreadError && !hasUnreadError) continue;
            if (rule.SkipWhenHow && how) continue;
            var code = rule.Code?.Match(text) is { Success: true } found ? found.Value.ToUpperInvariant() : null;
            var matched = code is not null || (rule.Exact
                ? rule.Patterns.Contains(clean)
                : rule.Patterns.Any(pattern => Contains(clean, pattern)));
            if (matched) return new JomiIntent(rule.Id, code, rule.FallbackActions, rule.Setting, rule.Setting is null ? null : WantedValue(rule, text));
        }
        return JomiIntent.Help;
    }

    /// <summary>ASCII patterns must match whole words ("bug" not in "debug"); CJK patterns match anywhere.</summary>
    /// <summary>Like <see cref="Contains"/>, but only ASCII letters and digits break a word ("ai" matches in "ai模式").</summary>
    private static bool ContainsWord(string text, string word)
    {
        if (JomiText.ContainsCjk(word)) return text.Contains(word, StringComparison.Ordinal);
        static bool Ascii(char character) => character < 128 && char.IsLetterOrDigit(character);
        var index = 0;
        while ((index = text.IndexOf(word, index, StringComparison.Ordinal)) >= 0)
        {
            var before = index == 0 || !Ascii(text[index - 1]);
            var after = index + word.Length >= text.Length || !Ascii(text[index + word.Length]);
            if (before && after) return true;
            index++;
        }
        return false;
    }

    private static bool Contains(string text, string pattern)
    {
        if (JomiText.ContainsCjk(pattern)) return text.Contains(pattern, StringComparison.Ordinal);
        var index = 0;
        while ((index = text.IndexOf(pattern, index, StringComparison.Ordinal)) >= 0)
        {
            var before = index == 0 || !char.IsLetterOrDigit(text[index - 1]);
            var after = index + pattern.Length >= text.Length || !char.IsLetterOrDigit(text[index + pattern.Length]);
            if (before && after) return true;
            index++;
        }
        return false;
    }
}

/// <summary>Everything Jomi reads from shared/: help articles in both languages, strings, errors and intents.</summary>
public sealed class JomiBundle
{
    public required IReadOnlyList<HelpArticle> HelpZh { get; init; }
    public required IReadOnlyList<HelpArticle> HelpEn { get; init; }
    public required JomiStrings Strings { get; init; }
    public required JomiErrorCatalog Errors { get; init; }
    public required JomiIntentRouter Intents { get; init; }

    /// <param name="spec">Returns the text of shared/jomi/&lt;name&gt;.</param>
    /// <param name="help">Returns the texts of shared/help/&lt;lang&gt;/*.md.</param>
    public static JomiBundle Load(Func<string, string> spec, Func<string, IEnumerable<string>> help) => new()
    {
        HelpZh = help("zh").Select(HelpArticleParser.Parse).OfType<HelpArticle>().OrderBy(article => article.Id, StringComparer.Ordinal).ToList(),
        HelpEn = help("en").Select(HelpArticleParser.Parse).OfType<HelpArticle>().OrderBy(article => article.Id, StringComparer.Ordinal).ToList(),
        Strings = new JomiStrings(spec("strings.json")),
        Errors = new JomiErrorCatalog(spec("errors.json")),
        Intents = new JomiIntentRouter(spec("intents.json")),
    };

    /// <summary>No help, strings or rules: used when the bundled files cannot be read, so Jomi stays hidden instead of breaking the app.</summary>
    public static JomiBundle Empty() => Load(
        name => name switch
        {
            "errors.json" => """{"errors":[]}""",
            "intents.json" => """{"howWords":[],"intents":[]}""",
            _ => "{}",
        },
        _ => []);

    /// <summary>Loads from relative paths like "help/zh/ai-model.md" and "jomi/strings.json" (an online content package).</summary>
    public static JomiBundle LoadFromFiles(IReadOnlyDictionary<string, string> files) => Load(
        name => files.TryGetValue("jomi/" + name, out var text) ? text : throw new InvalidDataException("Missing jomi/" + name),
        language => files.Where(pair => pair.Key.StartsWith("help/" + language + "/", StringComparison.Ordinal) && pair.Key.EndsWith(".md", StringComparison.Ordinal))
            .OrderBy(pair => pair.Key, StringComparer.Ordinal).Select(pair => pair.Value));

    /// <summary>Loads from a checkout's shared/ folder (tests and development).</summary>
    public static JomiBundle LoadFromDirectory(string sharedDirectory) => Load(
        name => File.ReadAllText(Path.Combine(sharedDirectory, "jomi", name)),
        language => Directory.EnumerateFiles(Path.Combine(sharedDirectory, "help", language), "*.md").Order(StringComparer.Ordinal).Select(File.ReadAllText));
}
