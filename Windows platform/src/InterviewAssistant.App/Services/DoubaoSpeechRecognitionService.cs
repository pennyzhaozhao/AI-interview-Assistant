using System.IO;
using System.IO.Compression;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json;
using NAudio.Wave;

namespace InterviewAssistant.Services;

internal sealed class DoubaoSpeechRecognitionService : IDisposable
{
    private static readonly Guid IeeeFloatSubFormat = new("00000003-0000-0010-8000-00AA00389B71");
    private ClientWebSocket? _socket;
    private IWaveIn? _capture;
    private CancellationTokenSource? _cancellation;
    private int _sequence;
    private double _resamplePosition;
    /// Loopback audio arrives in ~10 ms buffers; it is re-chunked into 200 ms packets
    /// (the size microphone capture already uses and Doubao's streaming API expects).
    private readonly List<byte> _loopbackPending = [];
    private const int PacketBytes = 16000 * 2 / 5;
    private readonly object _lifecycleGate = new();
    private int _lifecycleGeneration;
    private readonly SemaphoreSlim _sendGate = new(1, 1);
    // Audio of the utterance currently being recognized (16 kHz mono), used for speaker verification.
    private readonly List<float> _utteranceAudio = [];
    private readonly object _utteranceGate = new();
    private const int MaxUtteranceSamples = 16_000 * 20;
    /// WASAPI loopback delivers no data while Windows is silent, and Doubao closes a stream that receives no audio
    /// for a while (the interviewer is quiet while the candidate answers). Gaps are filled with silence packets.
    private Timer? _silenceKeepAlive;
    private long _lastPacketTicks;
    // Unexpected disconnects while listening are reconnected with the same settings.
    private string _languageCode = "zh-CN";
    private bool _systemAudio;
    private int _reconnectAttempts;

    public event Action<string>? Recognized;
    public event Action<string>? PartialRecognized;
    public event Action<string>? StatusChanged;

    public async Task<bool> StartAsync(string languageCode, bool systemAudio)
    {
        Stop();
        _languageCode = languageCode;
        _systemAudio = systemAudio;
        var generation = Volatile.Read(ref _lifecycleGeneration);
        var store = AppServices.Current.DataStore;
        var appId = AppServices.Current.Credentials.Read("speech-app-id").Trim();
        var token = AppServices.Current.Credentials.Read("speech-access-token").Trim();
        var resource = store.Data.Preferences.SpeechResourceId.Trim();
        if (appId.Length == 0 || token.Length == 0 || resource.Length == 0)
        {
            StatusChanged?.Invoke("Enter the Doubao Voice App ID, Access Token, and recognition model first.");
            return false;
        }

        try
        {
            _cancellation = new CancellationTokenSource();
            _socket = await ConnectAsync(appId, token, resource, TimeSpan.FromSeconds(25), _cancellation.Token);
            // Auto (follow the interviewer): send no language, so Chinese and English are recognized together.
            var language = languageCode.Equals("auto", StringComparison.OrdinalIgnoreCase)
                ? null
                : languageCode.StartsWith("zh", StringComparison.OrdinalIgnoreCase) ? "zh-CN" : "en-US";
            await SendInitializationAsync(language, _cancellation.Token);
            _ = ReceiveLoopAsync(generation, _cancellation.Token);
            lock (_lifecycleGate)
            {
                if (generation != _lifecycleGeneration) return false;
                StartCapture(systemAudio);
                Interlocked.Exchange(ref _lastPacketTicks, Environment.TickCount64);
                if (systemAudio) _silenceKeepAlive = new Timer(_ => SendSilenceIfIdle(), null, 200, 200);
            }
            StatusChanged?.Invoke(systemAudio ? "Listening to system audio with Doubao Voice…" : "Listening with Doubao Voice…");
            return true;
        }
        catch (Exception exception)
        {
            Stop();
            StatusChanged?.Invoke($"Doubao Voice could not start: {FriendlyError(exception)}");
            return false;
        }
    }

