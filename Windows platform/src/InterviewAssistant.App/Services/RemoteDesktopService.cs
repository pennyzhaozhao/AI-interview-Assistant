using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Serialization;
using NAudio.Wave;

namespace InterviewAssistant.Services;

/// <summary>
/// Explicitly-authorized, token-protected LAN remote control used by dual-device mode.
/// It never starts until the user selects Remote Control and presses Continue, and it
/// stops with the interview/exit shortcut. Behaviour and web page match the macOS app
/// (InterviewAssistant/Shared/MacRemoteDesktopService.swift).
/// </summary>
public sealed class RemoteDesktopService
{
    /// Longest edge of a streamed frame in pixels; the app is per-monitor DPI aware, so this is
    /// the monitor's real resolution up to 2560 px, which keeps text sharp on the controller.
    private const int MaximumPixelEdge = 2560;
    private const long JpegQuality = 80;

    private readonly object _gate = new();
    private readonly object _audioGate = new();
    private readonly HashSet<string> _controllers = [];
    private readonly HashSet<string> _pressedButtons = [];
    private static readonly ImageCodecInfo JpegEncoder = ImageCodecInfo.GetImageEncoders().First(item => item.FormatID == ImageFormat.Jpeg.Guid);
    private int _selectedDisplay;
    private double _wheelRemainder, _hWheelRemainder;
    private WasapiLoopbackCapture? _audioCapture;
    private BufferedWaveProvider? _audioBuffer;

    public bool IsEnabled { get; private set; }
    public bool ShareAudio { get; private set; }

    public void Enable(bool shareAudio)
    {
        StopAudioSharing();
        ShareAudio = shareAudio && StartAudioSharing();
        IsEnabled = true;
        lock (_gate) _selectedDisplay = 0;
    }

    public void Disable()
    {
        ReleaseHeldInput();
        IsEnabled = false;
        ShareAudio = false;
        StopAudioSharing();
        lock (_gate) _controllers.Clear();
    }

    // ---------------- System audio ----------------

    private bool StartAudioSharing()
    {
        try
        {
            var capture = new WasapiLoopbackCapture();
            var outputFormat = new WaveFormat(capture.WaveFormat.SampleRate, 16, capture.WaveFormat.Channels);
            var buffer = new BufferedWaveProvider(outputFormat)
            {
                BufferDuration = TimeSpan.FromSeconds(3),
                DiscardOnBufferOverflow = true,
                ReadFully = false
            };
            capture.DataAvailable += (_, args) => AppendAudioSamples(args.Buffer, args.BytesRecorded, capture.WaveFormat, buffer);
            capture.RecordingStopped += (_, _) => { };
            lock (_audioGate)
            {
                _audioCapture = capture;
                _audioBuffer = buffer;
            }
            capture.StartRecording();
            return true;
        }
        catch
        {
            StopAudioSharing();
            return false;
        }
    }

    private void StopAudioSharing()
    {
        WasapiLoopbackCapture? capture;
        lock (_audioGate)
        {
            capture = _audioCapture;
            _audioCapture = null;
            _audioBuffer = null;
        }
        if (capture is null) return;
        try { capture.StopRecording(); } catch { }
        capture.Dispose();
    }

    private static void AppendAudioSamples(byte[] source, int count, WaveFormat format, BufferedWaveProvider destination)
    {
        if (count <= 0) return;
        if (format.BitsPerSample == 16)
        {
            destination.AddSamples(source, 0, count - count % 2);
            return;
        }

        var sampleBytes = Math.Max(1, format.BitsPerSample / 8);
        var sampleCount = count / sampleBytes;
        var pcm = new byte[sampleCount * 2];
        for (var index = 0; index < sampleCount; index++)
        {
            double value = format.BitsPerSample switch
            {
                32 when format.Encoding is WaveFormatEncoding.IeeeFloat or WaveFormatEncoding.Extensible => BitConverter.ToSingle(source, index * 4),
                32 => BitConverter.ToInt32(source, index * 4) / (double)int.MaxValue,
                24 => ((source[index * 3] | source[index * 3 + 1] << 8 | source[index * 3 + 2] << 16) << 8 >> 8) / 8388607d,
                _ => 0
            };
            var sample = (short)Math.Round(Math.Clamp(value, -1, 1) * short.MaxValue);
            pcm[index * 2] = (byte)(sample & 0xff);
            pcm[index * 2 + 1] = (byte)((sample >> 8) & 0xff);
        }
        destination.AddSamples(pcm, 0, pcm.Length);
    }

