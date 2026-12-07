using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using System.Runtime.InteropServices;

namespace InterviewAssistant.Windows;

public partial class FloatingAnswerWindow : Window
{
    private double _visibility;
    private readonly DispatcherTimer _backgroundSampler;
    private readonly DispatcherTimer _hideTimer;
    private Color _adaptiveColor = Colors.White;
    private bool _isTextVisible = true;
    private bool _isDraggingText;
    private readonly double _hideAfterSeconds;
    /// <param name="hideAfterSeconds">Seconds the answer stays visible after it changes; 0 keeps it visible.</param>
    public FloatingAnswerWindow(double visibility, Point? startPosition = null, double hideAfterSeconds = 5, double fontSize = 22)
    {
        InitializeComponent();
        // Keep floating answers out of screenshots and screen sharing whenever the
        // same privacy preference used by the regular prompter is enabled. Protect
        // must run before Show() so it can select the non-layered compatibility
        // path on Windows versions that reject capture affinity on layered windows.
        CaptureExclusion.Protect(this, "FloatingAnswer");
        _visibility = Math.Clamp(visibility, 0, 1);
        _hideAfterSeconds = Math.Clamp(hideAfterSeconds, 0, 3600);
        AnswerText.FontSize = Math.Clamp(fontSize, 12, 48);
        ApplyVisibility();
        var area = SystemParameters.WorkArea;
        // AnswerText has 18 px padding; offset the transparent window so the visible
        // A/answer begins at the exact preview glyph position selected in the dialog.
        Left = startPosition is { } point ? point.X - 18 : area.Left + (area.Width - Width) / 2;
        Top = startPosition is { } start ? start.Y - 18 : area.Top + area.Height * 0.18;
        _backgroundSampler = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(700) };
        _backgroundSampler.Tick += (_, _) => SampleBackgroundColor();
        _backgroundSampler.Start();
        _hideTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(Math.Max(0.1, _hideAfterSeconds)) };
        _hideTimer.Tick += (_, _) => { _hideTimer.Stop(); _isTextVisible = false; ApplyVisibility(); };
        Loaded += (_, _) => RevealAndScheduleHide();
        Closed += (_, _) => { _backgroundSampler.Stop(); _hideTimer.Stop(); };
    }
    public void SetAnswer(string text) => Dispatcher.Invoke(() => { AnswerText.Text = text; RevealAndScheduleHide(); });
    public void AdjustVisibility(double delta)
    {
        // First press while hidden only wakes the answer. The next press adjusts it.
        if (!_isTextVisible) { RevealAndScheduleHide(); return; }
        _visibility = Math.Clamp(_visibility + delta, 0, 1);
        RevealAndScheduleHide();
    }
    private void ApplyVisibility()
    {
        var alpha = _isTextVisible ? _visibility : 0;
        AnswerText.Foreground = new SolidColorBrush(Color.FromArgb((byte)Math.Round(alpha * 255), _adaptiveColor.R, _adaptiveColor.G, _adaptiveColor.B));
    }
    private void RevealAndScheduleHide()
    {
        _hideTimer.Stop();
        _isTextVisible = true;
        ApplyVisibility();
        if (!_isDraggingText && _hideAfterSeconds > 0) _hideTimer.Start();
    }
    private void SampleBackgroundColor()
    {
        var dc = GetDC(nint.Zero);
        if (dc == nint.Zero) return;
        try
        {
            // Sample an empty padded corner of the transparent window, then stay close to that
            // background color so the text remains readable nearby without becoming high contrast.
            var pixel = GetPixel(dc, (int)Left + 6, (int)Top + 6);
            if (pixel == uint.MaxValue) return;
            var red = (byte)(pixel & 0xff);
            var green = (byte)((pixel >> 8) & 0xff);
            var blue = (byte)((pixel >> 16) & 0xff);
            var luminance = red * 0.2126 + green * 0.7152 + blue * 0.0722;
            var offset = luminance > 128 ? -34 : 34;
            _adaptiveColor = Color.FromRgb(Shift(red, offset), Shift(green, offset), Shift(blue, offset));
            ApplyVisibility();
        }
        finally { _ = ReleaseDC(nint.Zero, dc); }
    }
    private static byte Shift(byte value, int offset) => (byte)Math.Clamp(value + offset, 0, 255);
    private void DragSurface_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton != MouseButton.Left) return;
        _isDraggingText = true;
        _hideTimer.Stop();
        _isTextVisible = true;
        ApplyVisibility();
        try { DragMove(); }
        finally
        {
            _isDraggingText = false;
            RevealAndScheduleHide();
        }
    }

    [DllImport("user32.dll")] private static extern nint GetDC(nint window);
    [DllImport("user32.dll")] private static extern int ReleaseDC(nint window, nint dc);
    [DllImport("gdi32.dll")] private static extern uint GetPixel(nint dc, int x, int y);
}