    internal static async Task<ClientWebSocket> ConnectAsync(string appId, string token, string resource, TimeSpan timeout, CancellationToken cancellationToken)
    {
        var socket = new ClientWebSocket();
        var requestId = Guid.NewGuid().ToString("N");
        socket.Options.SetRequestHeader("X-Api-Request-Id", requestId);
        socket.Options.SetRequestHeader("X-Api-Connect-Id", requestId);
        socket.Options.SetRequestHeader("X-Api-Resource-Id", resource);
        socket.Options.SetRequestHeader("X-Api-Sequence", "-1");
        socket.Options.SetRequestHeader("X-Api-App-Key", appId);
        socket.Options.SetRequestHeader("X-Api-Access-Key", token);
        using var timeoutSource = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeoutSource.CancelAfter(timeout);
        try
        {
            await socket.ConnectAsync(new Uri("wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async"), timeoutSource.Token);
            return socket;
        }
        catch
        {
            socket.Dispose();
            throw;
        }
    }

    internal static string FriendlyError(Exception exception) => exception is OperationCanceledException
        ? "connection timed out. Check that Windows can access openspeech.bytedance.com and that no proxy/firewall is blocking WebSocket traffic."
        : exception.Message;

    internal static async Task TestConnectionAsync(string appId, string token, string resource, CancellationToken cancellationToken)
    {
        using var service = new DoubaoSpeechRecognitionService();
        service._cancellation = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        service._socket = await ConnectAsync(appId, token, resource, TimeSpan.FromSeconds(25), service._cancellation.Token);
        await service.SendInitializationAsync("zh-CN", service._cancellation.Token);
        await Task.Delay(900, service._cancellation.Token);
        if (service._socket.State != WebSocketState.Open) throw new WebSocketException("The provider closed the WebSocket after initialization. Check the App ID, token, and selected plan.");
    }

    private async Task SendInitializationAsync(string? language, CancellationToken cancellationToken)
    {
        var audio = new Dictionary<string, object> { ["format"] = "pcm", ["codec"] = "raw", ["rate"] = 16000, ["bits"] = 16, ["channel"] = 1 };
        if (language is not null) audio["language"] = language;
        var payload = JsonSerializer.SerializeToUtf8Bytes(new
        {
            user = new { uid = $"user_{Guid.NewGuid():N}" },
            audio,
            request = new
            {
                model_name = "bigmodel", enable_itn = true, enable_punc = true, enable_ddc = true,
                show_utterances = true, enable_accelerate_text = true, enable_nonstream = true,
                end_window_size = 900, force_to_speech_time = 1000
            }
        });
        await SendFrameAsync(0x01, 0x01, 0x01, 0x01, Interlocked.Increment(ref _sequence), Gzip(payload), cancellationToken);
    }

    private void StartCapture(bool systemAudio)
    {
        _capture = systemAudio
            ? new WasapiLoopbackCapture()
            : new WaveInEvent { WaveFormat = new WaveFormat(16000, 16, 1), BufferMilliseconds = 200 };
        _capture.DataAvailable += Capture_DataAvailable;
        _capture.RecordingStopped += (_, args) => { if (args.Exception is not null) StatusChanged?.Invoke(args.Exception.Message); };
        _capture.StartRecording();
    }

    private async void Capture_DataAvailable(object? sender, WaveInEventArgs e)
    {
        var capture = _capture;
        var socket = _socket;
        var cancellation = _cancellation;
        if (capture is null || socket?.State != WebSocketState.Open || cancellation is null) return;
        try
        {
            byte[] pcm;
            if (capture is WasapiLoopbackCapture loopback)
            {
                var converted = ConvertLoopbackToPcm16(e.Buffer.AsSpan(0, e.BytesRecorded), loopback.WaveFormat);
                lock (_loopbackPending)
                {
                    _loopbackPending.AddRange(converted);
                    if (_loopbackPending.Count < PacketBytes) return;
                    pcm = _loopbackPending.GetRange(0, PacketBytes).ToArray();
                    _loopbackPending.RemoveRange(0, PacketBytes);
                }
            }
            else
            {
                pcm = e.Buffer.AsSpan(0, e.BytesRecorded).ToArray();
            }
            if (pcm.Length == 0) return;
            AppendUtteranceAudio(pcm);
            Interlocked.Exchange(ref _lastPacketTicks, Environment.TickCount64);
            await SendFrameAsync(0x02, 0x01, 0x00, 0x01, null, Gzip(pcm), cancellation.Token);
        }
        catch (Exception exception) when (exception is not OperationCanceledException)
        {
            StatusChanged?.Invoke($"Doubao audio upload failed: {exception.Message}");
        }
    }

