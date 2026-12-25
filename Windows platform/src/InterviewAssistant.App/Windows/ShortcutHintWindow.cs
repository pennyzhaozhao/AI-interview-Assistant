using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using InterviewAssistant.Services;

namespace InterviewAssistant.Windows;

/// <summary>Low-profile shortcut reference shown during interviews, matching the macOS helper panel.</summary>
internal sealed class ShortcutHintWindow : Window
{
    private const double ExpandedHeight = 410;
    private const double CollapsedHeight = 52;
    private readonly StackPanel _shortcutList;
    private readonly TextBlock _collapseIcon;
    private bool _collapsed;

    internal ShortcutHintWindow()
    {
        Width = 360;
        Height = ExpandedHeight;
        WindowStyle = WindowStyle.None;
        ResizeMode = ResizeMode.NoResize;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        ShowInTaskbar = false;
        ShowActivated = false;
        Topmost = true;
        Opacity = 0.82;
        WindowStartupLocation = WindowStartupLocation.Manual;
        // This helper must never appear in screen shares, even when the regular
        // prompter capture-exclusion preference is disabled.
        CaptureExclusion.Protect(this, "ShortcutHint", alwaysExclude: true);

        var root = new Border
        {
            Background = new SolidColorBrush(Color.FromArgb(0xF2, 0xF7, 0xF9, 0xFC)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(0x32, 0x66, 0x7A, 0x96)),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(16),
            ClipToBounds = true
        };
        var layout = new Grid();
        layout.RowDefinitions.Add(new RowDefinition { Height = new GridLength(CollapsedHeight) });
        layout.RowDefinitions.Add(new RowDefinition());
        root.Child = layout;

        var header = new Grid { Background = Brushes.Transparent, Cursor = Cursors.SizeAll };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(42) });
        header.ColumnDefinitions.Add(new ColumnDefinition());
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(48) });
        header.MouseLeftButtonDown += Header_MouseLeftButtonDown;
        header.Children.Add(new TextBlock
        {
            Text = "⌨",
            FontSize = 18,
            Foreground = new SolidColorBrush(Color.FromRgb(0x36, 0x72, 0xFF)),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center
        });
        var title = new TextBlock
        {
            Text = LocalizationManager.Text("Interview Shortcuts"),
            FontSize = 14,
            FontWeight = FontWeights.SemiBold,
            Foreground = new SolidColorBrush(Color.FromRgb(0x18, 0x25, 0x38)),
            VerticalAlignment = VerticalAlignment.Center
        };
        Grid.SetColumn(title, 1);
        header.Children.Add(title);
        var collapse = new Button
        {
            Width = 26,
            Height = 26,
            Padding = new Thickness(0),
            BorderThickness = new Thickness(0),
            Background = new SolidColorBrush(Color.FromArgb(0x12, 0, 0, 0)),
            Cursor = Cursors.Hand,
            ToolTip = null
        };
        _collapseIcon = new TextBlock
        {
            Text = "−",
            FontSize = 16,
            FontWeight = FontWeights.Bold,
            Foreground = new SolidColorBrush(Color.FromRgb(0x5F, 0x6E, 0x84)),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center
        };
        collapse.Content = _collapseIcon;
        collapse.Click += (_, _) => ToggleCollapsed();
        Grid.SetColumn(collapse, 2);
        header.Children.Add(collapse);
        layout.Children.Add(header);

        _shortcutList = new StackPanel { Margin = new Thickness(14, 10, 14, 10) };
        var scroll = new ScrollViewer
        {
            Content = _shortcutList,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            BorderThickness = new Thickness(0)
        };
        Grid.SetRow(scroll, 1);
        layout.Children.Add(scroll);
        Content = root;

        RefreshShortcuts();
        Loaded += (_, _) =>
        {
            PositionAtBottomRight();
            // Reapply after WPF has finished creating the layered/topmost window.
            var handle = new System.Windows.Interop.WindowInteropHelper(this).Handle;
            _ = CaptureExclusion.Apply(handle, true, "ShortcutHint.Loaded");
        };
    }

    internal void RefreshShortcuts()
    {
        _shortcutList.Children.Clear();
        var preferences = AppServices.Current.DataStore.Data.Preferences;
        foreach (var shortcut in PrompterHotkeys.All)
        {
            var row = new Grid { Height = 28 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(26) });
            row.ColumnDefinitions.Add(new ColumnDefinition());
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.Children.Add(new TextBlock
            {
                Text = Glyph(shortcut), FontSize = 14,
                Foreground = new SolidColorBrush(Color.FromRgb(0x36, 0x72, 0xFF)),
                VerticalAlignment = VerticalAlignment.Center
            });
            var name = new TextBlock
            {
                Text = LocalizationManager.Text(ShortcutTitle(shortcut)),
                FontSize = 12, FontWeight = FontWeights.Medium,
                Foreground = new SolidColorBrush(Color.FromRgb(0x25, 0x32, 0x45)),
                VerticalAlignment = VerticalAlignment.Center
            };
            Grid.SetColumn(name, 1);
            row.Children.Add(name);
            var key = new TextBlock
            {
                Text = PrompterHotkeys.Display(PrompterHotkeys.CurrentKey(shortcut, preferences)),
                FontSize = 11, FontWeight = FontWeights.SemiBold,
                Foreground = new SolidColorBrush(Color.FromRgb(0x75, 0x83, 0x98)),
                VerticalAlignment = VerticalAlignment.Center
            };
            Grid.SetColumn(key, 2);
            row.Children.Add(key);
            _shortcutList.Children.Add(row);
        }
    }

    private void ToggleCollapsed()
    {
        _collapsed = !_collapsed;
        var bottom = Top + Height;
        Height = _collapsed ? CollapsedHeight : ExpandedHeight;
        Top = bottom - Height;
        _shortcutList.Visibility = _collapsed ? Visibility.Collapsed : Visibility.Visible;
        _collapseIcon.Text = _collapsed ? "+" : "−";
    }

    private void Header_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton != MouseButton.Left || e.OriginalSource is Button) return;
        try { DragMove(); } catch { }
    }

    private void PositionAtBottomRight()
    {
        var area = SystemParameters.WorkArea;
        Left = area.Right - Width - 22;
        Top = area.Bottom - Height - 24;
    }

    private static string ShortcutTitle(PrompterShortcut shortcut) => shortcut switch
    {
        PrompterShortcut.ScrollUp => "Scroll Text Up",
        PrompterShortcut.ScrollDown => "Scroll Text Down",
        PrompterShortcut.PreviousQuestion => "Previous Question",
        PrompterShortcut.NextQuestion => "Next Question",
        PrompterShortcut.AnswerNewQuestion => "Answer New Question",
        PrompterShortcut.Screenshot => "Screenshot Shortcut",
        PrompterShortcut.DeleteScreenshot => "Delete Previous Screenshot",
        PrompterShortcut.SubmitScreenshots => "Submit Screenshots",
        PrompterShortcut.CycleAudioMode => "Switch Audio Mode",
        PrompterShortcut.FloatingTextLighter => "Make Floating Text Lighter",
        PrompterShortcut.FloatingTextDarker => "Make Floating Text Darker",
        _ => "Exit Dual-device Mode"
    };

    private static string Glyph(PrompterShortcut shortcut) => shortcut switch
    {
        PrompterShortcut.ScrollUp => "↑",
        PrompterShortcut.ScrollDown => "↓",
        PrompterShortcut.PreviousQuestion => "‹",
        PrompterShortcut.NextQuestion => "›",
        PrompterShortcut.AnswerNewQuestion => "↔",
        PrompterShortcut.Screenshot => "▣",
        PrompterShortcut.DeleteScreenshot => "×",
        PrompterShortcut.SubmitScreenshots => "✓",
        PrompterShortcut.CycleAudioMode => "◉",
        PrompterShortcut.FloatingTextLighter => "+",
        PrompterShortcut.FloatingTextDarker => "−",
        _ => "×"
    };
}
