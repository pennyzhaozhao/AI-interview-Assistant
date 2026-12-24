using System.IO;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using InterviewAssistant.Services;
using QRCoder;

namespace InterviewAssistant.Windows;

public enum FormalInterviewLaunchMode { Computer, ScanCompanion, FloatingText, RemoteControl }

public partial class FormalInterviewOptionsWindow : Window
{
    public FormalInterviewLaunchMode LaunchMode { get; private set; } = FormalInterviewLaunchMode.ScanCompanion;
    public bool AnswerOnlySelected => LaunchMode switch
    {
        FormalInterviewLaunchMode.ScanCompanion => ScanAnswerOnly.IsChecked == true,
        FormalInterviewLaunchMode.FloatingText => AnswerOnly.IsChecked == true,
        _ => false
    };
    public double TextOpacity => OpacitySlider.Value / 100;
    public double FloatingTextFontSize => Math.Clamp(FontSizeSlider.Value, 12, 48);
    /// <summary>Seconds the floating answer stays visible after it changes; 0 keeps it visible.</summary>
    public double FloatingHideSeconds => ParseHideSeconds(HideSecondsBox.Text) ?? Services.AppServices.Current.DataStore.Data.Preferences.FloatingTextHideSeconds;
    public bool ShareRemoteAudio => RemoteWithAudio.IsChecked == true;
    public Point? FloatingPreviewPosition { get; private set; }
    private bool _isDraggingPreview;
    private Point _previewDragStart;
    private double _previewStartX;
    private double _previewStartY;
    private readonly Dictionary<System.Windows.Controls.Button, object> _originalCopyIcons = new();

    public FormalInterviewOptionsWindow()
    {
        InitializeComponent();
        var labels = new Dictionary<string, string>
        {
            ["ChooseFormalModeText"] = LocalizationManager.Text("Choose Interview Mode"), ["ChooseFormalModeHintText"] = LocalizationManager.Text("Choose the devices and interaction method for this interview."),
            ["DualDeviceModeText"] = LocalizationManager.Text("Dual-device Mode"), ["DualDeviceHintText"] = LocalizationManager.Text("Connect a second device for discreet assistance."),
            ["ComputerModeText"] = LocalizationManager.Text("Computer Mode"), ["ComputerModeHintText"] = LocalizationManager.Text("Use the existing prompt board on this computer."),
            ["InteractionMethodText"] = LocalizationManager.Text("Interaction Method"),
            ["ScanConnectText"] = LocalizationManager.Text("Scan to Connect"), ["FloatingTextText"] = LocalizationManager.Text("Floating Text"), ["RemoteLaterText"] = LocalizationManager.Text("Remote Control"),
            ["ScanWithDeviceText"] = LocalizationManager.Text("Scan with a phone or another device"), ["HiddenBoardHintText"] = LocalizationManager.Text("After continuing, the computer prompt board stays hidden. Answers and audio controls appear on the companion device."),
            ["AnswerOnlyText"] = LocalizationManager.Text("Answer only (no explanation)"), ["TextVisibilityText"] = LocalizationManager.Text("Text visibility"), ["TextSizeText"] = LocalizationManager.Text("Text size"), ["AutoHideAfterText"] = LocalizationManager.Text("Auto-hide after"), ["ZeroKeepsVisibleText"] = LocalizationManager.Text("0 s keeps the text visible."), ["AdaptiveTextHintText"] = LocalizationManager.Text("The draggable text uses an adaptive low-contrast color."),
            ["PreviewText"] = LocalizationManager.Text("Preview"), ["FloatingPreviewText"] = LocalizationManager.Text("A  Floating answer preview"),
            ["CompanionNetworkHintText"] = LocalizationManager.Text("Keep both devices on the same LAN. In a Windows virtual machine, use Bridged Network and allow port 10001 through Windows Firewall."),
            ["RemoteControlTitleText"] = LocalizationManager.Text("Control this computer from another device"), ["ShareNoAudioText"] = LocalizationManager.Text("Share without audio"), ["ShareWithAudioText"] = LocalizationManager.Text("Share with audio"), ["RemoteSecurityHintText"] = LocalizationManager.Text("LAN only. The one-time link expires when the interview ends; use the exit shortcut to revoke control immediately."), ["DualMutedHintText"] = LocalizationManager.Text("Dual-device modes start muted."),
            ["CancelText"] = LocalizationManager.Text("Cancel"), ["ContinueText"] = LocalizationManager.Text("Continue")
        };
        foreach (var label in labels) Resources[label.Key] = label.Value;
        var preferences = AppServices.Current.DataStore.Data.Preferences;
        HideSecondsBox.Text = FormatSeconds(preferences.FloatingTextHideSeconds);
        FontSizeSlider.Value = Math.Clamp(preferences.FloatingTextFontSize, 12, 48);
        var url = $"http://{DirectorConnectionService.GetLocalIPv4Address()}:10001/?companion=1";
        CompanionUrl.Text = url;
        QrImage.Source = CreateQrImage(url);
    }

