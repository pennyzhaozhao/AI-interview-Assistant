using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json;
using System.Security.Cryptography;

namespace InterviewAssistant.Services;

public sealed class DirectorHostService : IAsyncDisposable
{
    private readonly object _gate = new();
    private readonly List<DirectorPacket> _packets = [];
    private TcpListener? _listener;
    private CancellationTokenSource? _cancellation;
    private long _sequence;
    private bool _hostBoardOpen;
    private string _mode = "director";
    private readonly RemoteDesktopService _remoteDesktop = new();
    private string? _remoteToken;
    private readonly List<CancellationTokenSource> _remoteSessions = [];
    private int _port = 9999;

    public event Action<DirectorPacket>? PacketReceived;
    public event Action<string>? StatusChanged;
    public bool IsRunning => _listener is not null;

    public Task StartAsync(int port = 9999)
    {
        if (IsRunning) return Task.CompletedTask;
        _port = port;
        _cancellation = new CancellationTokenSource();
        _listener = new TcpListener(IPAddress.Any, port);
        _listener.Start();
        _ = AcceptLoopAsync(_cancellation.Token);
        StatusChanged?.Invoke($"Host listening on port {port}");
        return Task.CompletedTask;
    }

    public string PrepareRemoteControl()
    {
        _remoteToken ??= Convert.ToHexString(RandomNumberGenerator.GetBytes(20)).ToLowerInvariant();
        return $"http://{DirectorConnectionService.GetLocalIPv4Address()}:{_port}/?remote=1&token={_remoteToken}";
    }

    public void EnableRemoteControl(bool shareAudio) => _remoteDesktop.Enable(shareAudio);

    // A changing progress line must not evict screenshot packets from the replay buffer.
    public volatile string? VerificationProgress;

    public void Publish(DirectorPacket packet)
    {
        lock (_gate)
        {
            if (packet.Kind == "question" || packet.IsThinking == false) VerificationProgress = null;
            packet.Sequence = ++_sequence;
            packet.CreatedAt = DateTimeOffset.UtcNow;
            if (packet.HostBoardOpen is { } open) _hostBoardOpen = open;
            if (!string.IsNullOrWhiteSpace(packet.Mode)) _mode = packet.Mode;
            _packets.Add(packet);
            if (_packets.Count > 300) _packets.RemoveRange(0, _packets.Count - 300);
        }
    }

    private async Task AcceptLoopAsync(CancellationToken cancellationToken)
    {
        var listener = _listener;
        if (listener is null) return;
        try
        {
            while (!cancellationToken.IsCancellationRequested)
            {
                var client = await listener.AcceptTcpClientAsync(cancellationToken);
                _ = HandleClientAsync(client, cancellationToken);
            }
        }
        catch (OperationCanceledException) { }
        catch (Exception exception) { StatusChanged?.Invoke($"Host error: {exception.Message}"); }
    }

    private sealed record HttpRequest(string Method, string Target, Dictionary<string, string> Headers, byte[] Body);

