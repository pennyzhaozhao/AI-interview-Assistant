using System.Net;
using System.Net.Http;
using System.Text.Json;
using System.Text.Json.Nodes;
using InterviewAssistant.Services.Jomi;

namespace InterviewAssistant.Rag.Tests;

public sealed class JomiContentTests : IDisposable
{
    private static readonly Uri Endpoint = new("https://jomi.test/v1/jomi/content?format=1");
    private readonly string _cache = Path.Combine(Path.GetTempPath(), "jomi-content-tests-" + Guid.NewGuid().ToString("N"));
    private readonly JomiBundle _bundled = JomiBundle.LoadFromDirectory(SharedDirectory());

    public void Dispose()
    {
        if (Directory.Exists(_cache)) Directory.Delete(_cache, recursive: true);
    }

    private static string SharedDirectory()
    {
        for (var directory = new DirectoryInfo(AppContext.BaseDirectory); directory is not null; directory = directory.Parent)
        {
            var candidate = Path.Combine(directory.FullName, "shared");
            if (File.Exists(Path.Combine(candidate, "jomi", "strings.json"))) return candidate;
        }
        throw new DirectoryNotFoundException("shared/ not found");
    }

    /// <summary>A package built from shared/, with the first zh article's answer replaced by <paramref name="answer"/>.</summary>
    private static string Package(string version, string? answer = null, Action<JsonObject>? change = null)
    {
        var json = JsonNode.Parse(JomiContentPackage.BuildJson(SharedDirectory(), version))!.AsObject();
        var files = json["files"]!.AsObject();
        if (answer is not null)
        {
            var key = files.Select(pair => pair.Key).First(name => name == "help/zh/ai-model.md");
            var text = files[key]!.GetValue<string>();
            files[key] = text[..(text.IndexOf("\n---", 4, StringComparison.Ordinal) + 4)] + "\n" + answer;
        }
        change?.Invoke(json);
        return json.ToJsonString();
    }