    private void AppendUtteranceAudio(byte[] pcm16)
    {
        lock (_utteranceGate)
        {
            for (var offset = 0; offset + 1 < pcm16.Length; offset += 2)
                _utteranceAudio.Add(BitConverter.ToInt16(pcm16, offset) / 32768f);
            var overflow = _utteranceAudio.Count - MaxUtteranceSamples;
            if (overflow > 0) _utteranceAudio.RemoveRange(0, overflow);
        }
    }

    /// <summary>Returns the audio captured since the previous final result and starts a new utterance.</summary>
    public float[] TakeUtteranceAudio()
    {
        lock (_utteranceGate)
        {
            var samples = _utteranceAudio.ToArray();
            _utteranceAudio.Clear();
            return samples;
        }
    }

    private byte[] ConvertLoopbackToPcm16(ReadOnlySpan<byte> source, WaveFormat format)
    {
        var channels = Math.Max(1, format.Channels);
        var sourceRate = Math.Max(1, format.SampleRate);
        var frameBytes = format.BlockAlign;
        if (frameBytes <= 0) return [];
        var frames = source.Length / frameBytes;
        var bytesPerChannel = frameBytes / channels;
        var floatSamples = format.Encoding == WaveFormatEncoding.IeeeFloat
            || format is WaveFormatExtensible extensible && extensible.SubFormat == IeeeFloatSubFormat;
        var ratio = sourceRate / 16000d;
        var samples = new List<short>((int)(frames / ratio) + 1);
        while (_resamplePosition < frames)
        {
            var frame = Math.Min(frames - 1, (int)_resamplePosition);
            double mono = 0;
            for (var channel = 0; channel < channels; channel++)
            {
                var offset = frame * frameBytes + channel * bytesPerChannel;
                mono += ReadNormalizedSample(source, offset, format.BitsPerSample, floatSamples);
            }
            mono /= channels;
            if (double.IsFinite(mono))
                samples.Add((short)Math.Clamp(mono * short.MaxValue, short.MinValue, short.MaxValue));
            _resamplePosition += ratio;
        }
        _resamplePosition -= frames;
        var bytes = new byte[samples.Count * 2];
        Buffer.BlockCopy(samples.ToArray(), 0, bytes, 0, bytes.Length);
        return bytes;
    }

    private static double ReadNormalizedSample(ReadOnlySpan<byte> source, int offset, int bitsPerSample, bool isFloat)
    {
        if (isFloat && bitsPerSample == 32 && offset + 4 <= source.Length)
            return Math.Clamp(BitConverter.ToSingle(source.Slice(offset, 4)), -1f, 1f);
        if (isFloat && bitsPerSample == 64 && offset + 8 <= source.Length)
            return Math.Clamp(BitConverter.ToDouble(source.Slice(offset, 8)), -1d, 1d);
        if (bitsPerSample == 8 && offset < source.Length)
            return (source[offset] - 128) / 128d;
        if (bitsPerSample == 16 && offset + 2 <= source.Length)
            return BitConverter.ToInt16(source.Slice(offset, 2)) / 32768d;
        if (bitsPerSample == 24 && offset + 3 <= source.Length)
        {
            var value = source[offset] | source[offset + 1] << 8 | source[offset + 2] << 16;
            if ((value & 0x800000) != 0) value |= unchecked((int)0xFF000000);
            return value / 8388608d;
        }
        if (bitsPerSample == 32 && offset + 4 <= source.Length)
            return BitConverter.ToInt32(source.Slice(offset, 4)) / 2147483648d;
        return 0;
    }

