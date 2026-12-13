using System.Text;

namespace InterviewAssistant.Services.Jomi;

/// <summary>One article from shared/help/&lt;lang&gt;/*.md.</summary>
public sealed record HelpArticle(
    string Id,
    string Title,
    IReadOnlyList<string> Questions,
    IReadOnlyList<string> Keywords,
    IReadOnlyList<string> Actions,
    string Body);

public static class HelpArticleParser
{
    /// <summary>Reads the small front-matter subset the help files use (see shared/jomi/README.md). Null when malformed.</summary>
    public static HelpArticle? Parse(string text)
    {
        var normalized = text.Replace("\r\n", "\n").TrimStart('﻿');
        if (!normalized.StartsWith("---\n", StringComparison.Ordinal)) return null;
        var end = normalized.IndexOf("\n---", 4, StringComparison.Ordinal);
        if (end < 0) return null;
        var header = normalized[4..end];
        var bodyStart = normalized.IndexOf('\n', end + 4);
        var body = bodyStart < 0 ? "" : normalized[(bodyStart + 1)..].Trim();

        string id = "", title = "";
        var questions = new List<string>();
        var keywords = new List<string>();
        var actions = new List<string>();
        string? listKey = null;
        foreach (var raw in header.Split('\n'))
        {
            var line = raw.TrimEnd();
            if (line.Length == 0) continue;
            var trimmed = line.TrimStart();
            if (trimmed.StartsWith("- ", StringComparison.Ordinal) && listKey == "questions")
            {
                var value = trimmed[2..].Trim();
                if (value.Length > 0) questions.Add(value);
                continue;
            }
            var colon = line.IndexOf(':');
            if (colon <= 0) continue;
            var key = line[..colon].Trim();
            var rest = line[(colon + 1)..].Trim();
            listKey = null;
            switch (key)
            {
                case "id": id = rest; break;
                case "title": title = rest; break;
                case "questions": listKey = "questions"; break;
                case "keywords": keywords.AddRange(SplitList(rest)); break;
                case "actions": actions.AddRange(SplitList(rest)); break;
            }
        }
        if (id.Length == 0 || title.Length == 0) return null;
        return new HelpArticle(id, title, questions, keywords, actions, body);
    }

    private static IEnumerable<string> SplitList(string value) =>
        value.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
}

/// <summary>Tokens for offline matching: CJK character bigrams and Latin words, without filler words.</summary>
public static class JomiText
{
    // Question words, pronouns and particles: they say nothing about which feature is meant.
    private const string StopChars = "怎么吗呢吧啊呀了的我你他她它是在和与或要想可以这那哪个些什如何为样请嘛哦嗯";

    private static readonly HashSet<string> StopWords = new(StringComparer.Ordinal)
    {
        "i", "me", "my", "mine", "the", "a", "an", "to", "do", "does", "did", "is", "are", "was", "be", "am", "how", "what", "where",
        "why", "which", "who", "can", "could", "would", "should", "will", "it", "its", "in", "on", "of", "for", "and", "or", "with",
        "this", "that", "you", "your", "there", "have", "has", "please", "jomi", "app", "use", "using", "want", "need", "get", "any",
        "some", "not", "no", "dont", "doesnt", "isnt", "cant", "won't", "wont", "from", "at", "by", "if", "so", "just", "about", "up",
        "set", "make", "anything",
    };

    public static bool IsCjk(char value) => value is >= '㐀' and <= '鿿' or >= '豈' and <= '﫿';

    public static string Normalize(string text) => text.Trim().ToLowerInvariant();

    public static HashSet<string> Tokens(string text)
    {
        var tokens = new HashSet<string>(StringComparer.Ordinal);
        var lower = Normalize(text);
        var segment = new StringBuilder();
        var word = new StringBuilder();

        void FlushSegment()
        {
            if (segment.Length == 1) tokens.Add(segment.ToString());
            for (var index = 0; index + 1 < segment.Length; index++) tokens.Add(segment.ToString(index, 2));
            segment.Clear();
        }
        void FlushWord()
        {
            if (word.Length == 0) return;
            var value = word.ToString().Trim('.', '+', '#', '-');
            word.Clear();
            if (value.Length == 0 || StopWords.Contains(value)) return;
            tokens.Add(Stem(value));
        }

        foreach (var character in lower)
        {
            if (IsCjk(character))
            {
                FlushWord();
                if (StopChars.Contains(character)) FlushSegment();
                else segment.Append(character);
            }
            else if (char.IsLetterOrDigit(character) || character is '.' or '+' or '#' or '\'')
            {
                FlushSegment();
                if (character != '\'') word.Append(character);
            }
            else
            {
                FlushSegment();
                FlushWord();
            }
        }
        FlushSegment();
        FlushWord();
        return tokens;
    }

    /// <summary>Very small English stemmer: enough that "files"/"file", "settings"/"setting" meet.</summary>
    private static string Stem(string value)
    {
        if (value.Length > 4 && value.EndsWith("ies", StringComparison.Ordinal)) return value[..^3] + "y";
        if (value.Length > 3 && value.EndsWith('s') && !value.EndsWith("ss", StringComparison.Ordinal)) return value[..^1];
        return value;
    }

    public static bool ContainsCjk(string text) => text.Any(IsCjk);
}

public sealed record HelpMatch(HelpArticle Article, double Score);

/// <summary>Result of a help search: a confident answer, or up to three "did you mean" suggestions, or neither.</summary>
public sealed record HelpSearchResult(HelpArticle? Answer, IReadOnlyList<HelpArticle> Suggestions);

