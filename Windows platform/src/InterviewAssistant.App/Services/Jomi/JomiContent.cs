using System.IO;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace InterviewAssistant.Services.Jomi;

/// <summary>
/// Jomi's help articles and spec as served by the support Worker (GET /v1/jomi/content), so answers can change
/// without a new app release. The bundled copy is always the fallback.
/// </summary>
public sealed partial class JomiContentPackage
{
    /// <summary>The package layout this app understands. The Worker answers 404 for other formats.</summary>
    public const int Format = 1;
    public const int MaxBytes = 4 * 1024 * 1024;

    private static readonly string[] SpecFiles = ["jomi/strings.json", "jomi/errors.json", "jomi/intents.json"];

    private JomiContentPackage(string version, IReadOnlyDictionary<string, string> files, string json)
    {
        Version = version;
        Files = files;
        Json = json;
    }

    public string Version { get; }
    public IReadOnlyDictionary<string, string> Files { get; }
    /// <summary>The original text, stored as the local cache.</summary>
    public string Json { get; }

    [GeneratedRegex("^[A-Za-z0-9._-]{1,64}$")]
    private static partial Regex VersionPattern();

    [GeneratedRegex("^help/(zh|en)/[A-Za-z0-9._-]+\\.md$")]
    private static partial Regex HelpPath();

    /// <summary>Reads a package; throws <see cref="InvalidDataException"/> when it is not one this app can use.</summary>
    public static JomiContentPackage Parse(string json)
    {
        if (json.Length > MaxBytes) throw new InvalidDataException("Jomi content is too large.");
        using var document = JsonDocument.Parse(json);
        var root = document.RootElement;
        if (!root.TryGetProperty("format", out var format) || format.ValueKind != JsonValueKind.Number || format.GetInt32() != Format)
            throw new InvalidDataException("Unsupported Jomi content format.");
        var version = root.TryGetProperty("version", out var value) ? value.GetString() ?? "" : "";
        if (!VersionPattern().IsMatch(version)) throw new InvalidDataException("Invalid Jomi content version.");
        if (!root.TryGetProperty("files", out var list) || list.ValueKind != JsonValueKind.Object) throw new InvalidDataException("Jomi content has no files.");
        var files = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var file in list.EnumerateObject())
        {
            // Only the paths the app reads; anything else is ignored.
            if (file.Value.ValueKind != JsonValueKind.String) continue;
            if (HelpPath().IsMatch(file.Name) || SpecFiles.Contains(file.Name)) files[file.Name] = file.Value.GetString() ?? "";
        }
        return new JomiContentPackage(version, files, json);
    }

    /// <summary>Builds the bundle and checks it can replace <paramref name="bundled"/>; throws when it cannot.</summary>
    public JomiBundle ToBundle(JomiBundle bundled)
    {
        var bundle = JomiBundle.LoadFromFiles(Files);
        if (bundle.HelpZh.Count == 0 || bundle.HelpEn.Count == 0) throw new InvalidDataException("Jomi content has no help articles.");
        // Every text this app version shows must still exist, in both languages.
        foreach (var chinese in new[] { true, false })
        {
            var keys = bundle.Strings.Keys(chinese).ToHashSet(StringComparer.Ordinal);
            var missing = bundled.Strings.Keys(chinese).FirstOrDefault(key => !keys.Contains(key));
            if (missing is not null) throw new InvalidDataException("Jomi content is missing the text \"" + missing + "\".");
        }
        return bundle;
    }

    /// <summary>Builds a package from a shared/ folder (tests; the Worker builds the same layout).</summary>
    public static string BuildJson(string sharedDirectory, string version)
    {
        var files = new SortedDictionary<string, string>(StringComparer.Ordinal);
        foreach (var language in new[] { "zh", "en" })
            foreach (var path in Directory.EnumerateFiles(Path.Combine(sharedDirectory, "help", language), "*.md"))
                files[$"help/{language}/{Path.GetFileName(path)}"] = File.ReadAllText(path).Replace("\r\n", "\n");
        foreach (var name in SpecFiles)
            files[name] = File.ReadAllText(Path.Combine(sharedDirectory, name)).Replace("\r\n", "\n");
        return JsonSerializer.Serialize(new { format = Format, version, files });
    }
}