    private async Task ReceiveLoopAsync(int generation, CancellationToken cancellationToken)
    {
        var socket = _socket;
        if (socket is null) return;
        var buffer = new byte[128 * 1024];
        var reason = "the server closed the connection";
        try
        {
            while (!cancellationToken.IsCancellationRequested && socket.State == WebSocketState.Open)
            {
                using var message = new MemoryStream();
                WebSocketReceiveResult result;
                do
                {
                    result = await socket.ReceiveAsync(buffer, cancellationToken);
                    if (result.MessageType == WebSocketMessageType.Close)
                    {
                        reason = $"the server closed the connection ({socket.CloseStatus} {socket.CloseStatusDescription})";
                        goto Closed;
                    }
                    message.Write(buffer, 0, result.Count);
                } while (!result.EndOfMessage);
                HandleResponse(message.ToArray());
            }
        }
        catch (OperationCanceledException) { return; }
        catch (Exception exception) { reason = exception.Message; }
        Closed:
        if (cancellationToken.IsCancellationRequested) return;
        await ReconnectAsync(generation, reason);
    }

    /// <summary>Reconnects after an unexpected disconnect instead of silently going deaf for the rest of the interview.</summary>
    private async Task ReconnectAsync(int generation, string reason)
    {
        if (generation != Volatile.Read(ref _lifecycleGeneration)) return;
        var attempt = Interlocked.Increment(ref _reconnectAttempts);
        if (attempt > 5)
        {
            StatusChanged?.Invoke($"Doubao Voice disconnected: {reason}");
            return;
        }
        StatusChanged?.Invoke($"Doubao Voice disconnected ({reason}). Reconnecting…");
        await Task.Delay(TimeSpan.FromSeconds(Math.Min(attempt, 3)));
        if (generation != Volatile.Read(ref _lifecycleGeneration)) return;
        await StartAsync(_languageCode, _systemAudio);
    }

    private void SendSilenceIfIdle()
    {
        var socket = _socket;
        var cancellation = _cancellation;
        if (socket?.State != WebSocketState.Open || cancellation is null) return;
        if (Environment.TickCount64 - Interlocked.Read(ref _lastPacketTicks) < 400) return;
        Interlocked.Exchange(ref _lastPacketTicks, Environment.TickCount64);
        _ = SendSilenceAsync(cancellation.Token);
    }

    private async Task SendSilenceAsync(CancellationToken cancellationToken)
    {
        try
        {
            await SendFrameAsync(0x02, 0x01, 0x00, 0x01, null, Gzip(new byte[PacketBytes]), cancellationToken);
        }
        catch (Exception exception) when (exception is not OperationCanceledException)
        {
            // The receive loop notices a dead connection and reconnects.
        }
        catch (OperationCanceledException) { }
    }

    private void HandleResponse(byte[] frame)
    {
        if (frame.Length < 4) return;
        var type = frame[1] >> 4;
        if (type == 0x0F)
        {
            var message = frame.Length > 12 ? Encoding.UTF8.GetString(frame, 12, frame.Length - 12) : "Unknown provider error";
            StatusChanged?.Invoke($"Doubao Voice error: {message}");
            return;
        }
        var flags = frame[1] & 0x0F;
        _lastFrameFlags = flags;
        Interlocked.Exchange(ref _reconnectAttempts, 0);
        var offset = (frame[0] & 0x0F) * 4;
        if ((flags & 0x01) != 0) offset += 4;
        if ((flags & 0x04) != 0) offset += 4;
        if (frame.Length < offset + 4) return;
        var size = ReadInt32(frame, offset);
        offset += 4;
        if (size <= 0 || frame.Length < offset + size) return;
        var payload = frame.AsSpan(offset, size).ToArray();
        if ((frame[2] & 0x0F) == 1) payload = Gunzip(payload);
        try
        {
            using var document = JsonDocument.Parse(payload);
            var root = document.RootElement;
            if (root.TryGetProperty("payload_msg", out var nested) && nested.ValueKind == JsonValueKind.String)
            {
                using var nestedDocument = JsonDocument.Parse(nested.GetString() ?? "{}");
                EmitResult(nestedDocument.RootElement);
            }
            else EmitResult(root);
        }
        catch { }
    }