    /// <summary>Returns a complete short WAV segment so browser Web Audio can decode it independently.</summary>
    public byte[] CaptureAudioWav()
    {
        lock (_audioGate)
        {
            if (!IsEnabled || !ShareAudio || _audioBuffer is null || _audioBuffer.BufferedBytes == 0) return [];
            var blockAlign = _audioBuffer.WaveFormat.BlockAlign;
            var maximum = _audioBuffer.WaveFormat.AverageBytesPerSecond / 2;
            if (_audioBuffer.BufferedBytes > maximum)
            {
                var staleCount = _audioBuffer.BufferedBytes - maximum;
                staleCount -= staleCount % blockAlign;
                if (staleCount > 0) _audioBuffer.Read(new byte[staleCount], 0, staleCount);
            }
            var count = Math.Min(_audioBuffer.BufferedBytes, maximum);
            count -= count % blockAlign;
            if (count <= 0) return [];
            var pcm = new byte[count];
            var read = _audioBuffer.Read(pcm, 0, count);
            using var stream = new MemoryStream();
            using (var writer = new WaveFileWriter(stream, _audioBuffer.WaveFormat)) writer.Write(pcm, 0, read);
            return stream.ToArray();
        }
    }

    // ---------------- Displays ----------------

    public sealed record DisplayInfo(int Index, int Width, int Height, bool Main);

    public IReadOnlyList<DisplayInfo> Displays => Monitors().Select((monitor, index) => new DisplayInfo(index, monitor.Bounds.Width, monitor.Bounds.Height, monitor.Primary)).ToList();

    public int SelectedDisplayIndex
    {
        get
        {
            var count = Monitors().Count;
            lock (_gate) return _selectedDisplay < count ? _selectedDisplay : 0;
        }
    }

    private Rectangle SelectedBounds()
    {
        var monitors = Monitors();
        return monitors[SelectedDisplayIndex < monitors.Count ? SelectedDisplayIndex : 0].Bounds;
    }