/// <summary>
/// Downloads newer Jomi content and keeps the last good copy on this device. Sends nothing about the user:
/// a plain GET with If-None-Match. Every failure leaves the current content in place.
/// </summary>
public sealed class JomiContentUpdater
{
    public static readonly TimeSpan MinInterval = TimeSpan.FromMinutes(10);

    private readonly Uri _endpoint;
    private readonly string _cachePath;
    private readonly JomiBundle _bundled;
    private readonly Func<HttpMessageHandler> _handler;
    private readonly Func<DateTimeOffset> _clock;
    private readonly Action<string>? _log;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private DateTimeOffset _lastCheck = DateTimeOffset.MinValue;

    public JomiContentUpdater(Uri endpoint, string cacheDirectory, JomiBundle bundled, Func<HttpMessageHandler>? handler = null,
        Func<DateTimeOffset>? clock = null, Action<string>? log = null)
    {
        _endpoint = endpoint;
        _cachePath = Path.Combine(cacheDirectory, "jomi-content.json");
        _bundled = bundled;
        _handler = handler ?? (() => new HttpClientHandler());
        _clock = clock ?? (() => DateTimeOffset.Now);
        _log = log;
    }

    /// <summary>Version of the downloaded content in use, or null while the bundled copy is used.</summary>
    public string? CurrentVersion { get; private set; }

    /// <summary>The content downloaded earlier, if it is still usable with this app; null otherwise.</summary>
    public JomiBundle? LoadCached()
    {
        try
        {
            if (!File.Exists(_cachePath)) return null;
            var package = JomiContentPackage.Parse(File.ReadAllText(_cachePath));
            var bundle = package.ToBundle(_bundled);
            CurrentVersion = package.Version;
            return bundle;
        }
        catch (Exception error)
        {
            _log?.Invoke("Jomi content cache ignored: " + error.Message);
            return null;
        }
    }

    /// <summary>
    /// Asks the Worker for newer content (at most every <see cref="MinInterval"/> unless forced).
    /// Returns the new bundle, or null when nothing changed or anything failed.
    /// </summary>
    public async Task<JomiBundle?> CheckAsync(bool force = false, CancellationToken cancellationToken = default)
    {
        if (!await _gate.WaitAsync(0, cancellationToken)) return null;   // a check is already running
        try
        {
            var now = _clock();
            if (!force && now - _lastCheck < MinInterval) return null;
            _lastCheck = now;

            using var client = new HttpClient(_handler(), disposeHandler: true) { Timeout = TimeSpan.FromSeconds(15) };
            using var request = new HttpRequestMessage(HttpMethod.Get, _endpoint);
            request.Headers.UserAgent.ParseAdd("Jomi");
            if (CurrentVersion is { } version) request.Headers.TryAddWithoutValidation("If-None-Match", $"\"{version}\"");
            using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellationToken);
            if (response.StatusCode == HttpStatusCode.NotModified || !response.IsSuccessStatusCode) return null;
            if (response.Content.Headers.ContentLength > JomiContentPackage.MaxBytes) return null;
            var json = await ReadLimitedAsync(response.Content, cancellationToken);
            if (json is null) return null;

            var package = JomiContentPackage.Parse(json);
            if (package.Version == CurrentVersion) return null;
            var bundle = package.ToBundle(_bundled);
            Save(package.Json);
            CurrentVersion = package.Version;
            _log?.Invoke("Jomi content updated to " + package.Version + ".");
            return bundle;
        }
        catch (Exception error) when (error is not OperationCanceledException || !cancellationToken.IsCancellationRequested)
        {
            _log?.Invoke("Jomi content check failed: " + error.Message);
            return null;
        }
        finally
        {
            _gate.Release();
        }
    }

    private static async Task<string?> ReadLimitedAsync(HttpContent content, CancellationToken cancellationToken)
    {
        await using var stream = await content.ReadAsStreamAsync(cancellationToken);
        using var buffer = new MemoryStream();
        var chunk = new byte[81920];
        int read;
        while ((read = await stream.ReadAsync(chunk, cancellationToken)) > 0)
        {
            buffer.Write(chunk, 0, read);
            if (buffer.Length > JomiContentPackage.MaxBytes) return null;
        }
        return Encoding.UTF8.GetString(buffer.GetBuffer(), 0, (int)buffer.Length);
    }

    private void Save(string json)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(_cachePath)!);
        var temporary = _cachePath + ".tmp";
        File.WriteAllText(temporary, json);
        File.Move(temporary, _cachePath, overwrite: true);
    }
}