    private sealed class FakeServer(Func<HttpRequestMessage, HttpResponseMessage> respond) : HttpMessageHandler
    {
        public List<HttpRequestMessage> Requests { get; } = [];

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Requests.Add(request);
            return Task.FromResult(respond(request));
        }
    }

    private static HttpResponseMessage Ok(string body) => new(HttpStatusCode.OK) { Content = new StringContent(body) };

    private JomiContentUpdater Updater(FakeServer server, Func<DateTimeOffset>? clock = null) =>
        new(Endpoint, _cache, _bundled, () => server, clock);

    private static string Answer(JomiBundle bundle, string question) =>
        new JomiAgent(bundle).Respond(question, new JomiContext { Chinese = true }).Text;

    [Fact]
    public void Package_from_shared_loads_like_the_bundled_files()
    {
        var package = JomiContentPackage.Parse(Package("v1"));
        var bundle = package.ToBundle(_bundled);
        Assert.Equal("v1", package.Version);
        Assert.Equal(_bundled.HelpZh.Select(a => a.Id), bundle.HelpZh.Select(a => a.Id));
        Assert.Equal(_bundled.HelpEn.Count, bundle.HelpEn.Count);
        Assert.Equal(Answer(_bundled, "怎么配置API"), Answer(bundle, "怎么配置API"));
    }

    [Theory]
    [InlineData("""{"format":2,"version":"v","files":{}}""")]
    [InlineData("""{"format":1,"version":"bad version!","files":{}}""")]
    [InlineData("""{"format":1,"version":"v"}""")]
    [InlineData("not json")]
    public void Unusable_packages_are_rejected(string json)
    {
        Assert.ThrowsAny<Exception>(() => JomiContentPackage.Parse(json).ToBundle(_bundled));
    }

    [Fact]
    public void Package_missing_a_text_this_app_shows_is_rejected()
    {
        var json = Package("v1", change: root =>
        {
            var files = root["files"]!.AsObject();
            var strings = JsonNode.Parse(files["jomi/strings.json"]!.GetValue<string>())!.AsObject();
            strings["zh"]!.AsObject().Remove("welcome.default");
            files["jomi/strings.json"] = strings.ToJsonString();
        });
        var error = Assert.Throws<InvalidDataException>(() => JomiContentPackage.Parse(json).ToBundle(_bundled));
        Assert.Contains("welcome.default", error.Message);
    }

    [Fact]
    public void Unknown_paths_in_a_package_are_ignored()
    {
        var json = Package("v1", change: root => root["files"]!.AsObject()["../../evil.md"] = "x");
        var package = JomiContentPackage.Parse(json);
        Assert.DoesNotContain(package.Files.Keys, key => key.Contains(".."));
    }

    [Fact]
    public async Task Update_downloads_saves_and_is_used_after_restart()
    {
        var server = new FakeServer(_ => Ok(Package("v2", "新的回答：在设置里配置模型。")));
        var updater = Updater(server);
        Assert.Null(updater.LoadCached());

        var bundle = await updater.CheckAsync();
        Assert.NotNull(bundle);
        Assert.Equal("v2", updater.CurrentVersion);
        Assert.Contains("新的回答", Answer(bundle!, "怎么配置API"));
        Assert.Null(server.Requests[0].Headers.IfNoneMatch.FirstOrDefault());

        // Next launch: the saved copy is used without the network.
        var restarted = Updater(new FakeServer(_ => throw new HttpRequestException("offline")));
        var cached = restarted.LoadCached();
        Assert.NotNull(cached);
        Assert.Equal("v2", restarted.CurrentVersion);
        Assert.Contains("新的回答", Answer(cached!, "怎么配置API"));
    }

    [Fact]
    public async Task Unchanged_content_is_a_304_and_keeps_the_current_version()
    {
        var now = DateTimeOffset.Now;
        var server = new FakeServer(request => request.Headers.IfNoneMatch.Any(tag => tag.Tag == "\"v2\"")
            ? new HttpResponseMessage(HttpStatusCode.NotModified)
            : Ok(Package("v2")));
        var updater = Updater(server, () => now);
        Assert.NotNull(await updater.CheckAsync());
        now += JomiContentUpdater.MinInterval;
        Assert.Null(await updater.CheckAsync());
        Assert.Equal("\"v2\"", server.Requests[1].Headers.IfNoneMatch.Single().Tag);
        Assert.Equal("v2", updater.CurrentVersion);
    }

    [Fact]
    public async Task Checks_are_throttled_unless_forced()
    {
        var now = DateTimeOffset.Now;
        var server = new FakeServer(_ => new HttpResponseMessage(HttpStatusCode.NotModified));
        var updater = Updater(server, () => now);
        await updater.CheckAsync();
        await updater.CheckAsync();
        now += TimeSpan.FromMinutes(5);
        await updater.CheckAsync();
        Assert.Single(server.Requests);
        await updater.CheckAsync(force: true);
        now += JomiContentUpdater.MinInterval;
        await updater.CheckAsync();
        Assert.Equal(3, server.Requests.Count);
    }

    [Fact]
    public async Task Failures_keep_the_current_content_and_cache()
    {
        var now = DateTimeOffset.Now;
        var responses = new Queue<Func<HttpResponseMessage>>(
        [
            () => Ok(Package("v2", "第一版回答")),
            () => new HttpResponseMessage(HttpStatusCode.InternalServerError),
            () => Ok("""{"format":1,"version":"v3","files":{}}"""),
            () => throw new HttpRequestException("offline"),
        ]);
        var updater = Updater(new FakeServer(_ => responses.Dequeue()()), () => now);
        Assert.NotNull(await updater.CheckAsync());
        for (var i = 0; i < 3; i++)
        {
            now += JomiContentUpdater.MinInterval;
            Assert.Null(await updater.CheckAsync());
        }
        Assert.Equal("v2", updater.CurrentVersion);
        var restarted = Updater(new FakeServer(_ => throw new InvalidOperationException()));
        Assert.Contains("第一版回答", Answer(restarted.LoadCached()!, "怎么配置API"));
    }

    [Fact]
    public void A_cache_this_version_cannot_use_falls_back_to_the_bundled_help()
    {
        Directory.CreateDirectory(_cache);
        File.WriteAllText(Path.Combine(_cache, "jomi-content.json"), """{"format":99}""");
        var updater = Updater(new FakeServer(_ => throw new InvalidOperationException()));
        Assert.Null(updater.LoadCached());
        Assert.Null(updater.CurrentVersion);
    }
}
