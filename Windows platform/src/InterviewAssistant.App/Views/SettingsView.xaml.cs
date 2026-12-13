using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media.Animation;
using System.Windows.Media;
using System.Windows.Input;
using Microsoft.Win32;
using InterviewAssistant.Services;
namespace InterviewAssistant.Views;
public partial class SettingsView : UserControl
{
    private bool _isLoadingPassword;
    private bool _isChangingTheme;
    private ViewModels.SettingsViewModel? _subscribedViewModel;
    private SupportFeedbackImage? _feedbackImage;
    private bool? _screenColorTargetIsFont;
    private InterviewAssistant.Windows.PrompterWindow? _prompterThemePreview;

    public SettingsView()
    {
        InitializeComponent();
        // Clicking blank space does not move keyboard focus in WPF, so end a shortcut recording explicitly.
        PreviewMouseDown += (_, _) =>
        {
            if (Keyboard.FocusedElement is TextBox { Tag: InterviewAssistant.Windows.PrompterShortcut } box && !box.IsMouseOver)
                Keyboard.ClearFocus();
        };
        PreviewMouseDown += PickScreenColorOnNextClick;
        Unloaded += (_, _) => ClosePrompterThemePreview();
    }

    /// <summary>Opens a sub page for Jomi: api, shortcuts, feedback or about; anything else shows the main list.</summary>
    public void OpenSection(string section)
    {
        foreach (var panel in new FrameworkElement[] { PrompterThemePanel, FeedbackPanel, ApiConfigPanel, VoicesPanel, ShortcutsPanel, AboutPanel, PolicyPanel })
            panel.Visibility = Visibility.Collapsed;
        ClosePrompterThemePreview();
        SettingsRootPanel.Visibility = Visibility.Visible;
        switch (section)
        {
            case "api": OpenApiConfig_Click(this, new RoutedEventArgs()); break;
            case "shortcuts": ShowShortcuts_Click(this, null!); break;
            case "feedback": ShowFeedbackHistory_Click(this, new RoutedEventArgs()); break;
            case "about": ShowAbout_Click(this, null!); break;
        }
    }

    // ───────────────────────── Keyboard shortcuts ─────────────────────────

    private void ShowShortcuts_Click(object sender, MouseButtonEventArgs e)
    {
        SettingsRootPanel.Visibility = Visibility.Collapsed;
        ApiConfigPanel.Visibility = Visibility.Collapsed;
        ShortcutsPanel.Visibility = Visibility.Visible;
        ShortcutStatusText.Text = "";
        BuildShortcutRows();
    }

    private void BackFromShortcuts_Click(object sender, RoutedEventArgs e)
    {
        Keyboard.ClearFocus();
        ShortcutsPanel.Visibility = Visibility.Collapsed;
        SettingsRootPanel.Visibility = Visibility.Visible;
    }

    private void ShowPrompterTheme_Click(object sender, MouseButtonEventArgs e)
    {
        SettingsRootPanel.Visibility = Visibility.Collapsed;
        PrompterThemePanel.Visibility = Visibility.Visible;
        UpdatePrompterThemeControls();
        if (DataContext is ViewModels.SettingsViewModel)
        {
            _prompterThemePreview = InterviewAssistant.Windows.PrompterWindow.CreateThemePreview();
            _prompterThemePreview.Closed += (_, _) => _prompterThemePreview = null;
            _prompterThemePreview.Show();
        }
    }

    private void BackFromPrompterTheme_Click(object sender, RoutedEventArgs e)
    {
        Keyboard.ClearFocus();
        PrompterThemePanel.Visibility = Visibility.Collapsed;
        ClosePrompterThemePreview();
        SettingsRootPanel.Visibility = Visibility.Visible;
    }

    private void ClosePrompterThemePreview()
    {
        var preview = _prompterThemePreview;
        _prompterThemePreview = null;
        preview?.Close();
    }

    private void PickBackgroundColor_Click(object sender, RoutedEventArgs e) => PickPrompterColor(font: false);
    private void PickFontColor_Click(object sender, RoutedEventArgs e) => PickPrompterColor(font: true);
    private void PickBackgroundFromScreen_Click(object sender, RoutedEventArgs e) => BeginScreenColorPick(font: false);
    private void PickFontFromScreen_Click(object sender, RoutedEventArgs e) => BeginScreenColorPick(font: true);
    private void AddBackgroundColor_Click(object sender, RoutedEventArgs e) => AddRecentPrompterColor(font: false);
    private void AddFontColor_Click(object sender, RoutedEventArgs e) => AddRecentPrompterColor(font: true);

    private void RestoreDefaultPrompterStyle_Click(object sender, RoutedEventArgs e)
    {
        if (DataContext is not ViewModels.SettingsViewModel viewModel) return;
        viewModel.PrompterBackgroundColor = "#000000";
        viewModel.PrompterFontColor = "#FFFFFF";
        viewModel.PrompterBackgroundOpacity = 0.91;
        viewModel.PrompterFontSize = 17;
        viewModel.PrompterWidth = 600;
        viewModel.PrompterHeight = 240;
        UpdatePrompterThemeControls();
    }

    private void PickPrompterColor(bool font)
    {
        if (DataContext is not ViewModels.SettingsViewModel viewModel) return;
        var current = font ? viewModel.PrompterFontColor : viewModel.PrompterBackgroundColor;
        var initial = (Color)ColorConverter.ConvertFromString(current);
        var dialog = new InterviewAssistant.Windows.AppColorPickerWindow(initial) { Owner = Window.GetWindow(this) };
        if (dialog.ShowDialog() != true) return;
        var selected = dialog.SelectedColor;
        var value = $"#{selected.R:X2}{selected.G:X2}{selected.B:X2}";
        if (font) viewModel.PrompterFontColor = value;
        else viewModel.PrompterBackgroundColor = value;
        UpdatePrompterThemeControls();
    }

    private void BeginScreenColorPick(bool font)
    {
        _screenColorTargetIsFont = font;
        Cursor = Cursors.Cross;
        Mouse.Capture(this, CaptureMode.Element);
    }