    public void SetRemoteControlUrl(string url)
    {
        RemoteUrl.Text = url;
        RemoteQrImage.Source = CreateQrImage(url);
        RemoteTab.IsEnabled = true;
    }

    private static BitmapImage CreateQrImage(string value)
    {
        using var data = QRCodeGenerator.GenerateQrCode(value, QRCodeGenerator.ECCLevel.M);
        var bytes = new PngByteQRCode(data).GetGraphic(8);
        var image = new BitmapImage();
        using var stream = new MemoryStream(bytes);
        image.BeginInit(); image.CacheOption = BitmapCacheOption.OnLoad; image.StreamSource = stream; image.EndInit(); image.Freeze();
        return image;
    }

    private void Mode_Changed(object sender, RoutedEventArgs e)
    {
        if (DualPanel is null) return;
        var dualMode = DualMode.IsChecked == true;
        DualPanel.Visibility = dualMode ? Visibility.Visible : Visibility.Collapsed;
        Height = dualMode ? 654 : 380;
        RecenterOnOwner();
    }
    private void Method_Changed(object sender, RoutedEventArgs e)
    {
        if (ScanPanel is null) return;
        ScanPanel.Visibility = ScanTab.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
        TextPanel.Visibility = TextTab.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
        PreviewTextSample.Visibility = TextTab.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
        RemotePanel.Visibility = RemoteTab.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
        ContinueButton.IsEnabled = true;
    }
    private void Continue_Click(object sender, RoutedEventArgs e)
    {
        LaunchMode = ComputerMode.IsChecked == true
            ? FormalInterviewLaunchMode.Computer
            : TextTab.IsChecked == true
                ? FormalInterviewLaunchMode.FloatingText
                : RemoteTab.IsChecked == true
                    ? FormalInterviewLaunchMode.RemoteControl
                    : FormalInterviewLaunchMode.ScanCompanion;
        if (LaunchMode == FormalInterviewLaunchMode.FloatingText)
        {
            var preferences = AppServices.Current.DataStore.Data.Preferences;
            preferences.FloatingTextHideSeconds = FloatingHideSeconds;
            preferences.FloatingTextFontSize = FloatingTextFontSize;
            AppServices.Current.DataStore.ScheduleSave();
            var devicePoint = PreviewTextSample.PointToScreen(new Point(0, 0));
            var source = PresentationSource.FromVisual(PreviewTextSample);
            FloatingPreviewPosition = source?.CompositionTarget?.TransformFromDevice.Transform(devicePoint) ?? devicePoint;
        }
        DialogResult = true;
    }
    private void OpacitySlider_ValueChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (PreviewTextSample is not null) PreviewTextSample.Opacity = e.NewValue / 100;
        UpdateOpacityProgress();
    }
    private static double? ParseHideSeconds(string? text) =>
        double.TryParse(text?.Trim(), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var value) && double.IsFinite(value)
            ? Math.Clamp(Math.Round(value, 1), 0, 3600)
            : null;
    private static string FormatSeconds(double value) => Math.Clamp(value, 0, 3600).ToString("0.#", System.Globalization.CultureInfo.InvariantCulture);
    private void HideSecondsBox_PreviewTextInput(object sender, TextCompositionEventArgs e) => e.Handled = e.Text.Any(character => !char.IsDigit(character) && character != '.');
    private void HideSecondsBox_LostFocus(object sender, RoutedEventArgs e) => HideSecondsBox.Text = FormatSeconds(FloatingHideSeconds);
    private void OpacitySlider_SizeChanged(object sender, SizeChangedEventArgs e) => UpdateOpacityProgress();
    private void FontSizeSlider_SizeChanged(object sender, SizeChangedEventArgs e) => UpdateFontSizeProgress();
    private void FontSizeSlider_ValueChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (PreviewTextSample is not null) PreviewTextSample.FontSize = e.NewValue;
        UpdateFontSizeProgress();
    }
    private void UpdateOpacityProgress()
    {
        if (OpacityProgress is null || VisibilitySliderHost is null || OpacitySlider is null) return;
        var usableWidth = Math.Max(0, VisibilitySliderHost.ActualWidth - 22);
        var fraction = (OpacitySlider.Value - OpacitySlider.Minimum) / (OpacitySlider.Maximum - OpacitySlider.Minimum);
        OpacityProgress.Width = 11 + usableWidth * fraction;
    }
    private void UpdateFontSizeProgress()
    {
        if (FontSizeProgress is null || FontSizeSliderHost is null || FontSizeSlider is null) return;
        var usableWidth = Math.Max(0, FontSizeSliderHost.ActualWidth - 22);
        var fraction = (FontSizeSlider.Value - FontSizeSlider.Minimum) / (FontSizeSlider.Maximum - FontSizeSlider.Minimum);
        FontSizeProgress.Width = 11 + usableWidth * fraction;
    }
    private void PreviewText_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        _isDraggingPreview = true;
        _previewDragStart = e.GetPosition(this);
        _previewStartX = PreviewTextTransform.X;
        _previewStartY = PreviewTextTransform.Y;
        PreviewTextSample.CaptureMouse();
        e.Handled = true;
    }
    private void PreviewText_MouseMove(object sender, MouseEventArgs e)
    {
        if (!_isDraggingPreview || e.LeftButton != MouseButtonState.Pressed) return;
        var current = e.GetPosition(this);
        PreviewTextTransform.X = _previewStartX + current.X - _previewDragStart.X;
        PreviewTextTransform.Y = _previewStartY + current.Y - _previewDragStart.Y;
    }
    private void PreviewText_MouseLeftButtonUp(object sender, MouseButtonEventArgs e)
    {
        _isDraggingPreview = false;
        PreviewTextSample.ReleaseMouseCapture();
        e.Handled = true;
    }
    private void RecenterOnOwner()
    {
        if (!IsLoaded || Owner is null) return;
        Left = Owner.Left + Math.Max(0, (Owner.ActualWidth - Width) / 2);
        Top = Owner.Top + Math.Max(0, (Owner.ActualHeight - Height) / 2);
    }
    private void Cancel_Click(object sender, RoutedEventArgs e) { DialogResult = false; }
    private void CompanionUrl_CopyClick(object sender, RoutedEventArgs e) => CopyUrl(CompanionUrl.Text, CompanionCopyButton);
    private void RemoteUrl_CopyClick(object sender, RoutedEventArgs e) => CopyUrl(RemoteUrl.Text, RemoteCopyButton);

    private async void CopyUrl(string text, System.Windows.Controls.Button button)
    {
        if (string.IsNullOrWhiteSpace(text)) return;
        try { Clipboard.SetText(text); }
        catch (System.Runtime.InteropServices.ExternalException) { return; }

        _originalCopyIcons.TryAdd(button, button.Content);
        var successIcon = new System.Windows.Controls.TextBlock
        {
            Text = "\uE73E",
            FontFamily = new System.Windows.Media.FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"),
            FontSize = 18,
            Foreground = new System.Windows.Media.SolidColorBrush(System.Windows.Media.Color.FromRgb(0x20, 0xB2, 0x5A))
        };
        button.Content = successIcon;
        await Task.Delay(TimeSpan.FromSeconds(2));
        if (ReferenceEquals(button.Content, successIcon) && _originalCopyIcons.Remove(button, out var originalIcon))
            button.Content = originalIcon;
    }
    private void TitleBar_MouseLeftButtonDown(object sender, MouseButtonEventArgs e) { if (e.ChangedButton == MouseButton.Left) DragMove(); }
}
