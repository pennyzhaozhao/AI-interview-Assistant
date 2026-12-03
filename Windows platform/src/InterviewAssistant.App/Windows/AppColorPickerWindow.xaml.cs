using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace InterviewAssistant.Windows;

public partial class AppColorPickerWindow : Window
{
    private const int SpectrumWidth = 380;
    private const int SpectrumHeight = 252;
    private double _hue;
    private double _saturation;
    private double _value;
    private bool _draggingSpectrum;
    private bool _updating;

    public AppColorPickerWindow(Color initialColor)
    {
        InitializeComponent();
        SelectedColor = initialColor;
        RgbToHsv(initialColor, out _hue, out _saturation, out _value);
        Loaded += (_, _) =>
        {
            _updating = true;
            HueSlider.Value = _hue;
            _updating = false;
            RenderSpectrum();
            UpdateSelectionVisuals();
        };
    }

    public Color SelectedColor { get; private set; }

    private void RenderSpectrum()
    {
        var pixels = new byte[SpectrumWidth * SpectrumHeight * 4];
        for (var y = 0; y < SpectrumHeight; y++)
        {
            var value = 1.0 - y / (double)(SpectrumHeight - 1);
            for (var x = 0; x < SpectrumWidth; x++)
            {
                var saturation = x / (double)(SpectrumWidth - 1);
                var color = HsvToRgb(_hue, saturation, value);
                var offset = (y * SpectrumWidth + x) * 4;
                pixels[offset] = color.B;
                pixels[offset + 1] = color.G;
                pixels[offset + 2] = color.R;
                pixels[offset + 3] = 255;
            }
        }
        var bitmap = new WriteableBitmap(SpectrumWidth, SpectrumHeight, 96, 96, PixelFormats.Bgra32, null);
        bitmap.WritePixels(new Int32Rect(0, 0, SpectrumWidth, SpectrumHeight), pixels, SpectrumWidth * 4, 0);
        SpectrumImage.Source = bitmap;
    }

    private void SetFromSpectrum(Point point)
    {
        _saturation = Math.Clamp(point.X / SpectrumHost.ActualWidth, 0, 1);
        _value = 1 - Math.Clamp(point.Y / SpectrumHost.ActualHeight, 0, 1);
        SelectedColor = HsvToRgb(_hue, _saturation, _value);
        UpdateSelectionVisuals();
    }

    private void UpdateSelectionVisuals()
    {
        SelectedPreview.Background = new SolidColorBrush(SelectedColor);
        HexBox.Text = $"#{SelectedColor.R:X2}{SelectedColor.G:X2}{SelectedColor.B:X2}";
        RedText.Text = SelectedColor.R.ToString();
        GreenText.Text = SelectedColor.G.ToString();
        BlueText.Text = SelectedColor.B.ToString();
        Canvas.SetLeft(SpectrumSelector, _saturation * SpectrumHost.ActualWidth - SpectrumSelector.Width / 2);
        Canvas.SetTop(SpectrumSelector, (1 - _value) * SpectrumHost.ActualHeight - SpectrumSelector.Height / 2);
    }

    private void Spectrum_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        _draggingSpectrum = true;
        SpectrumHost.CaptureMouse();
        SetFromSpectrum(e.GetPosition(SpectrumHost));
    }

    private void Spectrum_MouseMove(object sender, MouseEventArgs e)
    {
        if (_draggingSpectrum && e.LeftButton == MouseButtonState.Pressed) SetFromSpectrum(e.GetPosition(SpectrumHost));
    }

    private void Spectrum_MouseLeftButtonUp(object sender, MouseButtonEventArgs e)
    {
        _draggingSpectrum = false;
        SpectrumHost.ReleaseMouseCapture();
    }

    private void HueSlider_ValueChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (_updating || !IsLoaded) return;
        _hue = e.NewValue;
        SelectedColor = HsvToRgb(_hue, _saturation, _value);
        RenderSpectrum();
        UpdateSelectionVisuals();
    }

    private void ApplyHex()
    {
        var text = HexBox.Text.Trim();
        if (!text.StartsWith('#')) text = "#" + text;
        try
        {
            var color = (Color)ColorConverter.ConvertFromString(text);
            SelectedColor = color;
            RgbToHsv(color, out _hue, out _saturation, out _value);
            _updating = true;
            HueSlider.Value = _hue;
            _updating = false;
            RenderSpectrum();
            UpdateSelectionVisuals();
        }
        catch { UpdateSelectionVisuals(); }
    }

    private void HexBox_LostKeyboardFocus(object sender, KeyboardFocusChangedEventArgs e) => ApplyHex();
    private void HexBox_KeyDown(object sender, KeyEventArgs e) { if (e.Key == Key.Enter) { ApplyHex(); Keyboard.ClearFocus(); } }
    private void TitleBar_MouseLeftButtonDown(object sender, MouseButtonEventArgs e) { if (e.ChangedButton == MouseButton.Left) DragMove(); }
    private void Cancel_Click(object sender, RoutedEventArgs e) { DialogResult = false; Close(); }
    private void Confirm_Click(object sender, RoutedEventArgs e) { ApplyHex(); DialogResult = true; Close(); }

    private static Color HsvToRgb(double hue, double saturation, double value)
    {
        hue = (hue % 360 + 360) % 360;
        var chroma = value * saturation;
        var x = chroma * (1 - Math.Abs(hue / 60 % 2 - 1));
        var m = value - chroma;
        double r;
        double g;
        double b;
        if (hue < 60)
        {
            r = chroma; g = x; b = 0.0;
        }
        else if (hue < 120)
        {
            r = x; g = chroma; b = 0.0;
        }
        else if (hue < 180)
        {
            r = 0.0; g = chroma; b = x;
        }
        else if (hue < 240)
        {
            r = 0.0; g = x; b = chroma;
        }
        else if (hue < 300)
        {
            r = x; g = 0.0; b = chroma;
        }
        else
        {
            r = chroma; g = 0.0; b = x;
        }
        return Color.FromRgb((byte)Math.Round((r + m) * 255), (byte)Math.Round((g + m) * 255), (byte)Math.Round((b + m) * 255));
    }

    private static void RgbToHsv(Color color, out double hue, out double saturation, out double value)
    {
        var r = color.R / 255.0; var g = color.G / 255.0; var b = color.B / 255.0;
        var max = Math.Max(r, Math.Max(g, b)); var min = Math.Min(r, Math.Min(g, b)); var delta = max - min;
        hue = delta == 0 ? 0 : max == r ? 60 * (((g - b) / delta) % 6) : max == g ? 60 * ((b - r) / delta + 2) : 60 * ((r - g) / delta + 4);
        if (hue < 0) hue += 360;
        saturation = max == 0 ? 0 : delta / max;
        value = max;
    }
}
