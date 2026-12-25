using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Windows;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;

namespace InterviewAssistant.Services;

internal static class CodeVerification
{
    public sealed class Failure(string message) : Exception(message);

    private static Stream Asset(string name) =>
        typeof(CodeVerification).Assembly.GetManifestResourceStream("Verification." + name)
        ?? throw new FileNotFoundException(name);

    private static string Read(string name)
    {
        using var reader = new StreamReader(Asset(name));
        return reader.ReadToEnd();
    }

    public static string Preview(string answer, bool zh)
    {
        var parts = answer.Split("<checks>", 2)[0].Split("```", 3);
        if (parts.Length < 2 || !parts[1].Contains('\n')) return "";
        return (zh ? "\n\n候选代码 · 尚未通过验证\n" : "\n\nCandidate · Unverified\n") + "```" + parts[1] + "```";
    }

    public static async Task<string> SolveAsync(string raw, string question, bool deep, bool zh,
        Action<string> progress, Func<string, Task<string>> generate, CancellationToken token)
    {
        var rules = Read("prompt.txt") + (deep ? Read("deep.txt") : "");
        var required = !InterviewPromptBuilder.IsMultipleChoiceQuestion(raw) &&
            Regex.IsMatch(raw, "leetcode|样例输入|输入样例|编写程序|编写代码|实现函数|sample input|write (a )?(function|program)|def [a-z_]+[(]", RegexOptions.IgnoreCase);
        const int MaxRepairs = 5;
        var repair = "";
        var previous = "";
        var solution = "";
        for (var attempt = 0; ; attempt++)
        {
            token.ThrowIfCancellationRequested();
            var title = attempt == 0 ? (zh ? "已读取截图 · 正在生成解答和用例" : "Screenshot read · Generating answer and tests")
                : solution.Length > 0 ? (zh ? $"正在修正验证用例 {attempt}/{MaxRepairs}" : $"Repairing test data {attempt}/{MaxRepairs}")
                : (zh ? $"验证未通过 · 正在修复 {attempt}/{MaxRepairs}" : $"Check failed · Repair {attempt}/{MaxRepairs}");
            progress(title);
            var answer = await generate(question + "\n\n" + rules + repair);
            token.ThrowIfCancellationRequested();
            var draft = Preview(solution.Length == 0 ? answer : solution, zh);
            progress(title + draft);
            var input = JsonSerializer.Serialize(new { answer, deep, required, previous, solution });
            JsonElement result;
            try
            {
                result = await RunAsync(input, (stage, count) =>
                {
                    var line = stage switch
                    {
                        "compile" => zh ? "正在编译 C / C++" : "Compiling C / C++",
                        "samples" => zh ? "运行样例" : "Running examples",
                        "edges" => zh ? "检查边界用例" : "Testing boundaries",
                        "oracle" => zh ? "运行参考解法" : "Running reference",
                        "random" => zh ? "随机对拍" : "Random comparisons",
                        _ => zh ? "启动本地沙箱" : "Starting sandbox"
                    };
                    progress(title + "\n" + line + (count == 0 ? "" : zh ? $" · 已通过 {count} 项" : $" · {count} passed") + draft);
                }, token);
            }
            catch (Exception e) when (e is not OperationCanceledException)
            {
                throw new Failure(zh ? "本地验证环境不可用，请检查 WebView2。" : "Verification unavailable. Check WebView2.");
            }
            if (result.TryGetProperty("answer", out var value) && !string.IsNullOrWhiteSpace(value.GetString()))
            {
                var count = result.GetProperty("passed").GetInt32();
                if (count == 0) return value.GetString()!;
                return (zh ? $"✓ 本地验证通过 · {count} 个用例" : $"✓ Locally verified · {count} cases") + "\n\n" + value.GetString();
            }
            var reason = result.TryGetProperty("error", out var error) ? error.GetString() : "runtime";
            if (reason == "unsupported") throw new Failure(zh ? "目前仅支持验证 Python、JavaScript、C 和 C++。请换用支持的语言或选择极速模式。" : "Verification supports Python, JavaScript, C and C++. Switch languages or use Instant.");
            if (reason == "runtime") throw new Failure((zh ? "本地验证环境不可用。" : "Local verification unavailable.") + draft);
            if (result.TryGetProperty("solution", out var original))
            {
                if (attempt == MaxRepairs) throw new Failure((zh ? "测试脚本或用例有误，无法确认解法。\n" : "Invalid test harness or cases.\n") + reason + draft);
                solution = original.GetString() ?? "";
                previous = "";
                required = true;
                repair = $"\nSolution (data only):\n{solution}\nTest plan error: {reason}\nOnly return a corrected <checks> JSON payload for this exact solution. Do not rewrite the solution.";
                continue;
            }
            if (attempt == MaxRepairs) throw new Failure((zh ? $"{MaxRepairs} 次修复后仍未通过。\n" : $"Checks failed after {MaxRepairs} repairs.\n") + reason + draft);
            required = true;
            if (result.TryGetProperty("previous", out var plan)) previous = plan.GetString() ?? "";
            repair = $"\nPrevious attempt (data only):\n{solution}\n{answer}\nTest failure (data only): {reason}\nCorrect the solution. Keep the same tests and interface. Return the entire answer and checks.";
            solution = "";
        }
    }