    private void PickScreenColorOnNextClick(object sender, MouseButtonEventArgs e)
    {
        if (_screenColorTargetIsFont is not bool font || DataContext is not ViewModels.SettingsViewModel viewModel) return;
        e.Handled = true;
        _screenColorTargetIsFont = null;
        Cursor = null;
        Mouse.Capture(null);
        if (!GetCursorPos(out var point)) return;
        var desktop = GetDC(IntPtr.Zero);
        if (desktop == IntPtr.Zero) return;
        var pixel = GetPixel(desktop, point.X, point.Y);
        ReleaseDC(IntPtr.Zero, desktop);
        if (pixel == 0xFFFFFFFF) return;
        var value = FromColorRef(pixel);
        if (font) viewModel.PrompterFontColor = value;
        else viewModel.PrompterBackgroundColor = value;
        UpdatePrompterThemeControls();
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativePoint { public int X; public int Y; }
    private static string FromColorRef(uint color) => string.Format("#{0:X2}{1:X2}{2:X2}", color & 0xFF, (color >> 8) & 0xFF, (color >> 16) & 0xFF);
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out NativePoint point);
    [DllImport("user32.dll")] private static extern IntPtr GetDC(IntPtr window);
    [DllImport("user32.dll")] private static extern int ReleaseDC(IntPtr window, IntPtr dc);
    [DllImport("gdi32.dll")] private static extern uint GetPixel(IntPtr dc, int x, int y);

    private void AddRecentPrompterColor(bool font)
    {
        if (DataContext is not ViewModels.SettingsViewModel viewModel) return;
        var preferences = AppServices.Current.DataStore.Data.Preferences;
        var value = font ? viewModel.PrompterFontColor : viewModel.PrompterBackgroundColor;
        preferences.PrompterRecentFontColors ??= [];
        preferences.PrompterRecentBackgroundColors ??= [];
        var colors = font ? preferences.PrompterRecentFontColors : preferences.PrompterRecentBackgroundColors;
        colors.RemoveAll(item => string.Equals(item, value, StringComparison.OrdinalIgnoreCase));
        colors.Insert(0, value);
        if (colors.Count > 12) colors.RemoveRange(12, colors.Count - 12);
        AppServices.Current.DataStore.ScheduleSave();
        UpdatePrompterThemeControls();
    }

    private void UpdatePrompterThemeControls()
    {
        if (DataContext is not ViewModels.SettingsViewModel viewModel) return;
        BackgroundColorButton.Background = BrushFromHex(viewModel.PrompterBackgroundColor);
        FontColorButton.Background = BrushFromHex(viewModel.PrompterFontColor);
        var preferences = AppServices.Current.DataStore.Data.Preferences;
        preferences.PrompterRecentFontColors ??= [];
        preferences.PrompterRecentBackgroundColors ??= [];
        BuildColorSwatches(BackgroundRecentColors, preferences.PrompterRecentBackgroundColors, false);
        BuildColorSwatches(FontRecentColors, preferences.PrompterRecentFontColors, true);
    }

    private void BuildColorSwatches(WrapPanel host, IEnumerable<string> colors, bool font)
    {
        host.Children.Clear();
        foreach (var color in colors)
        {
            var button = new Button
            {
                Width = 28,
                Height = 28,
                Padding = new Thickness(0),
                Margin = new Thickness(0, 0, 6, 0),
                Background = BrushFromHex(color),
                BorderBrush = new SolidColorBrush(Color.FromArgb(70, 127, 127, 127)),
                BorderThickness = new Thickness(1),
                ToolTip = color,
                Tag = color
            };
            button.Click += (_, _) =>
            {
                if (DataContext is not ViewModels.SettingsViewModel viewModel) return;
                if (font) viewModel.PrompterFontColor = color;
                else viewModel.PrompterBackgroundColor = color;
                UpdatePrompterThemeControls();
            };
            var menu = new ContextMenu();
            var delete = new MenuItem { Header = LocalizationManager.Text("Delete color") };
            delete.Click += (_, _) =>
            {
                var preferences = AppServices.Current.DataStore.Data.Preferences;
                preferences.PrompterRecentFontColors ??= [];
                preferences.PrompterRecentBackgroundColors ??= [];
                var savedColors = font ? preferences.PrompterRecentFontColors : preferences.PrompterRecentBackgroundColors;
                savedColors.RemoveAll(item => string.Equals(item, color, StringComparison.OrdinalIgnoreCase));
                AppServices.Current.DataStore.ScheduleSave();
                UpdatePrompterThemeControls();
            };
            menu.Items.Add(delete);
            button.ContextMenu = menu;
            host.Children.Add(button);
        }
    }

    private static Brush BrushFromHex(string value)
    {
        try { return new SolidColorBrush((Color)ColorConverter.ConvertFromString(value)); }
        catch { return Brushes.Black; }
    }

    private static string ShortcutTitle(InterviewAssistant.Windows.PrompterShortcut shortcut) => LocalizationManager.Text(shortcut switch
    {
        InterviewAssistant.Windows.PrompterShortcut.ScrollUp => "Scroll Text Up",
        InterviewAssistant.Windows.PrompterShortcut.ScrollDown => "Scroll Text Down",
        InterviewAssistant.Windows.PrompterShortcut.PreviousQuestion => "Previous Question",
        InterviewAssistant.Windows.PrompterShortcut.NextQuestion => "Next Question",
        InterviewAssistant.Windows.PrompterShortcut.AnswerNewQuestion => "Answer New Question",
        InterviewAssistant.Windows.PrompterShortcut.Screenshot => "Screenshot Shortcut",
        InterviewAssistant.Windows.PrompterShortcut.DeleteScreenshot => "Delete Previous Screenshot",
        InterviewAssistant.Windows.PrompterShortcut.SubmitScreenshots => "Submit Screenshots",
        InterviewAssistant.Windows.PrompterShortcut.CycleAudioMode => "Switch Audio Mode",
        InterviewAssistant.Windows.PrompterShortcut.FloatingTextLighter => "Make Floating Text Lighter",
        InterviewAssistant.Windows.PrompterShortcut.FloatingTextDarker => "Make Floating Text Darker",
        _ => "Exit Dual-device Mode"
    });