/// <summary>
/// Offline help retrieval. Lexical matching decides on its own; when it is not confident and the local embedding
/// model is available, the semantic ranking fills the "did you mean" list. No threshold depends on the model.
/// </summary>
public sealed class HelpRetriever
{
    public const double AnswerThreshold = 0.45;
    public const double SuggestThreshold = 0.18;
    /// <summary>e5 cosine needed before semantic-only suggestions are shown (scores cluster high for this model).</summary>
    public const double SemanticSuggestFloor = 0.80;

    private sealed record Prepared(HelpArticle Article, List<HashSet<string>> Units, HashSet<string> All, List<string> CjkKeywords, List<HashSet<string>> LatinKeywords);

    private readonly List<Prepared> _articles;
    private readonly Func<IReadOnlyList<string>, bool, float[][]?>? _embed;
    private readonly object _vectorLock = new();
    private float[][]? _articleVectors;

    /// <param name="embed">Optional: embeds texts (bool = as queries) with the local model, or returns null when unavailable.</param>
    public HelpRetriever(IEnumerable<HelpArticle> articles, Func<IReadOnlyList<string>, bool, float[][]?>? embed = null)
    {
        _embed = embed;
        _articles = articles.Select(article =>
        {
            var units = new List<HashSet<string>> { JomiText.Tokens(article.Title) };
            units.AddRange(article.Questions.Select(JomiText.Tokens));
            var all = new HashSet<string>(units.SelectMany(unit => unit), StringComparer.Ordinal);
            foreach (var keyword in article.Keywords) all.UnionWith(JomiText.Tokens(keyword));
            var cjk = article.Keywords.Where(JomiText.ContainsCjk).Select(JomiText.Normalize).ToList();
            var latin = article.Keywords.Where(keyword => !JomiText.ContainsCjk(keyword)).Select(JomiText.Tokens).Where(set => set.Count > 0).ToList();
            return new Prepared(article, units, all, cjk, latin);
        }).ToList();
    }

    public IReadOnlyList<HelpArticle> Articles => _articles.Select(item => item.Article).ToList();

    public HelpArticle? Find(string id) => _articles.FirstOrDefault(item => item.Article.Id == id)?.Article;

    /// <summary>Lexical scores, best first.</summary>
    public IReadOnlyList<HelpMatch> Rank(string query)
    {
        var tokens = JomiText.Tokens(query);
        var normalized = JomiText.Normalize(query);
        if (tokens.Count == 0) return [];
        return _articles
            .Select(item => new HelpMatch(item.Article, Score(item, tokens, normalized)))
            .OrderByDescending(match => match.Score)
            .ToList();
    }

    private static double Score(Prepared item, HashSet<string> query, string normalized)
    {
        var best = 0.0;
        foreach (var unit in item.Units)
        {
            if (unit.Count == 0) continue;
            var shared = unit.Count(query.Contains);
            best = Math.Max(best, 2.0 * shared / (unit.Count + query.Count));
        }
        var coverage = (double)query.Count(item.All.Contains) / query.Count;
        var hits = item.CjkKeywords.Count(keyword => keyword.Length >= 2 && normalized.Contains(keyword, StringComparison.Ordinal))
                 + item.LatinKeywords.Count(keyword => keyword.All(query.Contains));
        return 0.55 * best + 0.3 * coverage + Math.Min(0.3, 0.12 * hits);
    }

    public HelpSearchResult Search(string query)
    {
        var ranked = Rank(query);
        if (ranked.Count > 0)
        {
            var top = ranked[0];
            var second = ranked.Count > 1 ? ranked[1].Score : 0;
            if (top.Score >= AnswerThreshold && (top.Score >= 0.7 || second < top.Score * 0.85))
                return new HelpSearchResult(top.Article, []);
        }

        var suggestions = ranked.Where(match => match.Score >= SuggestThreshold).Take(3).Select(match => match.Article).ToList();
        if (suggestions.Count < 3)
        {
            foreach (var article in SemanticRank(query))
            {
                if (suggestions.Count >= 3) break;
                if (!suggestions.Contains(article)) suggestions.Add(article);
            }
        }
        return new HelpSearchResult(null, suggestions);
    }

    /// <summary>Articles by cosine similarity to the query, only those above <see cref="SemanticSuggestFloor"/>. Empty without a model.</summary>
    private IEnumerable<HelpArticle> SemanticRank(string query)
    {
        if (_embed is null || string.IsNullOrWhiteSpace(query)) return [];
        try
        {
            float[][]? vectors;
            lock (_vectorLock)
            {
                _articleVectors ??= _embed(_articles.Select(item => "passage: " + item.Article.Title + "\n" + string.Join("\n", item.Article.Questions)).ToList(), false);
                vectors = _articleVectors;
            }
            var queryVector = _embed([query], true)?.FirstOrDefault();
            if (vectors is null || queryVector is null || vectors.Length != _articles.Count) return [];
            return _articles
                .Select((item, index) => (item.Article, Score: Cosine(vectors[index], queryVector)))
                .Where(pair => pair.Score >= SemanticSuggestFloor)
                .OrderByDescending(pair => pair.Score)
                .Select(pair => pair.Article)
                .ToList();
        }
        catch
        {
            return [];
        }
    }

    private static double Cosine(float[] left, float[] right)
    {
        if (left.Length != right.Length || left.Length == 0) return 0;
        double dot = 0, a = 0, b = 0;
        for (var index = 0; index < left.Length; index++)
        {
            dot += left[index] * right[index];
            a += left[index] * left[index];
            b += right[index] * right[index];
        }
        return a == 0 || b == 0 ? 0 : dot / Math.Sqrt(a * b);
    }
}
