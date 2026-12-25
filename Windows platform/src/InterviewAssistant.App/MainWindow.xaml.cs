using System;
using System.Windows;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Runtime.InteropServices;
using System.ComponentModel;
using InterviewAssistant.Windows;
using Forms = System.Windows.Forms;

namespace InterviewAssistant;

public partial class MainWindow : Window
{
    private PrompterWindow? _prompterWindow;
    private nint _windowHandle;
    private int _activeInterviewWindows;
    private WindowState _stateBeforeInterview = WindowState.Normal;
    private Windows.MockInterviewWindow? _mockInterviewView;
    private Services.DirectorHostService? _dualDeviceHost;
    private FloatingAnswerWindow? _floatingAnswerWindow;
    private ShortcutHintWindow? _shortcutHintWindow;
    private string _activeInterviewMode = "";
    private readonly Forms.NotifyIcon _trayIcon;
    private bool _allowApplicationExit;

    public MainWindow()
    {
        InitializeComponent();

        _trayIcon = new Forms.NotifyIcon
        {
            Icon = System.Drawing.Icon.ExtractAssociatedIcon(Environment.ProcessPath!) ?? System.Drawing.SystemIcons.Application,
            Text = "Jomi",
            Visible = true
        };
        var trayMenu = new Forms.ContextMenuStrip();
        trayMenu.Items.Add(Services.LocalizationManager.Text("Show App"), null, (_, _) => Dispatcher.Invoke(ShowFromTray));
        trayMenu.Items.Add(Services.LocalizationManager.Text("Quit"), null, (_, _) => Dispatcher.Invoke(() =>
        {
            _allowApplicationExit = true;
            Close();
        }));
        _trayIcon.ContextMenuStrip = trayMenu;
        _trayIcon.DoubleClick += (_, _) => Dispatcher.Invoke(ShowFromTray);

        var workArea = SystemParameters.WorkArea;
        // Match the macOS shell's 1180x760 baseline, but SystemParameters.WorkArea is
        // in DPI-scaled DIPs: a 1920x1200 display at 150% scaling only reports about
        // 1280x752, so an uncapped 1180x760 minimum fills nearly the whole screen.
        // Keep the minimums within 80% of the work area and the initial height at 85%.
        var minWidth = Math.Min(1180, workArea.Width * 0.8);
        var minHeight = Math.Min(760, workArea.Height * 0.8);
        MinWidth = minWidth;
        MinHeight = minHeight;
        Width = Math.Min(workArea.Width, Math.Max(minWidth, workArea.Width * 0.7));
        Height = Math.Min(workArea.Height, Math.Max(minHeight, workArea.Height * 0.85));

        if (DataContext is ViewModels.MainViewModel viewModel)
        {
            viewModel.InterviewStarted += OpenFormalInterviewOptions;
            viewModel.MockInterviewRequested += OpenMockInterview;
            viewModel.MockInterviewOptionsRequested += OpenMockInterviewOptions;
            viewModel.Jomi.Navigate = action =>
            {
                if (!viewModel.OpenJomiTarget(action)) OpenSystemSettings(action);
            };
        }
        Services.AppServices.Current.DataStore.Changed += DataStore_Changed;
        ScreenshotHotkey.Pressed += ScreenshotHotkey_Pressed;
        PrompterHotkeys.Pressed += PrompterHotkeys_Pressed;
    }