    /// <summary>Active monitors in physical pixels, primary monitor first.</summary>
    private static List<(Rectangle Bounds, bool Primary)> Monitors()
    {
        var monitors = new List<(Rectangle Bounds, bool Primary)>();
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (handle, _, _, _) =>
        {
            var info = new MONITORINFO { cbSize = Marshal.SizeOf<MONITORINFO>() };
            if (GetMonitorInfo(handle, ref info))
            {
                var r = info.rcMonitor;
                monitors.Add((Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom), (info.dwFlags & 1) != 0));
            }
            return true;
        }, IntPtr.Zero);
        if (monitors.Count == 0)
            monitors.Add((new Rectangle(GetSystemMetrics(76), GetSystemMetrics(77), Math.Max(1, GetSystemMetrics(78)), Math.Max(1, GetSystemMetrics(79))), true));
        return monitors.OrderByDescending(item => item.Primary).ToList();
    }

    // ---------------- Viewers / control state ----------------

    /// <summary>The pointer is drawn into frames only while nobody controls this computer, so a
    /// controller sees just its own pointer.</summary>
    public bool ShowsCursor { get { lock (_gate) return _controllers.Count == 0; } }

    public void SetControlling(string viewerId, bool active)
    {
        lock (_gate)
        {
            if (active) _controllers.Add(viewerId);
            else _controllers.Remove(viewerId);
        }
        if (!active) ReleaseHeldInput();
    }

    // ---------------- Capture ----------------

    public byte[] CaptureJpeg()
    {
        if (!IsEnabled) throw new InvalidOperationException("remote_control_disabled");
        var bounds = SelectedBounds();
        var showsCursor = ShowsCursor;
        using var source = new Bitmap(bounds.Width, bounds.Height, PixelFormat.Format24bppRgb);
        using (var graphics = Graphics.FromImage(source))
        {
            graphics.CopyFromScreen(bounds.Left, bounds.Top, 0, 0, bounds.Size, CopyPixelOperation.SourceCopy);
            if (showsCursor) DrawCursor(graphics, bounds);
        }
        var scale = Math.Min(1d, MaximumPixelEdge / (double)Math.Max(bounds.Width, bounds.Height));
        using var stream = new MemoryStream();
        using var parameters = new EncoderParameters(1);
        parameters.Param[0] = new EncoderParameter(Encoder.Quality, JpegQuality);
        if (scale < 1)
        {
            using var output = new Bitmap(Math.Max(1, (int)Math.Round(bounds.Width * scale)), Math.Max(1, (int)Math.Round(bounds.Height * scale)), PixelFormat.Format24bppRgb);
            using (var graphics = Graphics.FromImage(output))
            {
                graphics.InterpolationMode = InterpolationMode.HighQualityBilinear;
                graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
                graphics.DrawImage(source, 0, 0, output.Width, output.Height);
            }
            output.Save(stream, JpegEncoder, parameters);
        }
        else
        {
            source.Save(stream, JpegEncoder, parameters);
        }
        return stream.ToArray();
    }

    private static void DrawCursor(Graphics graphics, Rectangle bounds)
    {
        var info = new CURSORINFO { cbSize = Marshal.SizeOf<CURSORINFO>() };
        if (!GetCursorInfo(ref info) || (info.flags & 1) == 0 || info.hCursor == IntPtr.Zero) return;
        var hotspotX = 0;
        var hotspotY = 0;
        if (GetIconInfo(info.hCursor, out var iconInfo))
        {
            hotspotX = iconInfo.xHotspot;
            hotspotY = iconInfo.yHotspot;
            if (iconInfo.hbmMask != IntPtr.Zero) DeleteObject(iconInfo.hbmMask);
            if (iconInfo.hbmColor != IntPtr.Zero) DeleteObject(iconInfo.hbmColor);
        }
        var hdc = graphics.GetHdc();
        try
        {
            DrawIconEx(hdc, info.ptScreenPos.X - bounds.Left - hotspotX, info.ptScreenPos.Y - bounds.Top - hotspotY, info.hCursor, 0, 0, 0, IntPtr.Zero, 0x0003);
        }
        finally { graphics.ReleaseHdc(hdc); }
    }

    // ---------------- Clipboard ----------------

    public uint ClipboardSequence => GetClipboardSequenceNumber();

    public string ReadClipboard()
    {
        try
        {
            return System.Windows.Application.Current.Dispatcher.Invoke(() =>
                System.Windows.Clipboard.ContainsText() ? System.Windows.Clipboard.GetText() : "");
        }
        catch { return ""; }
    }

    private static void WriteClipboard(string text)
    {
        try
        {
            System.Windows.Application.Current.Dispatcher.Invoke(() => System.Windows.Clipboard.SetText(text));
        }
        catch { }
    }

    // ---------------- Input ----------------

    /// <summary>Applies a batch in order. Returns the number applied and the first error code
    /// (remote_control_disabled, invalid_command or input_injection_failed).</summary>
    public (int Processed, string? Error) Apply(IReadOnlyList<RemoteInputCommand> commands)
    {
        if (!IsEnabled) return (0, RemoteInputErrors.RemoteControlDisabled);
        var processed = 0;
        foreach (var command in commands)
        {
            var error = Apply(command);
            if (error is not null) return (processed, error);
            processed++;
        }
        return (processed, null);
    }

    public string? Apply(RemoteInputCommand command)
    {
        if (!IsEnabled) return RemoteInputErrors.RemoteControlDisabled;
        switch (command.Type?.ToLowerInvariant())
        {
            case "move":
                return MovePointer(command) ? null : RemoteInputErrors.InvalidCommand;
            case "down":
            case "up":
            {
                var down = command.Type!.Equals("down", StringComparison.OrdinalIgnoreCase);
                var button = NormalizedButton(command.Button);
                if (command.X is not null && command.Y is not null && !MovePointer(command)) return RemoteInputErrors.InvalidCommand;
                lock (_gate)
                {
                    if (down) _pressedButtons.Add(button);
                    else _pressedButtons.Remove(button);
                }
                return SendMouse(MouseFlag(button, down)) ? null : RemoteInputErrors.InputInjectionFailed;
            }
            case "wheel":
                return Scroll(command);
            case "key":
                return SendKey(command);
            case "text":
                return string.IsNullOrEmpty(command.Text) ? RemoteInputErrors.InvalidCommand : SendText(command.Text);
            case "paste":
                if (!string.IsNullOrEmpty(command.Text)) WriteClipboard(command.Text);
                return SendKey(new RemoteInputCommand { Type = "key", Code = "KeyV", Ctrl = true });
            case "clipboard":
                if (command.Text is null) return RemoteInputErrors.InvalidCommand;
                WriteClipboard(command.Text);
                return null;
            case "display":
                if (command.Index is not { } index || index < 0 || index >= Monitors().Count) return RemoteInputErrors.InvalidCommand;
                ReleaseHeldInput();
                lock (_gate) _selectedDisplay = index;
                return null;
            case "release":
                ReleaseHeldInput();
                return null;
            case "control":
                // Handled by the host, which knows which viewer sent it.
                return null;
            default:
                return RemoteInputErrors.InvalidCommand;
        }
    }

    public void ReleaseHeldInput()
    {
        string[] buttons;
        lock (_gate)
        {
            buttons = _pressedButtons.ToArray();
            _pressedButtons.Clear();
        }
        foreach (var button in buttons) SendMouse(MouseFlag(button, false));
    }

    private static string NormalizedButton(string? button) => button?.ToLowerInvariant() switch
    {
        "right" => "right",
        "middle" => "middle",
        _ => "left"
    };

    /// <summary>Moves the pointer to normalized (0…1) coordinates of the selected monitor using
    /// absolute virtual-desktop coordinates, which works across monitors with different DPI.</summary>
    private bool MovePointer(RemoteInputCommand command)
    {
        if (command.X is not { } x || command.Y is not { } y || !double.IsFinite(x) || !double.IsFinite(y)) return false;
        var bounds = SelectedBounds();
        var px = bounds.Left + (int)Math.Round(Math.Clamp(x, 0, 1) * Math.Max(0, bounds.Width - 1));
        var py = bounds.Top + (int)Math.Round(Math.Clamp(y, 0, 1) * Math.Max(0, bounds.Height - 1));
        var vx = GetSystemMetrics(76);
        var vy = GetSystemMetrics(77);
        var vw = Math.Max(2, GetSystemMetrics(78));
        var vh = Math.Max(2, GetSystemMetrics(79));
        var input = new INPUT
        {
            type = INPUT_MOUSE,
            U = new InputUnion
            {
                mi = new MOUSEINPUT
                {
                    dx = (int)Math.Round((px - vx) * 65535d / (vw - 1)),
                    dy = (int)Math.Round((py - vy) * 65535d / (vh - 1)),
                    dwFlags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK
                }
            }
        };
        if (Send([input])) return true;
        return SetCursorPos(px, py);
    }

    private static uint MouseFlag(string button, bool down) => button switch
    {
        "right" => down ? MOUSEEVENTF_RIGHTDOWN : MOUSEEVENTF_RIGHTUP,
        "middle" => down ? MOUSEEVENTF_MIDDLEDOWN : MOUSEEVENTF_MIDDLEUP,
        _ => down ? MOUSEEVENTF_LEFTDOWN : MOUSEEVENTF_LEFTUP
    };

    private static bool SendMouse(uint flags, int data = 0) => Send([new INPUT
    {
        type = INPUT_MOUSE,
        U = new InputUnion { mi = new MOUSEINPUT { dwFlags = flags, mouseData = unchecked((uint)data) } }
    }]);

    private string? Scroll(RemoteInputCommand command)
    {
        if (command.X is not null && command.Y is not null) MovePointer(command);
        // Browser deltas are CSS pixels (≈100 per notch, positive = down); Windows wants 120 per
        // notch with positive = up. Fractions are carried over so smooth scrolling stays smooth.
        var vertical = command.Dy is { } dy ? -dy * 1.2 : (command.Delta ?? 0);
        var horizontal = (command.Dx ?? 0) * 1.2;
        _wheelRemainder += vertical;
        _hWheelRemainder += horizontal;
        var v = (int)Math.Truncate(_wheelRemainder);
        var h = (int)Math.Truncate(_hWheelRemainder);
        _wheelRemainder -= v;
        _hWheelRemainder -= h;
        if (v != 0 && !SendMouse(MOUSEEVENTF_WHEEL, Math.Clamp(v, -2400, 2400))) return RemoteInputErrors.InputInjectionFailed;
        if (h != 0 && !SendMouse(MOUSEEVENTF_HWHEEL, Math.Clamp(h, -2400, 2400))) return RemoteInputErrors.InputInjectionFailed;
        return null;
    }

    private static string? SendText(string text)
    {
        var inputs = new List<INPUT>(text.Length * 2);
        foreach (var character in text)
        {
            inputs.Add(UnicodeInput(character, false));
            inputs.Add(UnicodeInput(character, true));
        }
        return Send(inputs.ToArray()) ? null : RemoteInputErrors.InputInjectionFailed;
    }

    private static string? SendKey(RemoteInputCommand command)
    {
        var (key, extended) = VirtualKey(command.Code, command.Key);
        if (key == 0) return RemoteInputErrors.InvalidCommand;
        var modifiers = new List<ushort>();
        if (command.Ctrl == true) modifiers.Add(VK_CONTROL);
        if (command.Alt == true) modifiers.Add(VK_MENU);
        if (command.Shift == true) modifiers.Add(VK_SHIFT);
        if (command.Meta == true) modifiers.Add(VK_LWIN);
        var inputs = new List<INPUT>();
        inputs.AddRange(modifiers.Select(item => KeyInput(item, false, item == VK_LWIN)));
        inputs.Add(KeyInput(key, false, extended));
        inputs.Add(KeyInput(key, true, extended));
        inputs.AddRange(modifiers.AsEnumerable().Reverse().Select(item => KeyInput(item, true, item == VK_LWIN)));
        return Send(inputs.ToArray()) ? null : RemoteInputErrors.InputInjectionFailed;
    }

    /// <summary>All inputs are accepted or the call failed (e.g. UIPI blocks input to an elevated window).</summary>
    private static bool Send(INPUT[] inputs) => SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<INPUT>()) == inputs.Length;

    private static readonly Dictionary<string, ushort> CodeMap = BuildCodeMap();
    private static readonly HashSet<string> ExtendedCodes =
    [
        "Insert", "Delete", "Home", "End", "PageUp", "PageDown", "ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown",
        "NumpadEnter", "NumpadDivide", "NumLock", "ContextMenu", "PrintScreen", "ControlRight", "AltRight", "MetaLeft", "MetaRight"
    ];

    private static Dictionary<string, ushort> BuildCodeMap()
    {
        var map = new Dictionary<string, ushort>(StringComparer.Ordinal)
        {
            ["Enter"] = 0x0D, ["NumpadEnter"] = 0x0D, ["Tab"] = 0x09, ["Space"] = 0x20, ["Backspace"] = 0x08, ["Escape"] = 0x1B,
            ["Delete"] = 0x2E, ["Insert"] = 0x2D, ["Home"] = 0x24, ["End"] = 0x23, ["PageUp"] = 0x21, ["PageDown"] = 0x22,
            ["ArrowLeft"] = 0x25, ["ArrowUp"] = 0x26, ["ArrowRight"] = 0x27, ["ArrowDown"] = 0x28, ["CapsLock"] = 0x14,
            ["Minus"] = 0xBD, ["Equal"] = 0xBB, ["BracketLeft"] = 0xDB, ["BracketRight"] = 0xDD, ["Backslash"] = 0xDC,
            ["Semicolon"] = 0xBA, ["Quote"] = 0xDE, ["Comma"] = 0xBC, ["Period"] = 0xBE, ["Slash"] = 0xBF, ["Backquote"] = 0xC0,
            ["IntlBackslash"] = 0xE2, ["NumpadMultiply"] = 0x6A, ["NumpadAdd"] = 0x6B, ["NumpadSubtract"] = 0x6D,
            ["NumpadDecimal"] = 0x6E, ["NumpadDivide"] = 0x6F, ["NumLock"] = 0x90, ["ContextMenu"] = 0x5D,
            ["PrintScreen"] = 0x2C, ["ScrollLock"] = 0x91, ["Pause"] = 0x13
        };
        for (var letter = 'A'; letter <= 'Z'; letter++) map["Key" + letter] = letter;
        for (var digit = 0; digit <= 9; digit++)
        {
            map["Digit" + digit] = (ushort)(0x30 + digit);
            map["Numpad" + digit] = (ushort)(0x60 + digit);
        }
        for (var f = 1; f <= 24; f++) map["F" + f] = (ushort)(0x70 + f - 1);
        return map;
    }

    public static (ushort Key, bool Extended) VirtualKey(string? code, string? key)
    {
        if (code is not null && CodeMap.TryGetValue(code, out var value)) return (value, ExtendedCodes.Contains(code));
        if (string.IsNullOrWhiteSpace(key)) return (0, false);
        if (key.Length == 1)
        {
            var scan = VkKeyScan(key[0]);
            return scan == -1 ? ((ushort)0, false) : ((ushort)(scan & 0xFF), false);
        }
        return key.ToLowerInvariant() switch
        {
            "enter" => (0x0D, false), "escape" => (0x1B, false), "backspace" => (0x08, false), "tab" => (0x09, false),
            "delete" => (0x2E, true), "arrowleft" => (0x25, true), "arrowup" => (0x26, true),
            "arrowright" => (0x27, true), "arrowdown" => (0x28, true), "home" => (0x24, true), "end" => (0x23, true),
            "pageup" => (0x21, true), "pagedown" => (0x22, true), "space" => (0x20, false),
            _ => (0, false)
        };
    }

    // ---------------- Web page ----------------

    /// <summary>The remote-control page shared with the macOS app
    /// (shared/remote-control/remote-control.html, copied by scripts/sync_remote_page.py).</summary>
    public static string BuildPage(string token, bool chinese) => RemoteControlPage.Template
        .Replace("__LANG__", chinese ? "zh-CN" : "en", StringComparison.Ordinal)
        .Replace("__PLATFORM__", "windows", StringComparison.Ordinal)
        .Replace("__API__", "/api/remote", StringComparison.Ordinal)
        .Replace("__TOKEN_JSON__", JsonSerializer.Serialize(new[] { token }), StringComparison.Ordinal);

    // ---------------- Native ----------------

    private const uint INPUT_MOUSE = 0, INPUT_KEYBOARD = 1;
    private const ushort VK_SHIFT = 0x10, VK_CONTROL = 0x11, VK_MENU = 0x12, VK_LWIN = 0x5B;
    private const uint MOUSEEVENTF_MOVE = 0x0001, MOUSEEVENTF_ABSOLUTE = 0x8000, MOUSEEVENTF_VIRTUALDESK = 0x4000;
    private const uint MOUSEEVENTF_LEFTDOWN = 0x0002, MOUSEEVENTF_LEFTUP = 0x0004;
    private const uint MOUSEEVENTF_RIGHTDOWN = 0x0008, MOUSEEVENTF_RIGHTUP = 0x0010;
    private const uint MOUSEEVENTF_MIDDLEDOWN = 0x0020, MOUSEEVENTF_MIDDLEUP = 0x0040;
    private const uint MOUSEEVENTF_WHEEL = 0x0800, MOUSEEVENTF_HWHEEL = 0x1000;
    private const uint KEYEVENTF_EXTENDEDKEY = 0x0001, KEYEVENTF_KEYUP = 0x0002, KEYEVENTF_UNICODE = 0x0004;

    private static INPUT KeyInput(ushort key, bool up, bool extended) => new()
    {
        type = INPUT_KEYBOARD,
        U = new InputUnion
        {
            ki = new KEYBDINPUT
            {
                wVk = key,
                wScan = (ushort)MapVirtualKey(key, 0),
                dwFlags = (up ? KEYEVENTF_KEYUP : 0) | (extended ? KEYEVENTF_EXTENDEDKEY : 0)
            }
        }
    };

    private static INPUT UnicodeInput(char character, bool up) => new()
    {
        type = INPUT_KEYBOARD,
        U = new InputUnion { ki = new KEYBDINPUT { wScan = character, dwFlags = KEYEVENTF_UNICODE | (up ? KEYEVENTF_KEYUP : 0) } }
    };

    // INPUT must include MOUSEINPUT (the largest member) so Marshal.SizeOf<INPUT>() matches the
    // native size; SendInput rejects every input when cbSize is wrong.
    [StructLayout(LayoutKind.Sequential)] private struct INPUT { public uint type; public InputUnion U; }
    [StructLayout(LayoutKind.Explicit)] private struct InputUnion { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
    [StructLayout(LayoutKind.Sequential)] private struct MOUSEINPUT { public int dx; public int dy; public uint mouseData; public uint dwFlags; public uint time; public UIntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] private struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public UIntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] private struct POINT { public int X; public int Y; }
    [StructLayout(LayoutKind.Sequential)] private struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
    [StructLayout(LayoutKind.Sequential)] private struct MONITORINFO { public int cbSize; public RECT rcMonitor; public RECT rcWork; public uint dwFlags; }
    [StructLayout(LayoutKind.Sequential)] private struct CURSORINFO { public int cbSize; public int flags; public IntPtr hCursor; public POINT ptScreenPos; }
    [StructLayout(LayoutKind.Sequential)] private struct ICONINFO { [MarshalAs(UnmanagedType.Bool)] public bool fIcon; public int xHotspot; public int yHotspot; public IntPtr hbmMask; public IntPtr hbmColor; }
    private delegate bool MonitorEnumProc(IntPtr monitor, IntPtr hdc, IntPtr rect, IntPtr data);

    [DllImport("user32.dll")] private static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] private static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll", SetLastError = true)] private static extern uint SendInput(uint count, INPUT[] inputs, int size);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern short VkKeyScan(char character);
    [DllImport("user32.dll")] private static extern uint MapVirtualKey(uint code, uint mapType);
    [DllImport("user32.dll")] private static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonitorEnumProc callback, IntPtr data);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern bool GetMonitorInfo(IntPtr monitor, ref MONITORINFO info);
    [DllImport("user32.dll")] private static extern bool GetCursorInfo(ref CURSORINFO info);
    [DllImport("user32.dll")] private static extern bool GetIconInfo(IntPtr icon, out ICONINFO info);
    [DllImport("user32.dll")] private static extern bool DrawIconEx(IntPtr hdc, int x, int y, IntPtr icon, int width, int height, int step, IntPtr brush, int flags);
    [DllImport("user32.dll")] private static extern uint GetClipboardSequenceNumber();
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr handle);
}