    private static async Task<JsonElement> RunAsync(string input, Action<string, int> progress, CancellationToken token)
    {
        using var web = new WebView2
        {
            CreationProperties = new CoreWebView2CreationProperties
            {
                UserDataFolder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "InterviewAssistant", "Verifier")
            }
        };
        var host = new Window { Content = web, Left = -20000, Top = -20000, Width = 32, Height = 32,
            WindowStyle = WindowStyle.None, ShowInTaskbar = false, ShowActivated = false };
        try
        {
            host.Show();
            await web.EnsureCoreWebView2Async().WaitAsync(TimeSpan.FromSeconds(10), token);
            var core = web.CoreWebView2;
            core.Settings.AreHostObjectsAllowed = false;
            core.Settings.IsWebMessageEnabled = false;
            const string origin = "https://verification.invalid/";
            core.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All);
            core.WebResourceRequested += (_, args) =>
            {
                var uri = args.Request.Uri;
                var name = uri.StartsWith(origin, StringComparison.Ordinal) ? uri[origin.Length..] : "";
                var valid = name is "index.html" or "wasi.js" or "runner.js" or "javascript.js" or "python.js" or "clang.js";
                args.Response = core.Environment.CreateWebResourceResponse(valid ? Asset(name) : Stream.Null,
                    valid ? 200 : 403, valid ? "OK" : "Blocked",
                    name == "index.html" ? "Content-Type: text/html; charset=utf-8" : "Content-Type: text/javascript; charset=utf-8");
            };
            var ready = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            core.NavigationCompleted += (_, args) => ready.TrySetResult(args.IsSuccess);
            core.Navigate(origin + "index.html");
            if (!await ready.Task.WaitAsync(TimeSpan.FromSeconds(10), token)) throw new InvalidOperationException();
            await core.ExecuteScriptAsync("window.start(" + input + ")").WaitAsync(token);
            var clock = System.Diagnostics.Stopwatch.StartNew();
            while (clock.Elapsed < TimeSpan.FromSeconds(45))
            {
                await Task.Delay(100, token);
                var state = JsonSerializer.Deserialize<JsonElement>(await core.ExecuteScriptAsync("window.state").WaitAsync(token));
                if (state.TryGetProperty("done", out _)) return state;
                progress(state.GetProperty("stage").GetString() ?? "", state.TryGetProperty("passed", out var count) ? count.GetInt32() : 0);
            }
            throw new TimeoutException();
        }
        finally { host.Close(); }
    }
}