    /// <summary>Reads the request head and body as bytes (Content-Length counts bytes, so a
    /// character-based reader would truncate UTF-8 bodies such as pasted Chinese text).</summary>
    private static async Task<HttpRequest?> ReadRequestAsync(Stream stream, CancellationToken cancellationToken)
    {
        var buffer = new byte[8192];
        var head = new MemoryStream();
        var headerEnd = -1;
        while (headerEnd < 0)
        {
            if (head.Length > 64 * 1024) return null;
            var count = await stream.ReadAsync(buffer, cancellationToken);
            if (count == 0) return null;
            head.Write(buffer, 0, count);
            headerEnd = IndexOf(head.GetBuffer(), (int)head.Length, "\r\n\r\n"u8);
        }
        var data = head.GetBuffer();
        var lines = Encoding.UTF8.GetString(data, 0, headerEnd).Split("\r\n");
        var parts = lines[0].Split(' ');
        if (parts.Length < 2) return null;
        var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var line in lines.Skip(1))
        {
            var colon = line.IndexOf(':');
            if (colon > 0) headers[line[..colon].Trim()] = line[(colon + 1)..].Trim();
        }
        var contentLength = headers.TryGetValue("Content-Length", out var lengthText) && int.TryParse(lengthText, out var length) ? Math.Clamp(length, 0, 32 * 1024 * 1024) : 0;
        var body = new byte[contentLength];
        var already = Math.Min(contentLength, (int)head.Length - headerEnd - 4);
        Array.Copy(data, headerEnd + 4, body, 0, already);
        var read = already;
        while (read < contentLength)
        {
            var count = await stream.ReadAsync(body.AsMemory(read, contentLength - read), cancellationToken);
            if (count == 0) break;
            read += count;
        }
        return new HttpRequest(parts[0], parts[1], headers, body);
    }

    private static int IndexOf(byte[] data, int length, ReadOnlySpan<byte> pattern) => data.AsSpan(0, length).IndexOf(pattern);

    private async Task HandleClientAsync(TcpClient client, CancellationToken cancellationToken)
    {
        using (client)
        {
            try
            {
                client.NoDelay = true;
                using var stream = client.GetStream();
                var request = await ReadRequestAsync(stream, cancellationToken);
                if (request is null) return;
                var method = request.Method;
                var target = request.Target;
                var path = target.Split('?')[0];
                var body = Encoding.UTF8.GetString(request.Body);

                if (method == "GET" && (path is "/companion/katex.js" or "/companion/read-aloud.js"))
                {
                    var resource = path == "/companion/katex.js" ? "Companion.KaTeX" : "Companion.ReadAloud";
                    await using var asset = typeof(DirectorHostService).Assembly.GetManifestResourceStream(resource);
                    if (asset is null)
                    {
                        await WriteResponseAsync(stream, "404 Not Found", "text/plain", "", cancellationToken);
                        return;
                    }
                    using var buffer = new MemoryStream();
                    await asset.CopyToAsync(buffer, cancellationToken);
                    await WriteBinaryResponseAsync(stream, "200 OK", "application/javascript; charset=utf-8", buffer.ToArray(), cancellationToken);
                    return;
                }

                if (path.StartsWith("/api/remote", StringComparison.OrdinalIgnoreCase))
                {
                    await HandleRemoteAsync(client, stream, request, path, cancellationToken);
                    return;
                }
                if (method == "GET" && target.StartsWith("/api/state", StringComparison.OrdinalIgnoreCase))
                {
                    var after = ParseAfter(target);
                    List<DirectorPacket> packets;
                    lock (_gate) packets = _packets.Where(item => item.Sequence > after).ToList();
                    if (target.Contains("compact=1", StringComparison.OrdinalIgnoreCase))
                    {
                        packets = packets.Select(item => new DirectorPacket
                        {
                            Sequence = item.Sequence,
                            Kind = item.Kind,
                            QuestionID = item.QuestionID,
                            Question = item.Question,
                            QuestionTranslation = item.QuestionTranslation,
                            TranslationSourceLanguage = item.TranslationSourceLanguage,
                            TranslationTargetLanguage = item.TranslationTargetLanguage,
                            Text = item.Text,
                            AudioMode = item.AudioMode,
                            Mode = item.Mode,
                            HostBoardOpen = item.HostBoardOpen,
                            CreatedAt = item.CreatedAt,
                            ImageMimeType = item.ImageMimeType,
                            ImageGroupID = item.ImageGroupID,
                            IsThinking = item.IsThinking,
                            ImageURL = item.ImageBase64 is null ? item.ImageURL : $"/api/image?id={item.QuestionID}"
                        }).ToList();
                    }
                    await WriteJsonAsync(stream, new { packets, hostBoardOpen = _hostBoardOpen, mode = _mode, verificationProgress = VerificationProgress }, cancellationToken);
                    return;
                }
                if (method == "GET" && target.StartsWith("/api/image", StringComparison.OrdinalIgnoreCase))
                {
                    var id = ParseQueryValue(target, "id");
                    DirectorPacket? packet;
                    lock (_gate) packet = _packets.LastOrDefault(item => item.QuestionID == id && item.ImageBase64 is not null);
                    if (packet?.ImageBase64 is null)
                    {
                        await WriteResponseAsync(stream, "404 Not Found", "text/plain", "Image not found", cancellationToken);
                        return;
                    }
                    await WriteBinaryResponseAsync(stream, "200 OK", packet.ImageMimeType ?? "image/png", Convert.FromBase64String(packet.ImageBase64), cancellationToken);
                    return;
                }
                if (method == "POST" && target.StartsWith("/api/send", StringComparison.OrdinalIgnoreCase))
                {
                    var packet = JsonSerializer.Deserialize<DirectorPacket>(body, JsonOptions) ?? new DirectorPacket();
                    if (string.IsNullOrWhiteSpace(packet.Kind)) packet.Kind = "answer";
                    Publish(packet);
                    PacketReceived?.Invoke(packet);
                    await WriteJsonAsync(stream, new { ok = true }, cancellationToken);
                    return;
                }
                if (method == "GET")
                {
                    if (target.Contains("remote=1", StringComparison.OrdinalIgnoreCase))
                    {
                        if (!RemoteAuthorized(target)) { await WriteResponseAsync(stream, "403 Forbidden", "text/plain", "This remote-control link is invalid or expired.", cancellationToken); return; }
                        var chinese = AppServices.Current.DataStore.Data.Preferences.Language.StartsWith("zh", StringComparison.OrdinalIgnoreCase);
                        await WriteHtmlAsync(stream, RemoteDesktopService.BuildPage(_remoteToken!, chinese), cancellationToken);
                        return;
                    }
                    await WriteHtmlAsync(stream, target.Contains("companion=1", StringComparison.OrdinalIgnoreCase) ? CompanionPageForCurrentLanguage() : ControllerPageForCurrentLanguage(), cancellationToken);
                    return;
                }
                await WriteResponseAsync(stream, "404 Not Found", "text/plain", "Not found", cancellationToken);
            }
            catch { }
        }
    }

    // ---------------- Remote control (same API and error codes as the macOS app) ----------------

    private async Task HandleRemoteAsync(TcpClient client, NetworkStream stream, HttpRequest request, string path, CancellationToken cancellationToken)
    {
        var route = path["/api/remote".Length..].TrimEnd('/').ToLowerInvariant();
        if (!RemoteAuthorized(request.Target))
        {
            await WriteJsonAsync(stream, new { ok = false, error = RemoteInputErrors.Unauthorized }, cancellationToken, "401 Unauthorized");
            return;
        }
        switch (request.Method, route)
        {
            case ("GET", "/ws"):
                await RunWebSocketAsync(client, stream, request, cancellationToken);
                return;
            case ("GET", "/status"):
                await WriteJsonAsync(stream, RemoteStatus(), cancellationToken);
                return;
            case ("GET", "/frame"):
                if (!_remoteDesktop.IsEnabled) { await WriteJsonAsync(stream, new { ok = false, error = RemoteInputErrors.RemoteControlDisabled }, cancellationToken, "409 Conflict"); return; }
                byte[] jpeg;
                try { jpeg = await Task.Run(_remoteDesktop.CaptureJpeg, cancellationToken); }
                catch (Exception exception) { await WriteJsonAsync(stream, new { ok = false, error = "capture_failed", message = exception.Message }, cancellationToken, "503 Service Unavailable"); return; }
                await WriteBinaryResponseAsync(stream, "200 OK", "image/jpeg", jpeg, cancellationToken);
                return;
            case ("GET", "/audio"):
                if (!_remoteDesktop.IsEnabled || !_remoteDesktop.ShareAudio)
                {
                    await WriteBinaryResponseAsync(stream, "204 No Content", "audio/wav", [], cancellationToken);
                    return;
                }
                var audio = _remoteDesktop.CaptureAudioWav();
                await WriteBinaryResponseAsync(stream, audio.Length == 0 ? "204 No Content" : "200 OK", "audio/wav", audio, cancellationToken);
                return;
            case ("GET", "/clipboard"):
                if (!_remoteDesktop.IsEnabled) { await WriteJsonAsync(stream, new { ok = false, error = RemoteInputErrors.RemoteControlDisabled }, cancellationToken, "409 Conflict"); return; }
                await WriteJsonAsync(stream, new { ok = true, text = _remoteDesktop.ReadClipboard(), seq = _remoteDesktop.ClipboardSequence }, cancellationToken);
                return;
            case ("POST", "/input"):
            {
                List<RemoteInputCommand> commands;
                try { commands = RemoteInputCommand.ParseBatch(Encoding.UTF8.GetString(request.Body)); }
                catch { commands = []; }
                if (commands.Count == 0) { await WriteJsonAsync(stream, new { ok = false, error = RemoteInputErrors.InvalidCommand }, cancellationToken, "400 Bad Request"); return; }
                var (processed, error) = ApplyRemoteInput(commands, "http");
                if (error is null) await WriteJsonAsync(stream, new { ok = true, processed }, cancellationToken);
                else await WriteJsonAsync(stream, new { ok = false, error, processed }, cancellationToken, StatusFor(error));
                return;
            }
            case ("POST", "/exit"):
                RequestRemoteExit();
                await WriteJsonAsync(stream, new { ok = true }, cancellationToken);
                return;
            default:
                await WriteJsonAsync(stream, new { ok = false, error = "not_found" }, cancellationToken, "404 Not Found");
                return;
        }
    }

    private static string StatusFor(string error) => error switch
    {
        RemoteInputErrors.RemoteControlDisabled => "409 Conflict",
        RemoteInputErrors.InvalidCommand => "400 Bad Request",
        RemoteInputErrors.Unauthorized => "401 Unauthorized",
        _ => "500 Internal Server Error"
    };

    private object RemoteStatus() => new
    {
        type = "status",
        platform = "windows",
        active = _remoteDesktop.IsEnabled,
        controlEnabled = _remoteDesktop.IsEnabled,
        inputReady = true,
        accessibility = true,
        screenRecording = true,
        shareAudio = _remoteDesktop.ShareAudio,
        displays = _remoteDesktop.Displays.Select(item => new { index = item.Index, width = item.Width, height = item.Height, main = item.Main }),
        display = _remoteDesktop.SelectedDisplayIndex,
        clipboardSeq = _remoteDesktop.ClipboardSequence
    };

    /// <summary>`control` events are handled here because they need to know which viewer sent them
    /// (the pointer is left out of the stream while anyone controls).</summary>
    private (int Processed, string? Error) ApplyRemoteInput(List<RemoteInputCommand> commands, string viewerId)
    {
        if (!_remoteDesktop.IsEnabled) return (0, RemoteInputErrors.RemoteControlDisabled);
        var processed = 0;
        var batch = new List<RemoteInputCommand>();
        string? Flush()
        {
            if (batch.Count == 0) return null;
            var result = _remoteDesktop.Apply(batch);
            processed += result.Processed;
            batch.Clear();
            return result.Error;
        }
        foreach (var command in commands)
        {
            if (string.Equals(command.Type, "control", StringComparison.OrdinalIgnoreCase))
            {
                if (Flush() is { } error) return (processed, error);
                _remoteDesktop.SetControlling(viewerId, command.Active == true);
                processed++;
            }
            else batch.Add(command);
        }
        return (processed, Flush());
    }

    private void RequestRemoteExit()
    {
        var packet = new DirectorPacket { Kind = "command", Text = "session:exit" };
        Publish(packet);
        PacketReceived?.Invoke(packet);
    }

    /// <summary>One controller over a WebSocket: input arrives as text messages and is applied at
    /// once; JPEG frames are pushed as binary messages, at most one in flight, so the picture
    /// follows the network's real speed without queuing stale frames.</summary>
    private async Task RunWebSocketAsync(TcpClient client, NetworkStream stream, HttpRequest request, CancellationToken cancellationToken)
    {
        if (!request.Headers.TryGetValue("Sec-WebSocket-Key", out var key) || string.IsNullOrWhiteSpace(key))
        {
            await WriteJsonAsync(stream, new { ok = false, error = "websocket_required" }, cancellationToken, "400 Bad Request");
            return;
        }
        var accept = Convert.ToBase64String(SHA1.HashData(Encoding.ASCII.GetBytes(key.Trim() + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")));
        var handshake = Encoding.ASCII.GetBytes($"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n\r\n");
        await stream.WriteAsync(handshake, cancellationToken);

        using var socket = WebSocket.CreateFromStream(stream, new WebSocketCreationOptions { IsServer = true, KeepAliveInterval = TimeSpan.FromSeconds(20) });
        using var session = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        var viewerId = Guid.NewGuid().ToString("N");
        var sendLock = new SemaphoreSlim(1, 1);
        lock (_remoteSessions) _remoteSessions.Add(session);

        async Task SendAsync(ArraySegment<byte> data, WebSocketMessageType type)
        {
            await sendLock.WaitAsync(session.Token);
            try { await socket.SendAsync(data, type, true, session.Token); }
            finally { sendLock.Release(); }
        }
        Task SendJsonAsync(object value) => SendAsync(JsonSerializer.SerializeToUtf8Bytes(value, JsonOptions), WebSocketMessageType.Text);

        var statusLoop = Task.Run(async () =>
        {
            while (!session.IsCancellationRequested)
            {
                await SendJsonAsync(RemoteStatus());
                await Task.Delay(1000, session.Token);
            }
        }, session.Token);

        var frameLoop = Task.Run(async () =>
        {
            byte[]? previous = null;
            var unchanged = 0;
            while (!session.IsCancellationRequested)
            {
                if (!_remoteDesktop.IsEnabled) { await Task.Delay(300, session.Token); continue; }
                var started = Environment.TickCount64;
                byte[] jpeg;
                try { jpeg = _remoteDesktop.CaptureJpeg(); }
                catch { await Task.Delay(500, session.Token); continue; }
                // Identical frames are skipped, but one is re-sent every second so a viewer that
                // dropped a frame still catches up.
                if (previous is not null && ++unchanged < 30 && jpeg.AsSpan().SequenceEqual(previous))
                {
                    await Task.Delay(30, session.Token);
                    continue;
                }
                unchanged = 0;
                previous = jpeg;
                await SendAsync(jpeg, WebSocketMessageType.Binary);
                var wait = 33 - (int)(Environment.TickCount64 - started);
                if (wait > 0) await Task.Delay(wait, session.Token);
            }
        }, session.Token);

        var hadError = false;
        try
        {
            var buffer = new byte[64 * 1024];
            var message = new MemoryStream();
            while (socket.State == WebSocketState.Open && !session.IsCancellationRequested)
            {
                var result = await socket.ReceiveAsync(buffer, session.Token);
                if (result.MessageType == WebSocketMessageType.Close) break;
                message.Write(buffer, 0, result.Count);
                if (!result.EndOfMessage) continue;
                if (message.Length > 32 * 1024 * 1024) break;
                var text = Encoding.UTF8.GetString(message.GetBuffer(), 0, (int)message.Length);
                message.SetLength(0);
                if (result.MessageType != WebSocketMessageType.Text) continue;
                List<RemoteInputCommand> commands;
                try { commands = RemoteInputCommand.ParseBatch(text); }
                catch { commands = []; }
                var (_, error) = commands.Count == 0 ? (0, RemoteInputErrors.InvalidCommand) : ApplyRemoteInput(commands, viewerId);
                if (error is not null) { hadError = true; await SendJsonAsync(new { type = "error", error }); }
                else if (hadError) { hadError = false; await SendJsonAsync(new { type = "ok" }); }
            }
        }
        catch { }
        finally
        {
            _remoteDesktop.SetControlling(viewerId, false);
            session.Cancel();
            lock (_remoteSessions) _remoteSessions.Remove(session);
            try { await Task.WhenAll(statusLoop, frameLoop); } catch { }
            try
            {
                if (socket.State == WebSocketState.Open)
                    await socket.CloseOutputAsync(WebSocketCloseStatus.NormalClosure, "", CancellationToken.None).WaitAsync(TimeSpan.FromSeconds(1));
            }
            catch { }
        }
    }

    private static long ParseAfter(string target)
    {
        var marker = "after=";
        var index = target.IndexOf(marker, StringComparison.OrdinalIgnoreCase);
        return index >= 0 && long.TryParse(target[(index + marker.Length)..].Split('&')[0], out var value) ? value : 0;
    }

    private static string? ParseQueryValue(string target, string key)
    {
        var marker = key + "=";
        var index = target.IndexOf(marker, StringComparison.OrdinalIgnoreCase);
        return index < 0 ? null : Uri.UnescapeDataString(target[(index + marker.Length)..].Split('&')[0]);
    }

    private bool RemoteAuthorized(string target)
    {
        var supplied = ParseQueryValue(target, "token");
        return _remoteToken is not null && supplied is not null
            && CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(_remoteToken), Encoding.UTF8.GetBytes(supplied));
    }

    private static Task WriteJsonAsync(Stream stream, object value, CancellationToken token, string status = "200 OK") => WriteResponseAsync(stream, status, "application/json; charset=utf-8", JsonSerializer.Serialize(value, JsonOptions), token);
    private static Task WriteHtmlAsync(Stream stream, string value, CancellationToken token) => WriteResponseAsync(stream, "200 OK", "text/html; charset=utf-8", value, token);

    private static async Task WriteResponseAsync(Stream stream, string status, string type, string body, CancellationToken token)
    {
        await WriteBinaryResponseAsync(stream, status, type, Encoding.UTF8.GetBytes(body), token);
    }

    private static async Task WriteBinaryResponseAsync(Stream stream, string status, string type, byte[] payload, CancellationToken token)
    {
        var header = Encoding.ASCII.GetBytes($"HTTP/1.1 {status}\r\nContent-Type: {type}\r\nContent-Length: {payload.Length}\r\nAccess-Control-Allow-Origin: *\r\nCache-Control: no-store, no-cache, must-revalidate\r\nPragma: no-cache\r\nConnection: close\r\n\r\n");
        await stream.WriteAsync(header, token);
        await stream.WriteAsync(payload, token);
    }

    public ValueTask DisposeAsync()
    {
        lock (_remoteSessions)
        {
            foreach (var session in _remoteSessions) session.Cancel();
            _remoteSessions.Clear();
        }
        _remoteDesktop.Disable();
        _remoteToken = null;
        _cancellation?.Cancel();
        _listener?.Stop();
        _listener = null;
        _cancellation?.Dispose();
        _cancellation = null;
        return ValueTask.CompletedTask;
    }

    private static readonly JsonSerializerOptions JsonOptions = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase, PropertyNameCaseInsensitive = true };

    private static string CompanionPageForCurrentLanguage()
    {
        var zh = AppServices.Current.DataStore.Data.Preferences.Language.StartsWith("zh", StringComparison.OrdinalIgnoreCase);
        var title = zh ? "双机位助手" : "Companion Display";
        return CompanionPage
            .Replace("__EN__", zh ? "zh-CN" : "en", StringComparison.Ordinal)
            .Replace("__COMPANION_DISPLAY__", title, StringComparison.Ordinal)
            .Replace("__QUESTION__", zh ? "题目" : "QUESTION", StringComparison.Ordinal)
            .Replace("__SCREENSHOT__", zh ? "截图" : "Screenshot", StringComparison.Ordinal)
            .Replace("__ANSWER__", zh ? "回答" : "ANSWER", StringComparison.Ordinal)
            .Replace("__THINKING__", zh ? "正在思考" : "Thinking", StringComparison.Ordinal)
            .Replace("__MUTED__", zh ? "静音" : "Muted", StringComparison.Ordinal)
            .Replace("__SYSTEM_AUDIO__", zh ? "系统声音" : "System Audio", StringComparison.Ordinal)
            .Replace("__MICROPHONE__", zh ? "麦克风" : "Microphone", StringComparison.Ordinal)
            .Replace("__END_INTERVIEW__", zh ? "结束面试" : "End Interview", StringComparison.Ordinal);
    }

    private static string ControllerPageForCurrentLanguage()
    {
        if (AppServices.Current.DataStore.Data.Preferences.Language.StartsWith("zh", StringComparison.OrdinalIgnoreCase)) return ControllerPage;
        return ControllerPage
            .Replace("lang=\"zh-CN\"", "lang=\"en\"")
            .Replace("Jomi 导演控制端", "Jomi Director Controller")
            .Replace("与 Host 同一网络即可实时控制", "Connect on the same network as the Host")
            .Replace("连接中…", "Connecting…")
            .Replace("当前问题 / QUESTION", "CURRENT QUESTION")
            .Replace("等待 Host 捕获问题…", "Waiting for the Host to capture a question…")
            .Replace("发送 MARKDOWN 内容", "SEND MARKDOWN CONTENT")
            .Replace("输入要显示在 Host 提示板上的回答，支持 Markdown…", "Enter an answer for the Host prompter. Markdown is supported…")
            .Replace("准备就绪", "Ready")
            .Replace("发送到提示板", "Send to Prompter")
            .Replace("Host 提示板已打开", "Host prompter is open")
            .Replace("Host 提示板未打开", "Host prompter is closed")
            .Replace("已连接 · ", "Connected · ")
            .Replace("导演模式", "Director mode")
            .Replace("AI 模式", "AI mode")
            .Replace("连接中断，正在重试…", "Connection lost. Retrying…")
            .Replace("发送中…", "Sending…")
            .Replace("已发送到 Host 提示板", "Sent to the Host prompter")
            .Replace("发送失败：", "Send failed: ");
    }
    private const string CompanionPage = """
<!doctype html>
<html lang="__EN__">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>__COMPANION_DISPLAY__</title>
<style>
*{box-sizing:border-box}
[hidden]{display:none!important}
body{margin:0;background:#f5f7fc;color:#152038;font:16px -apple-system,BlinkMacSystemFont,sans-serif}
main{max-width:920px;margin:auto;padding:18px}
header{display:flex;justify-content:space-between;align-items:center;gap:10px}
#status{color:#168755;background:#e8f8ef;border-radius:999px;padding:7px 12px;font-weight:700}
.card{background:#fff;border:1px solid #e1e7f1;border-radius:22px;padding:22px;margin:16px 0;box-shadow:0 12px 36px #20345b12}
.label{color:#71809a;font-size:12px;font-weight:800;letter-spacing:.08em;margin-bottom:10px}
#question,#answer{font-size:18px;line-height:1.62;overflow-wrap:anywhere}
#question{white-space:pre-wrap}
.question-card{padding:12px 16px}
#question{max-height:4.8em;overflow:auto;font-size:15px}
.shots{display:flex;gap:8px;overflow-x:auto;scroll-snap-type:x proximity}
.shots button{flex:none;padding:0;border:1px solid #e1e7f1;border-radius:8px;background:#f5f7fc;overflow:hidden;scroll-snap-align:start}
.shots img{display:block;width:clamp(96px,25vw,168px);height:82px;object-fit:contain}
dialog{border:0;border-radius:12px;max-width:94vw;padding:8px}
dialog::backdrop{background:#000b}
dialog img{display:block;max-width:90vw;max-height:85vh;object-fit:contain}
.math-display{display:block;overflow-x:auto;padding:4px 0}
#thinking summary{display:flex;align-items:center;gap:8px;cursor:pointer;font-size:16px;font-weight:600;list-style:none}
#thinking summary::-webkit-details-marker{display:none}
#thinking summary:after{content:"";width:7px;height:7px;border:solid currentColor;border-width:0 1.5px 1.5px 0;transform:rotate(45deg)}
#thinking[open] summary:after{transform:rotate(225deg)}
#thinking .wheel{width:18px;height:18px;color:#526782;animation:spin 1s steps(8) infinite}
#thinking-progress{white-space:pre-wrap;overflow-wrap:anywhere;max-height:46vh;overflow:auto;font-family:ui-monospace,monospace;font-size:13px;font-weight:400;line-height:1.65;color:#71809a;margin:6px 0 0 26px}
#thinking svg{display:block;width:100%;height:100%}
.read-aloud-controls{position:sticky;top:0;z-index:4;display:flex;align-items:center;flex-wrap:wrap;gap:8px;padding:6px 0;margin:4px 0 12px;background:#fff;border-bottom:1px solid #e1e7f1}
.read-aloud-controls button{min-height:36px;padding:5px 10px;border:1px solid #e1e7f1;border-radius:9px;background:#f4f7fc;color:#2e3036;font:inherit;font-size:13px;cursor:default}
.question-translation{font-size:14px;line-height:1.45;color:#526782;margin-top:5px;overflow-wrap:anywhere}
.translation-options{margin-top:8px;color:#526782;font-size:13px}
.translation-options summary{width:fit-content;cursor:pointer}
.translation-options>div{display:flex;align-items:end;flex-wrap:wrap;gap:8px;margin-top:8px}
.translation-options label{display:grid;gap:3px}
.translation-options select,.translation-options button{font:inherit;border:1px solid #e1e7f1;border-radius:7px;padding:5px;background:#f4f7fc;color:#152038}
.translation-options button:disabled{opacity:.45}
.read-aloud-controls button:disabled{opacity:.45}
.read-aloud-controls svg{width:23px;height:23px;vertical-align:middle}
.read-aloud-controls small{color:#56667e}
.read-aloud-focus{padding:8px 10px;margin-bottom:8px;border-radius:8px;background:#fff0ad;color:#221d0b}
::highlight(spoken-answer-sentence){background:#fff0ad;color:#805000}
#answer{touch-action:manipulation}
@keyframes spin{to{transform:rotate(360deg)}}
@media(prefers-reduced-motion:reduce){#thinking .wheel{animation:none}}
.code-card{position:relative;margin:14px 0;border:1px solid #e4e4e4;border-radius:22px;background:white;overflow:hidden}
.code-scroll{overflow-x:auto;padding:48px 18px 18px}
.code-scroll pre{margin:0;width:max-content;min-width:100%;font:13px/21px ui-monospace,SFMono-Regular,Menlo,monospace;color:#222;white-space:pre;tab-size:4}
.line-no{display:inline-block;width:28px;margin-right:16px;text-align:right;color:#757575;user-select:none;-webkit-user-select:none}
.keyword{color:#ae332a}.string{color:#096a98}.number{color:#235da8}.comment{color:#686f79}
.copy-code{position:absolute;right:14px;top:14px;width:34px;height:34px;border:0;border-radius:8px;background:#fffffff5;color:#62666e;font-size:20px}
.copy-code svg{width:19px;height:19px;vertical-align:middle}
.copy-code.copied{color:#168755}
#answer :not(pre)>code{font-family:ui-monospace,monospace;background:#eef2f8;padding:2px 5px;border-radius:5px}
.modes{display:grid;grid-template-columns:repeat(3,1fr);gap:9px}
button{cursor:pointer}
.modes button,#end{border:0;border-radius:13px;padding:13px;background:#edf2fb;color:#43516a;font-weight:700}
.modes button[aria-pressed=true]{background:#326cff;color:#fff}
.modes button:disabled,#end:disabled{opacity:.55}
#end{width:100%;background:#feecef;color:#c83c4c}
</style>
</head>
<body><main>
<header><h2>__COMPANION_DISPLAY__</h2><span id="status" role="status"></span></header>
<section class="card question-card"><div class="label">__QUESTION__</div>
<div id="shots" class="shots" hidden></div><div id="question"></div><div id="question-translation" class="question-translation" lang="zh-CN" hidden></div>
<details id="translation-options" class="translation-options" hidden><summary></summary><div>
<label><span></span><select id="translation-source"></select></label>
<label><span></span><select id="translation-target"></select></label>
<button id="translation-apply" type="button"></button><small id="translation-status" role="status"></small>
</div></details>
</section>
<section class="card"><div class="label">__ANSWER__</div><details id="thinking" hidden open><summary><span class="wheel"><svg aria-hidden="true" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="M12 6.25L12 2"/><path opacity=".87" d="M16.066 7.934L19.071 4.929"/><path opacity=".75" d="M17.75 12L22 12"/><path opacity=".63" d="M16.066 16.066L19.071 19.071"/><path opacity=".51" d="M12 17.75L12 22"/><path opacity=".39" d="M7.934 16.066L4.929 19.071"/><path opacity=".27" d="M6.25 12L2 12"/><path opacity=".15" d="M7.934 7.934L4.929 4.929"/></svg></span><span>__THINKING__</span></summary><div id="thinking-progress" role="status"></div></details><div id="answer"></div></section>
<section class="card modes">
<button id="muted">__MUTED__</button>
<button id="system">__SYSTEM_AUDIO__</button>
<button id="microphone">__MICROPHONE__</button>
</section>
<button id="end">__END_INTERVIEW__</button>
</main>
<dialog id="image-preview"><img id="full-shot" alt=""></dialog>
<script src="/companion/katex.js"></script>
<script src="/companion/read-aloud.js"></script>
<script>
const zh = document.documentElement.lang === 'zh-CN';
const get = id => document.getElementById(id);
function bindTranslationOptions() {
  const options = get('translation-options');
  const source = get('translation-source'), target = get('translation-target');
  const apply = get('translation-apply'), status = get('translation-status');
  options.querySelector('summary').textContent = zh ? '问题翻译' : 'Question translation';
  source.previousElementSibling.textContent = zh ? '原语言' : 'Source language';
  target.previousElementSibling.textContent = zh ? '译成' : 'Target language';
  apply.textContent = zh ? '应用' : 'Apply';
  const languages = [
    ['auto','自动识别','Auto-detect'], ['en','英文','English'], ['zh-Hans','简体中文','Simplified Chinese'],
    ['zh-Hant','繁体中文','Traditional Chinese'], ['ja','日语','Japanese'], ['ko','韩语','Korean'],
    ['fr','法语','French'], ['de','德语','German'], ['es','西班牙语','Spanish']
  ];
  for (const [id, chinese, english] of languages) {
    if (['auto','en','zh-Hans'].includes(id)) source.add(new Option(zh ? chinese : english, id));
    if (id !== 'auto') target.add(new Option(zh ? chinese : english, id));
  }
  let dirty = false, submitting = false, saved = '';
  function updateButton() {
    apply.disabled = submitting || !dirty || source.value === target.value;
    status.textContent = source.value === target.value ? (zh ? '请选择不同的语言' : 'Choose two different languages') : '';
  }
  source.onchange = target.onchange = () => { dirty = true; updateButton(); };
  apply.onclick = async () => {
    submitting = true;
    const pair = source.value + ':' + target.value;
    updateButton();
    try {
      await command('translation:' + pair);
      saved = pair;
      dirty = false;
      options.open = false;
    } catch {
      status.textContent = zh ? '未能保存，请重试' : 'Could not save. Try again.';
    } finally {
      submitting = false;
      apply.disabled = !dirty || source.value === target.value;
    }
  };
  return state => {
    const from = state.translationSourceLanguage, to = state.translationTargetLanguage;
    options.hidden = !(state.hostBoardOpen && from && to);
    if (options.hidden) { dirty = false; options.open = false; saved = ''; return; }
    if (!dirty && !submitting && saved !== from + ':' + to) {
      source.value = from;
      target.value = to;
      saved = from + ':' + to;
      updateButton();
    }
  };
}
const updateTranslationOptions = bindTranslationOptions();
const readAloud = window.createAnswerReadAloud?.(get('answer'), zh);
const buttons = [...document.querySelectorAll('.modes button')];
const escapeHTML = value => value.replace(/[&<>]/g, ch => ({'&':'&amp;','<':'&lt;','>':'&gt;'}[ch]));
const COPY='<svg viewBox="0 0 24 24" fill="none"><path d="M3 7.5C3 4.9 4.9 3 7.5 3h3C13.1 3 15 4.9 15 7.5v3c0 2.6-1.9 4.5-4.5 4.5h-3C4.9 15 3 13.1 3 10.5zM9 13.5C9 10.9 10.9 9 13.5 9h3c2.6 0 4.5 1.9 4.5 4.5v3c0 2.6-1.9 4.5-4.5 4.5h-3C10.9 21 9 19.1 9 16.5z" stroke="currentColor" stroke-width="1.75" stroke-linejoin="round"/></svg>',OK='<svg viewBox="0 0 24 24" fill="none"><path d="M3 10.98C3 9.35 3.35 9 4.98 9h1.79c.9 0 1.06-.16 1.78-1.1l1.97-3.98c.16-.32.58-1.17 1.36-1.48.77-.32 1.66 0 2 .12 1.13.4 1.48 1.06 1.36 2.14l-.28 2.71C14.85 8.57 15.18 9 16.39 9h.38c3.87 0 4.46 1.21 3.9 4.62l-.51 3.08C19.7 19.42 18.99 20 16.25 20H4.98C3.35 20 3 19.65 3 18.02zM8 9v11" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"/></svg>';
let sequence = 0;
const companionState = {};
async function readState() {
  const response = await fetch('/api/state?compact=1&after=' + sequence, {cache:'no-store'});
  if (!response.ok) throw Error(response.status);
  const state = await response.json();
  companionState.hostBoardOpen = state.hostBoardOpen;
  companionState.verificationProgress = state.verificationProgress;
  for (const packet of state.packets || []) {
    sequence = Math.max(sequence, packet.sequence);
    if (packet.audioMode) companionState.audioMode = packet.audioMode;
    if (packet.isThinking != null) companionState.isThinking = packet.isThinking;
    if (packet.kind === 'question') {
      if (!packet.imageGroupID || packet.imageGroupID !== companionState.imageGroupID) {
        companionState.imageGroupID = packet.imageGroupID;
        companionState.imageURLs = [];
      }
      if (packet.imageURL) companionState.imageURLs.push(packet.imageURL);
      companionState.question = packet.text;
      companionState.questionTranslation = '';
      companionState.text = '';
    } else if (packet.kind === 'translationSettings') {
      companionState.translationSourceLanguage = packet.translationSourceLanguage;
      companionState.translationTargetLanguage = packet.translationTargetLanguage;
      companionState.questionTranslation = '';
    } else if (packet.kind === 'translation' && packet.question === companionState.question) {
      companionState.questionTranslation = packet.questionTranslation;
    } else if (packet.kind === 'answer') {
      if (packet.question && packet.question !== companionState.question) {
        companionState.imageURLs = [];
        companionState.question = packet.question;
        companionState.questionTranslation = '';
      }
      companionState.text = packet.text;
    }
  }
  return companionState;
}

let lastAnswer, active = false, ended = false, pending = null, noticeUntil = 0;

let currentImages = [];
function showQuestion(state) {
  const urls = state.imageURLs || (state.imageURL ? [state.imageURL] : []);
  const gallery = get('shots'), question = get('question');
  if (urls.length !== currentImages.length || urls.some((url, i) => url !== currentImages[i])) {
    currentImages = urls;
    gallery.replaceChildren(...urls.map((url, i) => {
      const button = document.createElement('button');
      const image = document.createElement('img');
      image.alt = (zh ? '查看截图 ' : 'View screenshot ') + (i + 1);
      image.src = url;
      button.append(image);
      button.onclick = () => {
        get('full-shot').src = url;
        get('image-preview').showModal();
      };
      return button;
    }));
  }
  gallery.hidden = urls.length === 0;
  question.hidden = urls.length > 0;
  question.textContent = state.question || (zh ? '等待识别题目…' : 'Waiting for the question…');
  const translation = get('question-translation');
  translation.textContent = state.questionTranslation || '';
  translation.lang = state.translationTargetLanguage || '';
  translation.hidden = urls.length > 0 || !translation.textContent;
}
get('image-preview').onclick = () => get('image-preview').close();

function renderProse(value) {
  const fragments = [];
  // Store inline code and formulas before applying Markdown formatting.
  const tokens = /`[^`\n]+`|\\\[([\s\S]+?)\\\]|\\\((.+?)\\\)|\$\$([\s\S]+?)\$\$|(?<![\\$])\$(?![\s$])([^$\n]+?)\$(?![\d$])|\\begin\{([A-Za-z]+\*?)\}[\s\S]*?\\end\{\5\}/g;
  const marked = value.replace(tokens, (raw, bracket, paren, dollarBlock, dollarInline, environment) => {
    const source = bracket ?? paren ?? dollarBlock ?? dollarInline ?? (environment ? raw : undefined);
    let html = '<code>' + escapeHTML(raw.slice(1, -1)) + '</code>';
    if (source !== undefined) {
      const displayMode = bracket !== undefined || dollarBlock !== undefined || !!environment;
      html = '<span class="formula-source">' + escapeHTML(raw) + '</span>';
      if (window.katex) {
        try {
          const math = window.katex.renderToString(source, {output:'mathml', displayMode, throwOnError:true, trust:false, maxExpand:500});
          html = displayMode ? '<span class="math-display">' + math + '</span>' : math;
        } catch {}
      }
    }
    const index = fragments.push(html) - 1;
    return '\u0001' + index + '\u0002';
  });
  return escapeHTML(marked)
    .replace(/\*\*([^*]+)\*\*/g,'<strong></strong>')
    .replace(/^### (.+)$/gm,'<h3></h3>')
    .replace(/^## (.+)$/gm,'<h2></h2>')
    .replace(/^# (.+)$/gm,'<h1></h1>')
    .replace(/^[-*] (.+)$/gm,'• ')
    .replace(/\n{3,}/g,'\n\n').replace(/\n/g,'<br>')
    .replace(/\u0001(\d+)\u0002/g, (raw, i) => fragments[i] ?? raw);
}

function highlight(line) {
  const tokens = /("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')|(\/\/.*|#.*)|\b(class|def|func|return|if|else|elif|for|while|let|var|public|private|static|import|from|in|try|catch|throw|throws|new|const|int|double|float|bool|void|true|false|null|None|self|this)\b|\b(\d+(?:\.\d+)?)\b/g;
  let result = '', offset = 0;
  for (const match of line.matchAll(tokens)) {
    const style = match[1] ? 'string' : match[2] ? 'comment' : match[3] ? 'keyword' : 'number';
    result += escapeHTML(line.slice(offset, match.index)) + '<span class="' + style + '">' + escapeHTML(match[0]) + '</span>';
    offset = match.index + match[0].length;
  }
  return result + escapeHTML(line.slice(offset));
}

function renderAnswer(value, canRead) {
  if (value === lastAnswer) return;
  lastAnswer = value;
  const answer = get('answer');
  const positions = [...answer.querySelectorAll('.code-scroll')].map(el => [el.scrollLeft, el.scrollTop]);
  const fragment = document.createDocumentFragment();
  let prose = [], code = [], fence = null;
  function flushProse() {
    const div = document.createElement('div');
    div.innerHTML = renderProse(prose.join('\n'));
    if (prose.length) fragment.append(div);
    prose = [];
  }
  function flushCode() {
    const card = document.createElement('div');
    card.className = 'code-card';
    card.innerHTML = '<div class="code-scroll" tabindex="0"><pre></pre></div><button class="copy-code"></button>';
    card.querySelector('pre').innerHTML = code.map((line, i) =>
      '<span class="line-no" aria-hidden="true">' + (i+1) + '</span>' + highlight(line)).join('\n');
    const button = card.querySelector('button');
    const original = code.join('\n');
    button.innerHTML = COPY;
    button.setAttribute('aria-label', zh ? '复制代码' : 'Copy code');
    button.onclick = () => copyCode(original, button);
    fragment.append(card);
    code = [];
  }
  for (const line of value.replace(/\r\n?/g, '\n').split('\n')) {
    const marker = line.trimStart().match(/^(```+|~~~+)(.*)$/);
    if (!fence && marker) {
      flushProse();
      fence = marker[1];
    } else if (fence && marker && marker[1][0] === fence[0] &&
               marker[1].length >= fence.length && !marker[2].trim()) {
      flushCode();
      fence = null;
    } else {
      (fence ? code : prose).push(line);
    }
  }
  if (fence) flushCode(); else flushProse();
  answer.replaceChildren(fragment);
  readAloud?.update(canRead);
  answer.querySelectorAll('.code-scroll').forEach((el, i) => {
    if (positions[i]) [el.scrollLeft, el.scrollTop] = positions[i];
  });
}

async function copyCode(value, button) {
  let copied = false;
  if (navigator.clipboard && window.isSecureContext) {
    try { await navigator.clipboard.writeText(value); copied = true; } catch {}
  } else {
    const field = document.createElement('textarea');
    field.value = value;
    field.style.cssText = 'position:fixed;left:0;top:0;opacity:0;font-size:16px';
    field.readOnly = true;
    document.body.append(field);
    field.select();
    field.setSelectionRange(0, value.length);
    try { copied = document.execCommand('copy'); } catch {}
    field.remove();
  }
  if (!copied) return;
  button.innerHTML = OK;
  button.classList.add('copied');
  setTimeout(() => { button.innerHTML = COPY; button.classList.remove('copied'); }, 1600);
}

const setStatus = value => { get('status').textContent = value; };
function drawControls(mode) {
  buttons.forEach(button => {
    button.disabled = !active || pending !== null || ended;
    button.setAttribute('aria-pressed', String(button.id === (pending || mode)));
  });
  get('end').disabled = !active || ended;
}

async function command(text) {
  const response = await fetch('/api/send', {
    method:'POST', headers:{'Content-Type':'application/json'},
    body:JSON.stringify({kind:'command',text})
  });
  if (!response.ok) throw Error(response.status);
}

async function refresh() {
  if (ended) return;
  try {
    const state = await readState();
    if (ended) return;
    active = state.hostBoardOpen === true;
    showQuestion(state);
    updateTranslationOptions(state);
    const thinking = get('thinking');
    if (state.isThinking && thinking.hidden) {
      thinking.open = true;
      thinking.dataset.started = Date.now();
    }
    thinking.hidden = !state.isThinking;
    if (state.isThinking) {
      const seconds = Math.floor((Date.now() - Number(thinking.dataset.started)) / 1000);
      const line = state.verificationProgress || (zh ? '正在准备回答' : 'Preparing answer');
      get('thinking-progress').textContent = line + ' · ' + seconds + (zh ? ' 秒' : 's');
    }
    renderAnswer(state.isThinking ? '' : (state.text || (zh ? '等待 AI 回答…' : 'Waiting for the AI answer…')), active && !state.isThinking && !!state.text);
    const mode = state.audioMode || 'muted';
    if (pending === mode && !state.audioSwitching) { pending = null; noticeUntil = 0; }
    if (pending && Date.now() > noticeUntil) {
      pending = null;
      noticeUntil = Date.now() + 3000;
      setStatus(zh ? '音频切换未完成，请检查电脑权限' : 'Audio did not switch. Check permissions on the computer.');
    }
    drawControls(mode);
    if (pending) setStatus(zh ? '正在切换音频…' : 'Switching audio…');
    else if (Date.now() >= noticeUntil) setStatus(active ? (zh ? '正在面试中' : 'Interview in progress') :
      (zh ? '等待电脑开始面试…' : 'Waiting for the computer to start…'));
  } catch {
    active = false;
    readAloud?.stop();
    drawControls('muted');
    if (!ended) setStatus(zh ? '连接已断开' : 'Offline');
  } finally {
    if (!ended) setTimeout(refresh, 500);
  }
}
buttons.forEach(button => button.onclick = async () => {
  pending = button.id;
  noticeUntil = Date.now() + 15000;
  drawControls(button.id);
  try { await command('audio:' + button.id); }
  catch {
    pending = null;
    noticeUntil = Date.now() + 3000;
    setStatus(zh ? '音频切换失败，请重试' : 'Audio switch failed. Try again.');
  }
});
get('end').onclick = async () => {
  try {
    await command('session:exit');
    ended = true;
      readAloud?.stop();
    drawControls('muted');
    setStatus(zh ? '面试已结束' : 'Interview ended');
  } catch { setStatus(zh ? '结束失败，请重试' : 'Could not end the interview. Try again.'); }
};
drawControls('muted');
refresh();
</script></body></html>
""";

    private const string ControllerPage = """
<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Jomi Director</title>
<style>
*{box-sizing:border-box}body{margin:0;font-family:Inter,"Segoe UI","SimSun","宋体",serif;background:#f4f7fc;color:#142038}.shell{max-width:900px;margin:auto;padding:24px}.hero{display:flex;justify-content:space-between;align-items:center;margin-bottom:18px}.hero h1{font-size:28px;margin:0}.badge{padding:9px 14px;border-radius:999px;background:#eaf0fb;color:#71809a;font-weight:700}.badge.live{background:#e5f8ee;color:#199653}.card{background:#fff;border:1px solid #e3e9f2;border-radius:24px;padding:24px;margin-bottom:18px;box-shadow:0 12px 36px #213b6410}.label{color:#71809a;font-size:13px;font-weight:800;letter-spacing:.08em}.question-row{display:grid;grid-template-columns:46px 1fr 46px;gap:12px;align-items:center;margin-top:14px}.round{width:46px;height:46px;border:0;border-radius:50%;font-size:25px;background:#edf2f9;color:#63728c}.round:disabled{opacity:.35}.question{min-height:92px;padding:18px;border-radius:17px;background:#f5f7fb;font-size:20px;font-weight:700;line-height:1.45}.shot{display:block;width:100%;max-height:58vh;object-fit:contain;border-radius:12px;background:#111;cursor:zoom-in}.lightbox{position:fixed;inset:0;background:#000d;display:none;align-items:center;justify-content:center;padding:20px;z-index:100;cursor:zoom-out}.lightbox.open{display:flex}.lightbox img{max-width:100%;max-height:100%;object-fit:contain}.meta{color:#8290a8;font-size:13px;margin-top:10px;text-align:center}textarea{width:100%;min-height:230px;resize:vertical;border:1px solid #dce3ef;border-radius:17px;padding:17px;font:16px/1.55 inherit;outline:none}textarea:focus{border-color:#3672ff;box-shadow:0 0 0 3px #3672ff18}.actions{display:flex;align-items:center;justify-content:space-between;gap:12px;margin-top:14px}.send{background:#326dff;color:#fff;border:0;border-radius:14px;padding:13px 25px;font-weight:800;font-size:15px}.status{color:#71809a}.empty{color:#99a5b7;font-weight:500}@media(max-width:600px){.shell{padding:14px}.hero h1{font-size:22px}.card{padding:17px;border-radius:19px}.question{font-size:17px}.question-row{grid-template-columns:38px 1fr 38px}.round{width:38px;height:38px}}
</style></head>
<body><main class="shell"><header class="hero"><div><h1>Jomi 导演控制端</h1><div class="status">与 Host 同一网络即可实时控制</div></div><div id="hostBadge" class="badge">连接中…</div></header>
<section class="card"><div class="label">当前问题 / QUESTION</div><div class="question-row"><button id="prev" class="round" onclick="move(-1)">‹</button><div id="question" class="question"><span class="empty">等待 Host 捕获问题…</span></div><button id="next" class="round" onclick="move(1)">›</button></div><div id="questionMeta" class="meta">0 / 0</div></section>
<section class="card"><div class="label">发送 MARKDOWN 内容</div><textarea id="text" placeholder="输入要显示在 Host 提示板上的回答，支持 Markdown…"></textarea><div class="actions"><div id="status" class="status">准备就绪</div><button class="send" onclick="sendAnswer()">发送到提示板</button></div></section></main><div id="lightbox" class="lightbox" onclick="closeImage()"><img id="fullImage" alt="Screenshot"></div>
<script>
let sequence=0, questions=[], index=-1, boardOpen=false;
function render(){let q=questions[index],box=document.getElementById('question'),src=q?.imageURL?q.imageURL+'&v='+encodeURIComponent(q.id):(q?.imageBase64?`data:${q.imageMimeType||'image/png'};base64,${q.imageBase64}`:'');if(src){box.innerHTML=`<img class="shot" alt="Screenshot">`;box.firstChild.src=src;box.firstChild.onclick=()=>openImage(src);box.firstChild.onerror=()=>{box.innerHTML=escapeHtml(q.text||'图片加载失败')}}else box.innerHTML=q?escapeHtml(q.text):'<span class="empty">等待 Host 捕获问题…</span>';document.getElementById('questionMeta').textContent=q?`${index+1} / ${questions.length}`:`0 / 0`;document.getElementById('prev').disabled=index<=0;document.getElementById('next').disabled=index<0||index>=questions.length-1;let badge=document.getElementById('hostBadge');badge.textContent=boardOpen?'Host 提示板已打开':'Host 提示板未打开';badge.className='badge '+(boardOpen?'live':'');}
function openImage(src){document.getElementById('fullImage').src=src;document.getElementById('lightbox').classList.add('open')}function closeImage(){document.getElementById('lightbox').classList.remove('open')}
function escapeHtml(v){let d=document.createElement('div');d.textContent=v||'';return d.innerHTML.replace(/\n/g,'<br>')}
function move(delta){index=Math.max(0,Math.min(questions.length-1,index+delta));render()}
async function poll(){try{let r=await fetch('/api/state?compact=1&after='+sequence,{cache:'no-store'});if(!r.ok)throw Error(r.status);let state=await r.json();boardOpen=!!state.hostBoardOpen;for(let p of state.packets||[]){sequence=Math.max(sequence,p.sequence||0);if((p.kind==='question'||p.kind==='snapshot')&&(p.text||p.imageBase64||p.imageURL)){let existing=questions.findIndex(q=>q.id===(p.questionID||p.questionId));let item={id:p.questionID||p.questionId||String(p.sequence),text:p.text||'',imageBase64:p.imageBase64||'',imageMimeType:p.imageMimeType||'image/png',imageURL:p.imageURL||''};if(existing>=0)questions[existing]=item;else{questions.push(item);index=questions.length-1}}}render();document.getElementById('status').textContent='已连接 · '+(state.mode==='director'?'导演模式':'AI 模式')}catch(e){document.getElementById('status').textContent='连接中断，正在重试…'}finally{setTimeout(poll,900)}}
async function sendAnswer(){let t=document.getElementById('text'),s=document.getElementById('status'),q=questions[index];if(!t.value.trim())return;s.textContent='发送中…';try{let r=await fetch('/api/send',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({kind:'answer',questionID:q?.id,text:t.value})});if(!r.ok)throw Error(r.status);t.value='';s.textContent='已发送到 Host 提示板'}catch(e){s.textContent='发送失败：'+e.message}}
render();poll();
</script></body></html>
""";
}