public static class RemoteInputErrors
{
    public const string RemoteControlDisabled = "remote_control_disabled";
    public const string InvalidCommand = "invalid_command";
    public const string InputInjectionFailed = "input_injection_failed";
    public const string Unauthorized = "unauthorized";
}

/// <summary>One input event from the web page. Every field except Type is optional: the page
/// only sends what an event needs.</summary>
public sealed class RemoteInputCommand
{
    public string? Type { get; set; }
    public double? X { get; set; }
    public double? Y { get; set; }
    public string? Button { get; set; }
    public double? Dx { get; set; }
    public double? Dy { get; set; }
    public int? Delta { get; set; }
    public string? Code { get; set; }
    public string? Key { get; set; }
    public string? Text { get; set; }
    public int? Index { get; set; }
    public bool? Ctrl { get; set; }
    public bool? Alt { get; set; }
    public bool? Shift { get; set; }
    public bool? Meta { get; set; }
    public int? Clicks { get; set; }
    public bool? Active { get; set; }

    private static readonly JsonSerializerOptions Options = new()
    {
        PropertyNameCaseInsensitive = true,
        NumberHandling = JsonNumberHandling.AllowReadingFromString
    };

    /// <summary>Parses {"events":[...]}, a JSON array, or a single command.</summary>
    public static List<RemoteInputCommand> ParseBatch(string json)
    {
        using var document = JsonDocument.Parse(json);
        var root = document.RootElement;
        if (root.ValueKind == JsonValueKind.Object && root.TryGetProperty("events", out var events) && events.ValueKind == JsonValueKind.Array)
            return events.Deserialize<List<RemoteInputCommand>>(Options) ?? [];
        if (root.ValueKind == JsonValueKind.Array)
            return root.Deserialize<List<RemoteInputCommand>>(Options) ?? [];
        return root.ValueKind == JsonValueKind.Object && root.Deserialize<RemoteInputCommand>(Options) is { } single ? [single] : [];
    }
}