    // End time (ms) of the last utterance emitted as final (macOS VolcanoASREngine.lastEmittedUtteranceEndMs).
    // Utterances are de-duplicated by time, not by array index: depending on the mode the server returns either
    // every utterance since the start or only recent ones, and an index skipped every later sentence in that case.
    // result.text is cumulative for the whole session, so it must never be used as "the question".
    private double _lastEmittedUtteranceEndMs = -1;
    private readonly List<string> _recentlyEmittedTexts = [];
    private int _lastFrameFlags;

    private void EmitResult(JsonElement root)
    {
        var flags = _lastFrameFlags;
        var isFinal = (flags & 0x02) != 0
            || (root.TryGetProperty("is_last_package", out var last) && last.ValueKind == JsonValueKind.True);
        var utterances = ResponseUtterances(root);

        if (utterances.Count > 0)
        {
            foreach (var utterance in utterances)
            {
                if (!utterance.TryGetProperty("definite", out var definite) || definite.ValueKind != JsonValueKind.True) continue;
                var text = UtteranceText(utterance);
                if (MarkEmitted(utterance, text)) Recognized?.Invoke(text);
            }
            // Live partial: only the utterances not emitted yet.
            var unfinished = utterances.Where(utterance => !IsEmitted(utterance, UtteranceText(utterance))).ToList();
            var pending = string.Concat(unfinished.Select(UtteranceText)).Trim();
            if (isFinal)
            {
                foreach (var utterance in unfinished) MarkEmitted(utterance, UtteranceText(utterance));
                if (pending.Length > 0) Recognized?.Invoke(pending);
            }
            else if (pending.Length > 0) PartialRecognized?.Invoke(pending);
            return;
        }

        // Providers / responses without utterances: fall back to the plain text.
        var fallback = ExtractText(root).Trim();
        if (fallback.Length == 0) return;
        if (isFinal) Recognized?.Invoke(fallback);
        else PartialRecognized?.Invoke(fallback);
    }

    private static double? UtteranceEndMs(JsonElement utterance) =>
        utterance.TryGetProperty("end_time", out var end) && end.ValueKind == JsonValueKind.Number && end.TryGetDouble(out var value) && value > 0
            ? value
            : null;

    private bool IsEmitted(JsonElement utterance, string text) =>
        UtteranceEndMs(utterance) is { } end ? end <= _lastEmittedUtteranceEndMs : text.Length == 0 || _recentlyEmittedTexts.Contains(text);

    /// <summary>Returns true (and records it) when the utterance has not been emitted yet.</summary>
    private bool MarkEmitted(JsonElement utterance, string text)
    {
        if (text.Length == 0 || IsEmitted(utterance, text)) return false;
        if (UtteranceEndMs(utterance) is { } end) _lastEmittedUtteranceEndMs = end;
        else
        {
            _recentlyEmittedTexts.Add(text);
            if (_recentlyEmittedTexts.Count > 20) _recentlyEmittedTexts.RemoveAt(0);
        }
        return true;
    }

    private static List<JsonElement> ResponseUtterances(JsonElement root)
    {
        var list = new List<JsonElement>();
        if (!root.TryGetProperty("result", out var result)) return list;
        if (result.ValueKind == JsonValueKind.Object && result.TryGetProperty("utterances", out var utterances) && utterances.ValueKind == JsonValueKind.Array)
            list.AddRange(utterances.EnumerateArray().Select(item => item.Clone()));
        else if (result.ValueKind == JsonValueKind.Array)
            foreach (var item in result.EnumerateArray())
                if (item.TryGetProperty("utterances", out var nested) && nested.ValueKind == JsonValueKind.Array)
                    list.AddRange(nested.EnumerateArray().Select(entry => entry.Clone()));
        return list;
    }