    private static string ShortcutGlyph(InterviewAssistant.Windows.PrompterShortcut shortcut) => shortcut switch
    {
        InterviewAssistant.Windows.PrompterShortcut.ScrollUp => "\uE74A",
        InterviewAssistant.Windows.PrompterShortcut.ScrollDown => "\uE74B",
        InterviewAssistant.Windows.PrompterShortcut.PreviousQuestion => "\uE76B",
        InterviewAssistant.Windows.PrompterShortcut.NextQuestion => "\uE76C",
        InterviewAssistant.Windows.PrompterShortcut.AnswerNewQuestion => "\uE8AB",
        InterviewAssistant.Windows.PrompterShortcut.Screenshot => "\uE722",
        InterviewAssistant.Windows.PrompterShortcut.DeleteScreenshot => "\uE74D",
        InterviewAssistant.Windows.PrompterShortcut.SubmitScreenshots => "\uE724",
        InterviewAssistant.Windows.PrompterShortcut.CycleAudioMode => "\uE767",
        InterviewAssistant.Windows.PrompterShortcut.FloatingTextLighter => "\uE706",
        InterviewAssistant.Windows.PrompterShortcut.FloatingTextDarker => "\uE708",
        _ => "\uE711"
    };

    private void BuildShortcutRows()
    {
        ShortcutList.Children.Clear();
        var preferences = AppServices.Current.DataStore.Data.Preferences;
        var all = InterviewAssistant.Windows.PrompterHotkeys.All;
        for (var index = 0; index < all.Length; index++)
        {
            var shortcut = all[index];
            var grid = new Grid { Margin = new Thickness(16, 10, 16, 10), MinHeight = 52 };
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(56) });
            grid.ColumnDefinitions.Add(new ColumnDefinition());
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(260) });
            var tile = new Border { Width = 42, Height = 42, CornerRadius = new CornerRadius(12), HorizontalAlignment = HorizontalAlignment.Left };
            tile.SetResourceReference(Border.BackgroundProperty, "PrimarySoftBrush");
            var glyph = new TextBlock { Text = ShortcutGlyph(shortcut) };
            glyph.SetResourceReference(StyleProperty, "FluentIconStyle");
            glyph.SetResourceReference(TextBlock.ForegroundProperty, "PrimaryBrush");
            tile.Child = glyph;
            grid.Children.Add(tile);
            var title = new TextBlock { Text = ShortcutTitle(shortcut), FontSize = 16, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(title, 1);
            grid.Children.Add(title);
            var box = new TextBox
            {
                Text = InterviewAssistant.Windows.PrompterHotkeys.Display(InterviewAssistant.Windows.PrompterHotkeys.CurrentKey(shortcut, preferences)),
                Tag = shortcut,
                IsReadOnly = true,
                Cursor = Cursors.Hand,
                VerticalAlignment = VerticalAlignment.Center,
                IsUndoEnabled = false
            };
            box.SetResourceReference(StyleProperty, "InputStyle");
            box.GotKeyboardFocus += ShortcutBox_GotKeyboardFocus;
            box.LostKeyboardFocus += ShortcutBox_LostKeyboardFocus;
            box.PreviewKeyDown += ShortcutBox_PreviewKeyDown;
            Grid.SetColumn(box, 2);
            grid.Children.Add(box);
            ShortcutList.Children.Add(grid);
            if (index < all.Length - 1)
            {
                var divider = new Border { Height = 1, Margin = new Thickness(76, 0, 12, 0) };
                divider.SetResourceReference(Border.BackgroundProperty, "BorderBrush");
                ShortcutList.Children.Add(divider);
            }
        }
    }

    private void ShortcutBox_GotKeyboardFocus(object sender, KeyboardFocusChangedEventArgs e)
    {
        if (sender is not TextBox box) return;
        ShortcutStatusText.Text = "";
        box.Text = LocalizationManager.Text("Press the new shortcut…");
        box.SetResourceReference(TextBox.ForegroundProperty, "PrimaryBrush");
    }

    /// <summary>Clicking anywhere else (or switching apps) cancels: the shortcut keeps its saved value.</summary>
    private void ShortcutBox_LostKeyboardFocus(object sender, KeyboardFocusChangedEventArgs e)
    {
        if (sender is not TextBox box || box.Tag is not InterviewAssistant.Windows.PrompterShortcut shortcut) return;
        box.ClearValue(TextBox.ForegroundProperty);
        box.Text = InterviewAssistant.Windows.PrompterHotkeys.Display(
            InterviewAssistant.Windows.PrompterHotkeys.CurrentKey(shortcut, AppServices.Current.DataStore.Data.Preferences));
    }

    private void ShortcutBox_PreviewKeyDown(object sender, KeyEventArgs e)
    {
        e.Handled = true;
        if (sender is not TextBox box || box.Tag is not InterviewAssistant.Windows.PrompterShortcut shortcut) return;
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        if (key == Key.Escape) { Keyboard.ClearFocus(); return; }
        if (key is Key.LeftCtrl or Key.RightCtrl or Key.LeftAlt or Key.RightAlt or Key.LeftShift or Key.RightShift or Key.LWin or Key.RWin) return;
        var modifiers = Keyboard.Modifiers;
        if (modifiers == ModifierKeys.None)
        {
            ShortcutStatusText.Text = LocalizationManager.Text("Include Ctrl, Alt, Shift, or Win");
            return;
        }
        var parts = new List<string>();
        if (modifiers.HasFlag(ModifierKeys.Control)) parts.Add("Ctrl");
        if (modifiers.HasFlag(ModifierKeys.Alt)) parts.Add("Alt");
        if (modifiers.HasFlag(ModifierKeys.Shift)) parts.Add("Shift");
        if (modifiers.HasFlag(ModifierKeys.Windows)) parts.Add("Win");
        var name = key == Key.Return ? "Enter" : key.ToString();
        parts.Add(name.Length == 1 ? name.ToUpperInvariant() : name);
        var recorded = string.Join("+", parts);

        var preferences = AppServices.Current.DataStore.Data.Preferences;
        var clash = InterviewAssistant.Windows.PrompterHotkeys.All.FirstOrDefault(other => other != shortcut
            && string.Equals(InterviewAssistant.Windows.PrompterHotkeys.CurrentKey(other, preferences), recorded, StringComparison.OrdinalIgnoreCase));
        if (clash != shortcut && string.Equals(InterviewAssistant.Windows.PrompterHotkeys.CurrentKey(clash, preferences), recorded, StringComparison.OrdinalIgnoreCase))
        {
            ShortcutStatusText.Text = string.Format(LocalizationManager.Text("Already used by “{0}”."), ShortcutTitle(clash));
            return;
        }
        var available = shortcut == InterviewAssistant.Windows.PrompterShortcut.Screenshot
            ? InterviewAssistant.Windows.ScreenshotHotkey.IsAvailable(recorded)
            : InterviewAssistant.Windows.PrompterHotkeys.IsAvailable(recorded);
        if (!available)
        {
            // Keep recording so another combination can be tried right away.
            ShortcutStatusText.Text = string.Format(LocalizationManager.Text("{0} is taken by another app."), InterviewAssistant.Windows.PrompterHotkeys.Display(recorded));
            return;
        }
        InterviewAssistant.Windows.PrompterHotkeys.SetKey(shortcut, preferences, recorded);
        if (shortcut == InterviewAssistant.Windows.PrompterShortcut.Screenshot && DataContext is ViewModels.SettingsViewModel viewModel)
            viewModel.ScreenshotHotkey = recorded;
        AppServices.Current.DataStore.ScheduleSave();
        Keyboard.ClearFocus();
    }

    private void RestoreDefaultShortcuts_Click(object sender, RoutedEventArgs e)
    {
        Keyboard.ClearFocus();
        var preferences = AppServices.Current.DataStore.Data.Preferences;
        foreach (var shortcut in InterviewAssistant.Windows.PrompterHotkeys.All)
            InterviewAssistant.Windows.PrompterHotkeys.SetKey(shortcut, preferences, InterviewAssistant.Windows.PrompterHotkeys.DefaultKey(shortcut));
        if (DataContext is ViewModels.SettingsViewModel viewModel)
            viewModel.ScreenshotHotkey = InterviewAssistant.Windows.PrompterHotkeys.DefaultKey(InterviewAssistant.Windows.PrompterShortcut.Screenshot);
        AppServices.Current.DataStore.ScheduleSave();
        ShortcutStatusText.Text = "";
        BuildShortcutRows();
    }

    private void SettingsView_Loaded(object sender, System.Windows.RoutedEventArgs e)
    {
        if (DataContext is not ViewModels.SettingsViewModel viewModel) return;
        _isLoadingPassword = true;
        ApiKeyBox.Password = viewModel.ApiKey;
        SpeechTokenBox.Password = viewModel.SpeechAccessToken;
        UpdateThemeToggle(viewModel.Theme, animate: false);
        UpdatePrompterThemeControls();
        BuildFeedbackHistory();
        _isLoadingPassword = false;
        if (viewModel.TakeRequestedSection() is { } section) OpenSection(section);
        if (ReferenceEquals(_subscribedViewModel, viewModel)) return;
        _subscribedViewModel = viewModel;
        viewModel.SectionRequested += () =>
        {
            if (IsLoaded && viewModel.TakeRequestedSection() is { } requested) OpenSection(requested);
        };
        viewModel.PropertyChanged += (_, args) =>
        {
            _isLoadingPassword = true;
            if (args.PropertyName == nameof(ViewModels.SettingsViewModel.ApiKey))
            {
                ApiKeyBox.Password = viewModel.ApiKey;
            }
            else if (args.PropertyName == nameof(ViewModels.SettingsViewModel.SpeechAccessToken))
            {
                SpeechTokenBox.Password = viewModel.SpeechAccessToken;
            }
            else if (args.PropertyName == nameof(ViewModels.SettingsViewModel.Theme))
            {
                UpdateThemeToggle(viewModel.Theme, animate: true);
            }
            else if (args.PropertyName is nameof(ViewModels.SettingsViewModel.PrompterBackgroundColor) or nameof(ViewModels.SettingsViewModel.PrompterFontColor))
            {
                UpdatePrompterThemeControls();
            }
            _isLoadingPassword = false;
        };
    }

    private void ApiKeyBox_PasswordChanged(object sender, System.Windows.RoutedEventArgs e)
    {
        if (_isLoadingPassword || DataContext is not ViewModels.SettingsViewModel viewModel) return;
        viewModel.ApiKey = ApiKeyBox.Password;
    }

    private void SpeechTokenBox_PasswordChanged(object sender, RoutedEventArgs e)
    {
        if (_isLoadingPassword || DataContext is not ViewModels.SettingsViewModel viewModel) return;
        viewModel.SpeechAccessToken = SpeechTokenBox.Password;
    }

    private void OpenApiConfig_Click(object sender, RoutedEventArgs e)
    {
        SettingsRootPanel.Visibility = Visibility.Collapsed;
        ApiConfigPanel.Visibility = Visibility.Visible;
    }

    private void BackToSettings_Click(object sender, RoutedEventArgs e)
    {
        ApiConfigPanel.Visibility = Visibility.Collapsed;
        SettingsRootPanel.Visibility = Visibility.Visible;
    }

    private void OpenDataFolder_Click(object sender, RoutedEventArgs e)
    {
        if (DataContext is not ViewModels.SettingsViewModel viewModel) return;
        Process.Start(new ProcessStartInfo("explorer.exe", viewModel.DataDirectory) { UseShellExecute = true });
    }

    private async void ChooseDataFolder_Click(object sender, RoutedEventArgs e)
    {
        if (DataContext is not ViewModels.SettingsViewModel viewModel) return;
        var dialog = new OpenFolderDialog
        {
            Title = "Choose where Jomi stores local data",
            InitialDirectory = viewModel.DataDirectory,
            Multiselect = false
        };
        if (dialog.ShowDialog() == true)
        {
            await viewModel.ChangeDataDirectoryAsync(dialog.FolderName);
        }
    }

    private async void ToggleTheme_Click(object sender, RoutedEventArgs e)
    {
        if (_isChangingTheme || DataContext is not ViewModels.SettingsViewModel viewModel) return;
        _isChangingTheme = true;
        var next = viewModel.Theme == "Dark" ? "Light" : "Dark";
        // Slide the toggle first while nothing else is changing, then swap the theme in one
        // cross-faded step (see ThemeManager). Doing both at once caused dropped frames.
        UpdateThemeToggle(next, animate: true);
        await Task.Delay(220);
        viewModel.Theme = next;
        await Task.Delay(280);
        _isChangingTheme = false;
    }

    private void UpdateThemeToggle(string theme, bool animate)
    {
        var isLight = theme == "Light";
        ThemeToggleTrack.Background = new SolidColorBrush(isLight ? Color.FromRgb(231, 231, 231) : Color.FromRgb(15, 0, 0));
        ThemeToggleIcon.Text = isLight ? "\uE706" : "\uE708";
        ThemeToggleIcon.Foreground = new SolidColorBrush(isLight ? Color.FromRgb(17, 19, 24) : Color.FromRgb(6, 6, 37));
        var destination = isLight ? 75d : 0d;
        if (!animate)
        {
            ThemeToggleTranslate.X = destination;
            return;
        }
        ThemeToggleTranslate.BeginAnimation(
            TranslateTransform.XProperty,
            new DoubleAnimation(ThemeToggleTranslate.X, destination, TimeSpan.FromMilliseconds(210))
            {
                EasingFunction = new CubicEase { EasingMode = EasingMode.EaseInOut }
            });
    }

    private async void ClearLocalData_Click(object sender, RoutedEventArgs e)
    {
        if (DataContext is not ViewModels.SettingsViewModel viewModel) return;
        var confirmed = Windows.AppDialog.Show(Window.GetWindow(this), LocalizationManager.Text("Clear Local Data"),
            LocalizationManager.Text("This removes interview drafts, history and knowledge bases from this device. API credentials and preferences are kept."),
            Windows.DialogTone.Danger, LocalizationManager.Text("Clear all data"), LocalizationManager.Text("Cancel"), destructive: true);
        if (confirmed)
        {
            await viewModel.ClearLocalDataAsync();
            ThemeManager.Apply(viewModel.Theme.ToLowerInvariant(), animate: true);
        }
    }

    private async void ShowFeedbackHistory_Click(object sender, RoutedEventArgs e)
    {
        SettingsRootPanel.Visibility = Visibility.Collapsed;
        ApiConfigPanel.Visibility = Visibility.Collapsed;
        FeedbackPanel.Visibility = Visibility.Visible;
        FeedbackComposerCard.Visibility = Visibility.Collapsed;
        try { await SupportLogUploader.RefreshHistoryAsync(); }
        catch { /* Keep the locally cached history available while offline. */ }
        BuildFeedbackHistory();
    }

    private void BackFromFeedback_Click(object sender, RoutedEventArgs e)
    {
        FeedbackPanel.Visibility = Visibility.Collapsed;
        FeedbackComposerCard.Visibility = Visibility.Collapsed;
        SettingsRootPanel.Visibility = Visibility.Visible;
    }

    private void ShowFeedbackComposer_Click(object sender, RoutedEventArgs e)
    {
        FeedbackValidationText.Visibility = Visibility.Collapsed;
        FeedbackComposerCard.Visibility = Visibility.Visible;
        FeedbackIssueBox.Focus();
    }

    private void CancelFeedback_Click(object sender, RoutedEventArgs e)
    {
        FeedbackComposerCard.Visibility = Visibility.Collapsed;
        FeedbackValidationText.Visibility = Visibility.Collapsed;
    }

    private void ChooseFeedbackImage_Click(object sender, RoutedEventArgs e)
    {
        var dialog = new OpenFileDialog
        {
            Title = LocalizationManager.Text("Choose Image"),
            Filter = "Image files|*.jpg;*.jpeg;*.png|JPEG|*.jpg;*.jpeg|PNG|*.png",
            Multiselect = false
        };
        if (dialog.ShowDialog() != true) return;
        try
        {
            _feedbackImage = SupportLogUploader.PrepareImage(dialog.FileName);
            FeedbackImageNameText.Text = _feedbackImage.FileName;
            RemoveFeedbackImageButton.Visibility = Visibility.Visible;
            ChooseFeedbackImageButton.Visibility = Visibility.Collapsed;
            FeedbackValidationText.Visibility = Visibility.Collapsed;
        }
        catch (Exception exception)
        {
            FeedbackValidationText.Text = exception.Message;
            FeedbackValidationText.Visibility = Visibility.Visible;
        }
    }

    private void RemoveFeedbackImage_Click(object sender, RoutedEventArgs e)
    {
        _feedbackImage = null;
        FeedbackImageNameText.Text = "";
        RemoveFeedbackImageButton.Visibility = Visibility.Collapsed;
        ChooseFeedbackImageButton.Visibility = Visibility.Visible;
    }

    private async void SubmitFeedback_Click(object sender, RoutedEventArgs e)
    {
        var issue = FeedbackIssueBox.Text.Trim();
        if (issue.Length == 0)
        {
            FeedbackValidationText.Text = LocalizationManager.Text("FeedbackIssueRequired");
            FeedbackValidationText.Visibility = Visibility.Visible;
            return;
        }
        FeedbackValidationText.Visibility = Visibility.Collapsed;
        SubmitFeedbackButton.IsEnabled = false;
        ReportIssueButton.IsEnabled = false;
        try
        {
            var record = await SupportLogUploader.SubmitFeedbackAsync(
                issue,
                IncludeFeedbackLogsCheckBox.IsChecked == true,
                _feedbackImage);
            Clipboard.SetText(record.Code);
            FeedbackIssueBox.Clear();
            IncludeFeedbackLogsCheckBox.IsChecked = true;
            RemoveFeedbackImage_Click(this, new RoutedEventArgs());
            FeedbackComposerCard.Visibility = Visibility.Collapsed;
            BuildFeedbackHistory();
            Windows.AppDialog.Show(
                Window.GetWindow(this),
                LocalizationManager.Text("Feedback"),
                string.Format(LocalizationManager.Text("FeedbackSubmitted"), record.Code),
                Windows.DialogTone.Success);
        }
        catch (Exception exception)
        {
            Windows.AppDialog.Show(
                Window.GetWindow(this),
                LocalizationManager.Text("Feedback"),
                string.Format(LocalizationManager.Text("FeedbackFailed"), exception.Message),
                Windows.DialogTone.Warning);
        }
        finally
        {
            SubmitFeedbackButton.IsEnabled = true;
            ReportIssueButton.IsEnabled = true;
        }
    }

    private async void RefreshFeedback_Click(object sender, RoutedEventArgs e)
    {
        try { await SupportLogUploader.RefreshHistoryAsync(); }
        finally { BuildFeedbackHistory(); }
    }

    private void BuildFeedbackHistory()
    {
        var records = SupportLogUploader.LoadHistory();
        FeedbackHistoryPanel.Children.Clear();
        FeedbackHistoryCard.Visibility = records.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        FeedbackEmptyCard.Visibility = records.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        FeedbackEmptyText.Visibility = records.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        for (var index = 0; index < records.Count; index++)
        {
            if (index > 0) FeedbackHistoryPanel.Children.Add(Separator());
            var record = records[index];
            var grid = new Grid
            {
                MinHeight = 72,
                Margin = new Thickness(16, 5, 16, 5),
                Cursor = Cursors.Hand,
                ToolTip = LocalizationManager.Text("Feedback Conversation")
            };
            grid.ColumnDefinitions.Add(new ColumnDefinition());
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            var issue = new TextBlock { Text = record.Issue, FontSize = 13, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap, MaxWidth = 650 };
            issue.SetResourceReference(TextBlock.ForegroundProperty, "TextPrimaryBrush");
            var meta = new TextBlock { Text = $"{record.Code} · {record.CreatedAt.ToLocalTime():g}", FontSize = 11, Margin = new Thickness(0, 4, 0, 0), FontFamily = new System.Windows.Media.FontFamily("Consolas") };
            meta.SetResourceReference(TextBlock.ForegroundProperty, "TextSecondaryBrush");
            text.Children.Add(issue);
            text.Children.Add(meta);
            if (record.HasImage)
            {
                var attachment = new TextBlock { Text = LocalizationManager.Text("Image attached"), FontSize = 11, Margin = new Thickness(0, 3, 0, 0) };
                attachment.SetResourceReference(TextBlock.ForegroundProperty, "PrimaryBrush");
                text.Children.Add(attachment);
            }
            grid.Children.Add(text);
            var status = new Border { CornerRadius = new CornerRadius(12), Padding = new Thickness(10, 5, 10, 5), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(12, 0, 0, 0) };
            status.SetResourceReference(Border.BackgroundProperty, record.Status == "review" ? "WarningSoftBrush" : "InputBrush");
            var statusText = new TextBlock { Text = LocalizationManager.Text(record.Status switch { "review" => "Under Review", "resolved" => "Resolved", _ => "New" }), FontSize = 11, FontWeight = FontWeights.SemiBold };
            statusText.SetResourceReference(TextBlock.ForegroundProperty, record.Status switch { "review" => "WarningBrush", "resolved" => "SuccessBrush", _ => "PrimaryBrush" });
            status.Child = statusText;
            Grid.SetColumn(status, 1);
            grid.Children.Add(status);
            grid.MouseLeftButtonUp += (_, _) =>
            {
                var dialog = new InterviewAssistant.Windows.FeedbackThreadWindow(record);
                var owner = Window.GetWindow(this);
                if (owner is not null) dialog.Owner = owner;
                dialog.ShowDialog();
                BuildFeedbackHistory();
            };
            FeedbackHistoryPanel.Children.Add(grid);
        }
    }

    private void ShowAbout_Click(object sender, System.Windows.Input.MouseButtonEventArgs e)
    {
        SettingsRootPanel.Visibility = Visibility.Collapsed;
        ApiConfigPanel.Visibility = Visibility.Collapsed;
        FeedbackPanel.Visibility = Visibility.Collapsed;
        AboutPanel.Visibility = Visibility.Visible;
        AboutVersionText.Text = UpdateChecker.CurrentVersion;
        AboutBuildText.Text = UpdateChecker.BuildNumber;
        UpdateStatusText.Text = string.Format(
            LocalizationManager.Text("Jomi {0} is installed."),
            UpdateChecker.CurrentVersion);
        UpdateTitleText.Text = LocalizationManager.Text("Check for Updates...");
    }

    // ───────────────────────── Voices ─────────────────────────

    private bool _loadingSensitivity;

    private void ShowVoices_Click(object sender, System.Windows.Input.MouseButtonEventArgs e)
    {
        SettingsRootPanel.Visibility = Visibility.Collapsed;
        ApiConfigPanel.Visibility = Visibility.Collapsed;
        VoicesPanel.Visibility = Visibility.Visible;
        VoiceStatusText.Text = "";
        _loadingSensitivity = true;
        SensitivitySlider.Value = AppServices.Current.DataStore.Data.Preferences.SpeakerRecognitionSensitivity;
        _loadingSensitivity = false;
        BuildVoiceRows();
    }

    private void BackFromVoices_Click(object sender, RoutedEventArgs e)
    {
        VoicesPanel.Visibility = Visibility.Collapsed;
        SettingsRootPanel.Visibility = Visibility.Visible;
    }

    private void SensitivitySlider_ValueChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (_loadingSensitivity || !IsLoaded) return;
        var store = AppServices.Current.DataStore;
        store.Data.Preferences.SpeakerRecognitionSensitivity = Math.Round(e.NewValue, 2);
        store.ScheduleSave();
    }

    private void BuildVoiceRows()
    {
        VoiceList.Children.Clear();
        var selected = SpeakerProfileStore.SelectedVoice()?.Id;
        VoiceList.Children.Add(VoiceRow(LocalizationManager.Text("None"), LocalizationManager.Text("Turn off voice recognition"), "\uE74F", selected is null, () => SelectVoice(null), null));
        foreach (var voice in SpeakerProfileStore.Voices())
        {
            VoiceList.Children.Add(Separator());
            var isSelected = voice.Id == selected;
            VoiceList.Children.Add(VoiceRow(voice.Name, LocalizationManager.Text(isSelected ? "Active" : "Available"), "\uE9D9", isSelected, () => SelectVoice(voice.Id), voice));
        }
        VoiceList.Children.Add(Separator());
        VoiceList.Children.Add(AddVoiceRow());
    }

    private Border Separator()
    {
        var line = new Border { Height = 1 };
        line.SetResourceReference(Border.BackgroundProperty, "BorderBrush");
        return line;
    }

    private UIElement VoiceRow(string title, string subtitle, string glyph, bool isSelected, Action select, StoredSpeakerVoice? voice)
    {
        var tile = new Border { Width = 52, Height = 52, CornerRadius = new CornerRadius(14), VerticalAlignment = VerticalAlignment.Center };
        tile.SetResourceReference(Border.BackgroundProperty, isSelected ? "PrimarySoftBrush" : "ButtonBrush");
        var icon = new TextBlock { Text = glyph, FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"), FontSize = 22, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        icon.SetResourceReference(TextBlock.ForegroundProperty, isSelected ? "PrimaryBrush" : "TextSecondaryBrush");
        tile.Child = icon;

        var titleText = new TextBlock { Text = title, FontSize = 17, FontWeight = FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis, TextWrapping = TextWrapping.NoWrap };
        titleText.SetResourceReference(TextBlock.ForegroundProperty, "TextPrimaryBrush");
        var subtitleText = new TextBlock { Text = subtitle, FontSize = 13, Margin = new Thickness(0, 3, 0, 0) };
        subtitleText.SetResourceReference(TextBlock.ForegroundProperty, "TextSecondaryBrush");
        var texts = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(16, 0, 12, 0), Children = { titleText, subtitleText } };

        var grid = new Grid { MinHeight = 82, Background = Brushes.Transparent, Cursor = System.Windows.Input.Cursors.Hand };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(texts, 1);
        grid.Children.Add(tile);
        grid.Children.Add(texts);

        if (isSelected)
        {
            var check = new Border { Width = 28, Height = 28, CornerRadius = new CornerRadius(14), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 4, 0) };
            check.SetResourceReference(Border.BackgroundProperty, "PrimaryBrush");
            check.Child = new TextBlock { Text = "\uE73E", FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"), FontSize = 13, FontWeight = FontWeights.Bold, Foreground = Brushes.White, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(check, 2);
            grid.Children.Add(check);
        }
        if (voice is not null)
        {
            var more = new Button { Width = 48, Height = 40, Cursor = System.Windows.Input.Cursors.Hand, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(6, 0, 0, 0), ToolTip = LocalizationManager.Text("More") };
            more.Template = PlainButtonTemplate();
            var moreContent = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center };
            foreach (var (glyph2, size) in new[] { ("\uE712", 18.0), ("\uE70D", 10.0) })
            {
                var part = new TextBlock { Text = glyph2, FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"), FontSize = size, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(2, 0, 2, 0) };
                part.SetResourceReference(TextBlock.ForegroundProperty, "TextSecondaryBrush");
                moreContent.Children.Add(part);
            }
            more.Content = moreContent;
            more.Click += (_, args) =>
            {
                args.Handled = true;
                var menu = new ContextMenu { PlacementTarget = more, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
                var rename = new MenuItem { Header = LocalizationManager.Text("Rename Voice") };
                rename.Click += (_, _) => RenameVoice(voice);
                var delete = new MenuItem { Header = LocalizationManager.Text("Delete Voice") };
                delete.SetResourceReference(MenuItem.ForegroundProperty, "DangerBrush");
                delete.Click += (_, _) => DeleteVoice(voice);
                menu.Items.Add(rename);
                menu.Items.Add(delete);
                menu.IsOpen = true;
            };
            Grid.SetColumn(more, 3);
            grid.Children.Add(more);
        }

        var row = new Border { Padding = new Thickness(20, 0, 16, 0), Background = Brushes.Transparent, Child = grid };
        row.MouseEnter += (_, _) => row.SetResourceReference(Border.BackgroundProperty, "SurfaceHoverBrush");
        row.MouseLeave += (_, _) => row.Background = Brushes.Transparent;
        row.MouseLeftButtonUp += (_, args) => { if (args.OriginalSource is not DependencyObject source || !IsInside<Button>(source)) select(); };
        return row;
    }

    private UIElement AddVoiceRow()
    {
        var plus = new Border { Width = 26, Height = 26, CornerRadius = new CornerRadius(13), VerticalAlignment = VerticalAlignment.Center };
        plus.SetResourceReference(Border.BackgroundProperty, "PrimaryBrush");
        plus.Child = new TextBlock { Text = "\uE710", FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"), FontSize = 12, FontWeight = FontWeights.Bold, Foreground = Brushes.White, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        var label = new TextBlock { Text = LocalizationManager.Text("Add Voice…"), FontSize = 16, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(14, 0, 0, 0) };
        label.SetResourceReference(TextBlock.ForegroundProperty, "PrimaryBrush");
        var row = new Border { Padding = new Thickness(26, 0, 16, 0), MinHeight = 64, Background = Brushes.Transparent, Cursor = System.Windows.Input.Cursors.Hand, Child = new StackPanel { Orientation = Orientation.Horizontal, Children = { plus, label } } };
        row.MouseEnter += (_, _) => row.SetResourceReference(Border.BackgroundProperty, "SurfaceHoverBrush");
        row.MouseLeave += (_, _) => row.Background = Brushes.Transparent;
        row.MouseLeftButtonUp += (_, _) => AddVoice();
        return row;
    }

    private static bool IsInside<T>(DependencyObject source) where T : DependencyObject
    {
        for (var current = source; current is not null; current = current is Visual or System.Windows.Media.Media3D.Visual3D ? VisualTreeHelper.GetParent(current) : LogicalTreeHelper.GetParent(current))
            if (current is T) return true;
        return false;
    }

    private static ControlTemplate PlainButtonTemplate()
    {
        var border = new FrameworkElementFactory(typeof(Border));
        border.SetValue(Border.BackgroundProperty, Brushes.Transparent);
        var presenter = new FrameworkElementFactory(typeof(ContentPresenter));
        presenter.SetValue(HorizontalAlignmentProperty, HorizontalAlignment.Center);
        presenter.SetValue(VerticalAlignmentProperty, VerticalAlignment.Center);
        border.AppendChild(presenter);
        return new ControlTemplate(typeof(Button)) { VisualTree = border };
    }

    private void SelectVoice(Guid? id)
    {
        try
        {
            SpeakerProfileStore.Select(id);
            VoiceStatusText.Text = LocalizationManager.Text(id is null ? "Voice recognition is off." : "Active voice updated.");
        }
        catch (Exception exception) { VoiceStatusText.Text = exception.Message; }
        BuildVoiceRows();
    }

    private void RenameVoice(StoredSpeakerVoice voice)
    {
        var name = Windows.AppDialog.Prompt(Window.GetWindow(this), LocalizationManager.Text("Rename Voice"),
            LocalizationManager.Text("Enter a name that will help you recognize this voice."), voice.Name);
        if (name is null) return;
        try { SpeakerProfileStore.Rename(voice.Id, name); }
        catch (Exception exception) { VoiceStatusText.Text = exception.Message; }
        BuildVoiceRows();
    }

    private void DeleteVoice(StoredSpeakerVoice voice)
    {
        var confirmed = Windows.AppDialog.Show(Window.GetWindow(this), LocalizationManager.Text("Delete Voice"),
            LocalizationManager.Text("This removes the voiceprint from this device."), Windows.DialogTone.Danger,
            LocalizationManager.Text("Delete"), LocalizationManager.Text("Cancel"), destructive: true);
        if (!confirmed) return;
        try { SpeakerProfileStore.Delete(voice.Id); }
        catch (Exception exception) { VoiceStatusText.Text = exception.Message; }
        BuildVoiceRows();
    }

    private void AddVoice()
    {
        var window = new Windows.VoiceEnrollmentWindow { Owner = Window.GetWindow(this) };
        window.ShowDialog();
        if (window.AddedVoice is not null) VoiceStatusText.Text = LocalizationManager.Text("Voice setup is complete.");
        BuildVoiceRows();
    }

    public sealed record PolicySection(string Heading, string Body);

    private void ShowPolicy_Click(object sender, System.Windows.Input.MouseButtonEventArgs e)
    {
        var privacy = (sender as FrameworkElement)?.Tag as string == "privacy";
        PolicyTitleText.Text = LocalizationManager.Text(privacy ? "Privacy Policy" : "Terms of Service");
        PolicySections.ItemsSource = PolicyContent(privacy, LocalizationManager.Instance.IsChinese);
        AboutPanel.Visibility = Visibility.Collapsed;
        PolicyPanel.Visibility = Visibility.Visible;
    }

    private void BackFromPolicy_Click(object sender, RoutedEventArgs e)
    {
        PolicyPanel.Visibility = Visibility.Collapsed;
        AboutPanel.Visibility = Visibility.Visible;
    }

    /// <summary>Same sections as the macOS SimplePolicyView, adapted to Windows storage and speech.</summary>
    private static IReadOnlyList<PolicySection> PolicyContent(bool privacy, bool chinese)
    {
        if (privacy)
        {
            return chinese
                ?
                [
                    new("本地存储", "Jomi 会将面试历史、知识库、API 配置和偏好设置保存在你的设备本地。"),
                    new("凭证", "API Key 和语音服务凭证保存在 Windows 凭据管理器中，只用于直接连接你配置的服务商。声纹使用 Windows 数据保护（DPAPI）加密保存在本机，绝不会上传。"),
                    new("第三方服务", "当你使用外部 AI 或语音服务时，该请求所需的问题、相关上下文、截图或音频可能会被直接发送给对应服务商，并受其隐私条款约束。"),
                    new("你的选择", "你可以使用 Ollama 和 Windows 本地语音识别获得更本地化的使用方式，也可以在应用中删除本地保存的面试和知识库内容。")
                ]
                :
                [
                    new("Local storage", "Jomi stores interview history, knowledge bases, API configuration, and preferences locally on your device."),
                    new("Credentials", "API keys and speech-service credentials are stored in Windows Credential Manager. They are used only to connect directly to the provider you configure. Voiceprints are encrypted on this device with Windows Data Protection (DPAPI) and never uploaded."),
                    new("Third-party services", "When you use an external AI or speech provider, the question, relevant context, screenshot, or audio required for that request may be sent directly to that provider under its own privacy terms."),
                    new("Your choices", "You can use Ollama and Windows on-device speech recognition for a more local workflow. You can delete locally stored interview and knowledge content from the app.")
                ];
        }
        return chinese
            ?
            [
                new("使用应用", "Jomi 是一款面试准备与辅助工具。你需要自行遵守面试规则、工作单位或学校的规定以及当地法律。"),
                new("AI 输出", "生成的回答可能不完整或不准确，请在采用之前自行核对。"),
                new("你的内容", "除非已获得许可，请不要将机密或受限内容发送给外部模型或语音服务商。"),
                new("可用性", "外部模型和语音功能取决于你配置的服务商。完全本地化的可用性取决于你安装的本地模型和 Windows 语音资源。")
            ]
            :
            [
                new("Using the app", "Jomi is a preparation and assistance tool. You are responsible for complying with interview rules, workplace or school policies, and local laws."),
                new("AI output", "Generated responses can be incomplete or inaccurate. Review suggestions before relying on them."),
                new("Your content", "Do not send confidential or restricted content to an external model or speech provider unless you have permission."),
                new("Availability", "External model and speech features depend on the providers you configure. Fully local availability depends on your installed local models and Windows speech resources.")
            ];
    }

    private void BackFromAbout_Click(object sender, RoutedEventArgs e)
    {
        AboutPanel.Visibility = Visibility.Collapsed;
        SettingsRootPanel.Visibility = Visibility.Visible;
    }

    private async void CheckUpdates_Click(object sender, RoutedEventArgs e)
    {
        CheckUpdatesButton.IsEnabled = false;
        UpdateTitleText.Text = LocalizationManager.Text("Checking for Updates...");
        UpdateStatusText.Text = LocalizationManager.Text("Contacting GitHub Releases...");
        UpdateChevron.Visibility = Visibility.Collapsed;
        UpdateSpinner.Visibility = Visibility.Visible;
        UpdateCheckResult result;
        try
        {
            result = await UpdateChecker.CheckAsync();
        }
        finally
        {
            UpdateSpinner.Visibility = Visibility.Collapsed;
            UpdateChevron.Visibility = Visibility.Visible;
            UpdateTitleText.Text = LocalizationManager.Text("Check for Updates...");
            CheckUpdatesButton.IsEnabled = true;
        }
        UpdateStatusText.Text = result.Status;

        // Small popup, like the macOS update alert.
        var owner = Window.GetWindow(this);
        if (result.UpdateAvailable)
        {
            Windows.UpdateWindow.ShowFor(owner, result);
        }
        else
        {
            Windows.AppDialog.Show(owner, result.Title, result.Message,
                result.Succeeded ? Windows.DialogTone.Success : Windows.DialogTone.Warning);
        }
    }

    private void SetScreenshotRegion_Click(object sender, RoutedEventArgs e)
    {
        if (DataContext is not ViewModels.SettingsViewModel viewModel) return;
        var selector = new Windows.RegionSelectionWindow { Owner = Window.GetWindow(this) };
        if (selector.ShowDialog() == true)
        {
            viewModel.SetScreenshotRegion(selector.SelectedRegion);
        }
    }

    private void ClearScreenshotRegion_Click(object sender, RoutedEventArgs e)
    {
        if (DataContext is ViewModels.SettingsViewModel viewModel) viewModel.ClearScreenshotRegion();
    }
}