    /// <summary>Jomi "open_system:…" actions: the matching Windows Settings privacy page.</summary>
    private static void OpenSystemSettings(string action)
    {
        var uri = action switch
        {
            "open_system:microphone" => "ms-settings:privacy-microphone",
            "open_system:calendar" => "ms-settings:privacy-calendar",
            "open_system:screen" => "ms-settings:privacy",
            _ => null,
        };
        if (uri is null) return;
        try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(uri) { UseShellExecute = true }); }
        catch { /* Settings unavailable (e.g. Windows Server): nothing else to open */ }
    }

    private void NextInterview_Click(object sender, RoutedEventArgs e)
    {
        if (DataContext is ViewModels.MainViewModel viewModel) viewModel.OpenSchedule();
    }

    private async void OpenFormalInterviewOptions(Models.InterviewSessionModel session)
    {
        if (_activeInterviewWindows > 0)
        {
            var end = InterviewAssistant.Windows.AppDialog.Show(
                this,
                Services.LocalizationManager.Text("Interview in progress"),
                string.Format(Services.LocalizationManager.Text("The user is already interviewing ({0}). End the current interview before starting another one."), _activeInterviewMode),
                InterviewAssistant.Windows.DialogTone.Warning,
                Services.LocalizationManager.Text("End Interview"),
                Services.LocalizationManager.Text("Cancel"),
                destructive: true);
            if (end) _prompterWindow?.Close();
            Services.AppServices.Current.DataStore.Data.Sessions.Remove(session);
            Services.AppServices.Current.DataStore.ScheduleSave();
            return;
        }
        // Start the companion page before showing the QR code. Previously the listener
        // only started after Continue, so scanning from the mode dialog could not open it.
        Services.DirectorHostService? previewHost = new();
        try
        {
            await previewHost.StartAsync(10001);
        }
        catch (Exception exception)
        {
            await previewHost.DisposeAsync();
            previewHost = null;
            InterviewAssistant.Windows.AppDialog.Show(this, Services.LocalizationManager.Text("Could Not Start"),
                $"{Services.LocalizationManager.Text("The companion page could not start. Allow Jomi through Windows Firewall and try again.")}\n\n{exception.Message}",
                InterviewAssistant.Windows.DialogTone.Warning);
        }
        var dialog = new FormalInterviewOptionsWindow { Owner = this };
        if (previewHost is not null)
            dialog.SetRemoteControlUrl(previewHost.PrepareRemoteControl());
        ShowModalScrim();
        var accepted = false;
        try { accepted = dialog.ShowDialog() == true; }
        finally { HideModalScrim(); }
        if (!accepted)
        {
            if (previewHost is not null) await previewHost.DisposeAsync();
            Services.AppServices.Current.DataStore.Data.Sessions.Remove(session);
            Services.AppServices.Current.DataStore.ScheduleSave();
            return;
        }
        if (dialog.LaunchMode == FormalInterviewLaunchMode.Computer)
        {
            if (previewHost is not null) await previewHost.DisposeAsync();
            OpenInterviewPrompter(session, PrompterAudioPolicy.Standard);
            return;
        }
        if (dialog.AnswerOnlySelected)
            session.Context += "\n\n" + Services.InterviewPromptBuilder.AnswerOnlyMarker;

        // The scan companion is an answer display, so it must begin listening to the
        // interviewer's system audio immediately. Other dual-device modes retain their
        // explicit muted startup behavior.
        var audioPolicy = dialog.LaunchMode == FormalInterviewLaunchMode.ScanCompanion
            ? PrompterAudioPolicy.Standard
            : PrompterAudioPolicy.AllModesMutedDefault;
        var prompter = new PrompterWindow(session, audioPolicy);
        _prompterWindow = prompter;
        FloatingAnswerWindow? floating = null;
        if (dialog.LaunchMode == FormalInterviewLaunchMode.FloatingText)
        {
            if (previewHost is not null) await previewHost.DisposeAsync();
            floating = new FloatingAnswerWindow(dialog.TextOpacity, dialog.FloatingPreviewPosition, dialog.FloatingHideSeconds, dialog.FloatingTextFontSize);
            _floatingAnswerWindow = floating;
            prompter.AnswerUpdated += floating.SetAnswer;
        }
        else
        {
            _dualDeviceHost = previewHost ?? new Services.DirectorHostService();
            if (dialog.LaunchMode == FormalInterviewLaunchMode.RemoteControl)
                _dualDeviceHost.EnableRemoteControl(dialog.ShareRemoteAudio);
            _dualDeviceHost.PacketReceived += packet => Dispatcher.Invoke(() =>
            {
                if (!string.Equals(packet.Kind, "command", StringComparison.OrdinalIgnoreCase)) return;
                if (string.Equals(packet.Text, "session:exit", StringComparison.OrdinalIgnoreCase))
                {
                    prompter.Close();
                    return;
                }
                if (packet.Text?.StartsWith("translation:", StringComparison.Ordinal) == true)
                {
                    var fields = packet.Text.Split(':');
                    if (fields.Length == 3 && Services.AppServices.Current.DataStore.Data.Preferences.TranslateEnglishQuestions)
                        prompter.SetQuestionTranslationLanguages(fields[1], fields[2]);
                    return;
                }
                prompter.SetCompanionAudioMode(packet.Text switch
                {
                    "audio:microphone" => PrompterAudioMode.Microphone,
                    "audio:system" or "audio:systemAudio" => PrompterAudioMode.SystemAudio,
                    _ => PrompterAudioMode.Muted
                });
            });
            await _dualDeviceHost.StartAsync(10001);
            prompter.CompanionScreenshotsCaptured += paths =>
            {
                var groupId = Guid.NewGuid().ToString("N");
                foreach (var path in paths)
                {
                    try
                    {
                        var id = Guid.NewGuid().ToString("N");
                        _dualDeviceHost?.Publish(new Services.DirectorPacket
                        {
                            Kind = "question",
                            QuestionID = id,
                            ImageGroupID = groupId,
                            IsThinking = true,
                            ImageBase64 = Convert.ToBase64String(System.IO.File.ReadAllBytes(path)),
                            ImageMimeType = "image/png",
                            ImageURL = $"/api/image?id={id}"
                        });
                    }
                    catch (System.IO.IOException exception) { App.WriteLog(exception.Message); }
                    catch (UnauthorizedAccessException exception) { App.WriteLog(exception.Message); }
                }
            };
            prompter.CompanionAnswerPreparing += question => _dualDeviceHost?.Publish(new Services.DirectorPacket
            {
                Kind = question.StartsWith("[Screenshot 1]", StringComparison.Ordinal) ? "state" : "question",
                Text = question.StartsWith("[Screenshot 1]", StringComparison.Ordinal) ? null : question,
                IsThinking = true
            });
            prompter.CompanionProgress += line =>
            {
                if (_dualDeviceHost is { } host) host.VerificationProgress = line;
            };
            prompter.CompanionAnswerFailed += message => _dualDeviceHost?.Publish(new Services.DirectorPacket
            {
                Kind = "answer", Text = message, IsThinking = false
            });
            prompter.CompanionQuestionTranslated += (question, translation) => _dualDeviceHost?.Publish(new Services.DirectorPacket
            {
                Kind = "translation", Question = question, QuestionTranslation = translation
            });
            void PublishTranslationSettings()
            {
                var preferences = Services.AppServices.Current.DataStore.Data.Preferences;
                _dualDeviceHost?.Publish(new Services.DirectorPacket
                {
                    Kind = "translationSettings",
                    TranslationSourceLanguage = preferences.TranslateEnglishQuestions
                        ? Services.QuestionTranslationLanguages.Source(preferences.QuestionTranslationSource).Code : null,
                    TranslationTargetLanguage = preferences.TranslateEnglishQuestions
                        ? Services.QuestionTranslationLanguages.Target(preferences.QuestionTranslationTarget).Code : null
                });
            }
            prompter.QuestionTranslationSettingsChanged += PublishTranslationSettings;
            PublishTranslationSettings();
            prompter.AnswerUpdated += answer => _dualDeviceHost?.Publish(new Services.DirectorPacket
            {
                Kind = "answer",
                Question = prompter.CurrentQuestionText.StartsWith("[Screenshot 1]", StringComparison.Ordinal)
                    ? null : prompter.CurrentQuestionText,
                Text = answer,
                IsThinking = false
            });
            prompter.AudioInputChanged += mode => _dualDeviceHost?.Publish(new Services.DirectorPacket { Kind = "state", AudioMode = CompanionAudioMode(mode) });
            _dualDeviceHost.Publish(new Services.DirectorPacket
            {
                Kind = "state",
                HostBoardOpen = true,
                AudioMode = CompanionAudioMode(prompter.CurrentAudioMode)
            });
        }
        BeginInterviewWindow();
        _activeInterviewMode = dialog.LaunchMode switch
        {
            FormalInterviewLaunchMode.ScanCompanion => Services.LocalizationManager.Text("Dual-device mode — Scan to Connect"),
            FormalInterviewLaunchMode.RemoteControl => Services.LocalizationManager.Text("Dual-device mode — Remote Control"),
            FormalInterviewLaunchMode.FloatingText => Services.LocalizationManager.Text("Dual-device mode — Floating Text"),
            _ => Services.LocalizationManager.Text("Formal Interview")
        };
        prompter.Closed += async (_, _) =>
        {
            if (ReferenceEquals(_prompterWindow, prompter)) _prompterWindow = null;
            floating?.Close();
            _floatingAnswerWindow = null;
            if (_dualDeviceHost is not null) { await _dualDeviceHost.DisposeAsync(); _dualDeviceHost = null; }
            EndInterviewWindow();
        };
        // Load the recognition backend without ever painting the backing board on screen.
        prompter.Opacity = 0;
        prompter.Show();
        // All dual-device backends stay truly hidden. Parking a transparent WPF window off-screen
        // is unstable: screenshot submission changes layout and WPF re-centres the board.
        // ActivePrompter falls back to _prompterWindow, so global screenshot shortcuts still work.
        prompter.Hide();
        floating?.Show();
    }

    private static string CompanionAudioMode(PrompterAudioMode mode) =>
        mode == PrompterAudioMode.SystemAudio ? "system" : mode.ToString().ToLowerInvariant();

    private void OpenMockInterviewOptions()
    {
        var dialog = new Windows.MockInterviewOptionsWindow { Owner = this };
        var accepted = false;
        ShowModalScrim();
        try
        {
            accepted = dialog.ShowDialog() == true;
        }
        finally
        {
            HideModalScrim();
        }

        if (accepted && DataContext is ViewModels.MainViewModel viewModel)
        {
            if (dialog.Perspective == MockInterviewPerspective.Interviewer)
            {
                OpenInterviewerPerspectivePrompter();
            }
            else
            {
                viewModel.StartMockInterview(6);
            }
        }
    }

    private void ShowModalScrim()
    {
        ModalScrim.Visibility = Visibility.Visible;
        ModalScrim.BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(160))
        {
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut }
        });
    }

    private void HideModalScrim()
    {
        var animation = new DoubleAnimation(ModalScrim.Opacity, 0, TimeSpan.FromMilliseconds(130))
        {
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseIn }
        };
        animation.Completed += (_, _) => ModalScrim.Visibility = Visibility.Collapsed;
        ModalScrim.BeginAnimation(OpacityProperty, animation);
    }

    private void OpenInterviewerPerspectivePrompter()
    {
        var store = Services.AppServices.Current.DataStore;
        var draft = store.Data.Workspace;
        var scheduled = store.Data.Preferences.CurrentScheduledInterviewId is { } current
            ? store.Data.ScheduledInterviews.FirstOrDefault(x => x.Id == current) : null;
        var effectiveRole = scheduled?.Role ?? draft.Role;
        var role = string.IsNullOrWhiteSpace(effectiveRole) ? (Services.LocalizationManager.Instance.IsChinese ? "通用面试" : "General Interview") : effectiveRole.Trim();
        var session = new Models.InterviewSessionModel
        {
            Title = $"{Services.LocalizationManager.Text("Mock Interview")} · {Services.LocalizationManager.Text("Interviewer Perspective")} - {role}",
            Role = role,
            Context = scheduled?.JobDescription ?? draft.JobDescription,
            ActiveKnowledgeBaseIds = scheduled?.KnowledgeBaseIds.ToList() ?? draft.ActiveKnowledgeBaseIds.ToList(),
            Kind = "formal",
            ScheduledInterviewId = scheduled?.Id
        };
        store.Data.Sessions.Add(session);
        store.ScheduleSave();
        OpenInterviewPrompter(session, PrompterAudioPolicy.MicrophoneAndMuted);
    }

    private void OpenMockInterview(Models.MockInterviewLaunchConfig config)
    {
        Dispatcher.BeginInvoke(new Action(() =>
        {
            try
            {
                CloseEmbeddedMockInterview();
                _mockInterviewView = new Windows.MockInterviewWindow(config);
                _mockInterviewView.CloseRequested += CloseEmbeddedMockInterview;
                MockInterviewContent.Content = _mockInterviewView;
                MockInterviewHost.Visibility = Visibility.Visible;
                Services.JomiCenter.Current.MockInterviewActive = true;
            }
            catch (Exception exception)
            {
                InterviewAssistant.Windows.AppDialog.Show(this, Services.LocalizationManager.Text("Mock Interview"),
                    $"{Services.LocalizationManager.Text("Mock interview could not open.")}\n\n{exception.Message}",
                    InterviewAssistant.Windows.DialogTone.Danger);
            }
        }), System.Windows.Threading.DispatcherPriority.Normal);
    }

    private void CloseEmbeddedMockInterview()
    {
        if (_mockInterviewView is not null)
        {
            _mockInterviewView.CloseRequested -= CloseEmbeddedMockInterview;
            _mockInterviewView.CloseSession();
        }
        MockInterviewContent.Content = null;
        MockInterviewHost.Visibility = Visibility.Collapsed;
        Services.JomiCenter.Current.MockInterviewActive = false;
        _mockInterviewView = null;
        if (DataContext is ViewModels.MainViewModel viewModel) viewModel.RefreshHistory();
    }

    private void OpenInterviewPrompter(Models.InterviewSessionModel session)
        => OpenInterviewPrompter(session, PrompterAudioPolicy.Standard);

    private void OpenInterviewPrompter(Models.InterviewSessionModel session, PrompterAudioPolicy audioPolicy)
    {
        Dispatcher.BeginInvoke(
            System.Windows.Threading.DispatcherPriority.Loaded,
            new Action(() =>
            {
                // Count the new board before closing the old one, so the main window does not flash back.
                var previous = _prompterWindow;
                var prompter = new PrompterWindow(session, audioPolicy);
                _prompterWindow = prompter;
                BeginInterviewWindow();
                prompter.Closed += (_, _) =>
                {
                    if (ReferenceEquals(_prompterWindow, prompter)) _prompterWindow = null;
                    EndInterviewWindow();
                };
                previous?.Close();
                prompter.Show();
            }));
    }

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        _windowHandle = new WindowInteropHelper(this).Handle;
        var source = HwndSource.FromHwnd(_windowHandle);
        source?.AddHook(WindowMessageHook);
        // A re-created handle loses its extended styles: keep it out of the taskbar while an interview runs.
        if (_activeInterviewWindows > 0) ApplyInterviewTaskbarStyle();
        ApplyRoundedCorners();
        ApplySystemBackdrop(source);
    }

    private nint WindowMessageHook(nint windowHandle, int message, nint wParam, nint lParam, ref bool handled)
    {
        if (message != NativeMethods.WmGetMinMaxInfo || lParam == nint.Zero) return nint.Zero;
        var monitor = NativeMethods.MonitorFromWindow(windowHandle, NativeMethods.MonitorDefaultToNearest);
        var info = new NativeMethods.MonitorInfo { Size = Marshal.SizeOf<NativeMethods.MonitorInfo>() };
        if (monitor == nint.Zero || !NativeMethods.GetMonitorInfo(monitor, ref info)) return nint.Zero;
        var minMax = Marshal.PtrToStructure<NativeMethods.MinMaxInfo>(lParam);
        minMax.MaxPosition.X = Math.Abs(info.WorkArea.Left - info.Monitor.Left);
        minMax.MaxPosition.Y = Math.Abs(info.WorkArea.Top - info.Monitor.Top);
        minMax.MaxSize.X = info.WorkArea.Right - info.WorkArea.Left;
        minMax.MaxSize.Y = info.WorkArea.Bottom - info.WorkArea.Top;
        Marshal.StructureToPtr(minMax, lParam, true);
        handled = true;
        return nint.Zero;
    }

    /// <summary>The visible prompt board the hotkey acts on: the interview board or the Director Mode host board.</summary>
    private PrompterWindow? ActivePrompter =>
        Application.Current.Windows.OfType<PrompterWindow>().LastOrDefault(window => window.IsVisible) ?? _prompterWindow;

    private void ScreenshotHotkey_Pressed()
    {
        if (ActivePrompter is { } prompter) _ = prompter.CaptureAndAnalyzeScreenshotAsync();
    }

    private void PrompterHotkeys_Pressed(PrompterShortcut shortcut)
    {
        if (shortcut == PrompterShortcut.FloatingTextLighter) { _floatingAnswerWindow?.AdjustVisibility(-0.08); return; }
        if (shortcut == PrompterShortcut.FloatingTextDarker) { _floatingAnswerWindow?.AdjustVisibility(0.08); return; }
        if (shortcut == PrompterShortcut.ExitDualDeviceMode) { _prompterWindow?.Close(); return; }
        ActivePrompter?.HandleShortcut(shortcut);
    }

    /// <summary>Held only while a prompt board is open; reports a conflict on the board instead of a blocking dialog.</summary>
    private void UpdateScreenshotHotkey()
    {
        if (_activeInterviewWindows == 0)
        {
            ScreenshotHotkey.Unregister();
            return;
        }
        var text = Services.AppServices.Current.DataStore.Data.Preferences.ScreenshotHotkey;
        if (ScreenshotHotkey.Register(text)) return;
        var notice = Services.LocalizationManager.Instance.IsChinese
            ? $"截图快捷键 {text} 已被其他程序占用，请在设置中更换，或点击截图按钮。"
            : $"The screenshot shortcut {text} is used by another app. Change it in Settings or use the screenshot button.";
        // Let the board finish appearing so the notice is visible.
        Dispatcher.BeginInvoke(System.Windows.Threading.DispatcherPriority.ApplicationIdle, new Action(() => ActivePrompter?.ShowNotice(notice)));
    }

    private void DataStore_Changed()
    {
        Dispatcher.BeginInvoke(new Action(() =>
        {
            UpdateScreenshotHotkey();
            PrompterHotkeys.Refresh();
            UpdateShortcutHintWindow();
            ApplySystemBackdrop(HwndSource.FromHwnd(_windowHandle));
            if (_activeInterviewWindows > 0) MoveToBackground();
        }));
    }

    /// <summary>
    /// A prompt board opened (interview or Director Mode host): the main window steps aside.
    /// With "Hide from the taskbar" it is hidden completely (no taskbar button, no Alt+Tab);
    /// otherwise it is minimized to the taskbar.
    /// </summary>
    public void BeginInterviewWindow()
    {
        if (_activeInterviewWindows++ == 0)
        {
            _stateBeforeInterview = WindowState == WindowState.Minimized ? WindowState.Normal : WindowState;
        }
        Services.JomiCenter.Current.InterviewActive = true;
        MoveToBackground();
        UpdateScreenshotHotkey();
        PrompterHotkeys.SetBoardOpen(true);
        UpdateShortcutHintWindow();
    }

    /// <summary>The last prompt board closed: bring the main window back.</summary>
    public void EndInterviewWindow()
    {
        _activeInterviewWindows = Math.Max(0, _activeInterviewWindows - 1);
        if (_activeInterviewWindows > 0) return;
        _activeInterviewMode = "";
        Services.JomiCenter.Current.InterviewActive = false;
        UpdateScreenshotHotkey();
        PrompterHotkeys.SetBoardOpen(false);
        UpdateShortcutHintWindow();
        ClearInterviewTaskbarStyle();
        ShowInTaskbar = true;
        if (!IsVisible) Show();
        WindowState = _stateBeforeInterview;
        Activate();
    }

    private void UpdateShortcutHintWindow()
    {
        var shouldShow = _activeInterviewWindows > 0
            && Services.AppServices.Current.DataStore.Data.Preferences.ShowShortcutHintDuringInterview;
        if (!shouldShow)
        {
            _shortcutHintWindow?.Close();
            _shortcutHintWindow = null;
            return;
        }
        if (_shortcutHintWindow is null)
        {
            _shortcutHintWindow = new ShortcutHintWindow();
            _shortcutHintWindow.Closed += (_, _) => _shortcutHintWindow = null;
            _shortcutHintWindow.Show();
        }
        else
        {
            _shortcutHintWindow.RefreshShortcuts();
        }
    }

    /// <summary>Opened from the prompt board's menu (Knowledge Base / History) while it stays open.</summary>
    public void RevealDuringInterview()
    {
        if (!IsVisible) Show();
        if (WindowState == WindowState.Minimized) WindowState = _stateBeforeInterview;
        Activate();
    }

    private void MoveToBackground()
    {
        if (Services.AppServices.Current.DataStore.Data.Preferences.HideTaskbarIconDuringInterview)
        {
            if (IsVisible) Hide();
            ShowInTaskbar = false;
            // ShowInTaskbar alone is not enough: once the window is brought back mid-interview
            // (Knowledge Base / History) its button can reappear. A tool window never gets one.
            ApplyInterviewTaskbarStyle();
        }
        else
        {
            ClearInterviewTaskbarStyle();
            ShowInTaskbar = true;
            if (!IsVisible) Show();
            WindowState = WindowState.Minimized;
        }
    }

    private void ApplyInterviewTaskbarStyle()
    {
        if (_windowHandle == nint.Zero || !Services.AppServices.Current.DataStore.Data.Preferences.HideTaskbarIconDuringInterview) return;
        var style = NativeMethods.GetWindowLong(_windowHandle, NativeMethods.GwlExStyle);
        _ = NativeMethods.SetWindowLong(_windowHandle, NativeMethods.GwlExStyle, (style | NativeMethods.WsExToolWindow) & ~NativeMethods.WsExAppWindow);
    }

    private void ClearInterviewTaskbarStyle()
    {
        if (_windowHandle == nint.Zero) return;
        var style = NativeMethods.GetWindowLong(_windowHandle, NativeMethods.GwlExStyle);
        if ((style & NativeMethods.WsExToolWindow) == 0) return;
        // The taskbar only re-reads the style when the window is shown, so hide while changing it.
        var wasVisible = IsVisible;
        if (wasVisible) Hide();
        _ = NativeMethods.SetWindowLong(_windowHandle, NativeMethods.GwlExStyle, style & ~NativeMethods.WsExToolWindow);
        if (wasVisible) Show();
    }

    private void ApplyRoundedCorners()
    {
        try
        {
            var handle = new WindowInteropHelper(this).Handle;
            var preference = NativeMethods.DwmwcpRound;
            _ = NativeMethods.DwmSetWindowAttribute(handle, NativeMethods.DwmwaWindowCornerPreference, ref preference, Marshal.SizeOf<int>());
        }
        catch
        {
            // Older Windows versions do not expose the corner preference attribute.
        }
    }

    private void ApplySystemBackdrop(HwndSource? source)
    {
        if (_windowHandle == nint.Zero || !OperatingSystem.IsWindowsVersionAtLeast(10, 0, 22000))
        {
            Background = (Brush)FindResource("BackgroundBrush");
            return;
        }

        try
        {
            Background = Brushes.Transparent;
            if (source?.CompositionTarget is not null)
                source.CompositionTarget.BackgroundColor = Colors.Transparent;

            var margins = new NativeMethods.DwmMargins { Left = -1, Right = -1, Top = -1, Bottom = -1 };
            _ = NativeMethods.DwmExtendFrameIntoClientArea(_windowHandle, ref margins);

            var backdrop = NativeMethods.DwmsbtTransientWindow;
            _ = NativeMethods.DwmSetWindowAttribute(
                _windowHandle,
                NativeMethods.DwmwaSystemBackdropType,
                ref backdrop,
                Marshal.SizeOf<int>());

            var useDarkMode = string.Equals(
                Services.AppServices.Current.DataStore.Data.Preferences.Theme,
                "dark",
                StringComparison.OrdinalIgnoreCase) ? 1 : 0;
            _ = NativeMethods.DwmSetWindowAttribute(
                _windowHandle,
                NativeMethods.DwmwaUseImmersiveDarkMode,
                ref useDarkMode,
                Marshal.SizeOf<int>());
        }
        catch
        {
            Background = (Brush)FindResource("BackgroundBrush");
        }
    }

    private void TitleBar_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ClickCount == 2)
        {
            ToggleMaximize();
            return;
        }

        DragMove();
    }

    private void MinimizeButton_Click(object sender, RoutedEventArgs e) => WindowState = WindowState.Minimized;
    private void MaximizeButton_Click(object sender, RoutedEventArgs e) => ToggleMaximize();
    private void CloseButton_Click(object sender, RoutedEventArgs e) => HideToTray();

    protected override void OnClosing(CancelEventArgs e)
    {
        if (!_allowApplicationExit)
        {
            e.Cancel = true;
            HideToTray();
            return;
        }
        base.OnClosing(e);
    }

    private void HideToTray()
    {
        Hide();
        ShowInTaskbar = false;
    }

    private void ShowFromTray()
    {
        ShowInTaskbar = true;
        if (!IsVisible) Show();
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
    }

    internal void ShowFromExternalActivation() => ShowFromTray();

    protected override void OnClosed(EventArgs e)
    {
        _trayIcon.Visible = false;
        _trayIcon.Dispose();
        Services.AppServices.Current.DataStore.Changed -= DataStore_Changed;
        ScreenshotHotkey.Pressed -= ScreenshotHotkey_Pressed;
        ScreenshotHotkey.Unregister();
        PrompterHotkeys.Pressed -= PrompterHotkeys_Pressed;
        PrompterHotkeys.SetBoardOpen(false);
        _shortcutHintWindow?.Close();
        _shortcutHintWindow = null;
        _prompterWindow?.Close();
        CloseEmbeddedMockInterview();
        base.OnClosed(e);
    }

    private void ToggleMaximize() =>
        WindowState = WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized;
}