    private static string UtteranceText(JsonElement utterance) =>
        utterance.TryGetProperty("text", out var text) && text.ValueKind == JsonValueKind.String ? (text.GetString() ?? "").Trim() : "";

    private static string ExtractText(JsonElement element)
    {
        if (element.ValueKind == JsonValueKind.Object)
        {
            if (element.TryGetProperty("text", out var text) && text.ValueKind == JsonValueKind.String) return text.GetString() ?? "";
            if (element.TryGetProperty("result", out var result)) return ExtractText(result);
            if (element.TryGetProperty("utterances", out var utterances)) return ExtractText(utterances);
            foreach (var property in element.EnumerateObject())
            {
                var found = ExtractText(property.Value);
                if (found.Length > 0) return found;
            }
        }
        if (element.ValueKind == JsonValueKind.Array) return string.Concat(element.EnumerateArray().Select(ExtractText));
        return "";
    }

    /// <param name="sequence">Null assigns the next sequence number inside the send gate, so packets from the capture
    /// thread and the silence keep-alive can never reach the socket out of order (Doubao closes the stream then).</param>
    private async Task SendFrameAsync(byte messageType, byte flags, byte serialization, byte compression, int? sequence, byte[] payload, CancellationToken cancellationToken)
    {
        var socket = _socket ?? throw new InvalidOperationException("Doubao socket is not connected.");
        await _sendGate.WaitAsync(cancellationToken);
        try
        {
        var number = sequence ?? Interlocked.Increment(ref _sequence);
        using var stream = new MemoryStream();
        stream.WriteByte(0x11);
        stream.WriteByte((byte)((messageType << 4) | flags));
        stream.WriteByte((byte)((serialization << 4) | compression));
        stream.WriteByte(0);
        WriteInt32(stream, number);
        WriteInt32(stream, payload.Length);
        stream.Write(payload);
        await socket.SendAsync(stream.ToArray(), WebSocketMessageType.Binary, true, cancellationToken);
        }
        finally
        {
            _sendGate.Release();
        }
    }

    private static byte[] Gzip(byte[] data) { using var output = new MemoryStream(); using (var gzip = new GZipStream(output, CompressionLevel.Fastest, true)) gzip.Write(data); return output.ToArray(); }
    private static byte[] Gunzip(byte[] data) { using var input = new MemoryStream(data); using var gzip = new GZipStream(input, CompressionMode.Decompress); using var output = new MemoryStream(); gzip.CopyTo(output); return output.ToArray(); }
    private static void WriteInt32(Stream stream, int value) { stream.WriteByte((byte)(value >> 24)); stream.WriteByte((byte)(value >> 16)); stream.WriteByte((byte)(value >> 8)); stream.WriteByte((byte)value); }
    private static int ReadInt32(byte[] data, int offset) => (data[offset] << 24) | (data[offset + 1] << 16) | (data[offset + 2] << 8) | data[offset + 3];

    public void Stop()
    {
        lock (_lifecycleGate)
        {
            _lifecycleGeneration++;
            _silenceKeepAlive?.Dispose();
            _silenceKeepAlive = null;
            try { _capture?.StopRecording(); } catch { }
            _capture?.Dispose();
            _capture = null;
            _cancellation?.Cancel();
            _cancellation?.Dispose();
            _cancellation = null;
            _socket?.Abort();
            _socket?.Dispose();
            _socket = null;
            _sequence = 0;
            _resamplePosition = 0;
            lock (_loopbackPending) _loopbackPending.Clear();
            lock (_utteranceGate) _utteranceAudio.Clear();
            _lastEmittedUtteranceEndMs = -1;
            _recentlyEmittedTexts.Clear();
        }
    }

    public void Dispose() => Stop();
}
