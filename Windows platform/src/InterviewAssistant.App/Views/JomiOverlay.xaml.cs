using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;
using InterviewAssistant.Services.Jomi;
using InterviewAssistant.ViewModels;

namespace InterviewAssistant.Views;

/// <summary>
/// Jomi's floating layer over the main content area (never over the sidebar): a draggable sprite that snaps to
/// the left or right edge, and the chat panel placed beside it. Layout math lives in <see cref="JomiLayout"/>.
/// </summary>
public partial class JomiOverlay : UserControl
{
    private JomiViewModel? _viewModel;
    private Point _pressPoint;
    private Point _pressSpriteOrigin;
    private bool _pressed;
    private bool _dragging;
    private bool _panelShown;

    public JomiOverlay()
    {
        InitializeComponent();
        DataContextChanged += OnDataContextChanged;
        Loaded += (_, _) => { StartBobbing(); UpdateVisibility(); };
        Unloaded += (_, _) => Bob.BeginAnimation(TranslateTransform.YProperty, null);
    }

    private static bool ReducedMotion => !SystemParameters.ClientAreaAnimation;

    private void OnDataContextChanged(object sender, DependencyPropertyChangedEventArgs e)
    {
        if (_viewModel is not null)
        {
            _viewModel.PropertyChanged -= ViewModel_PropertyChanged;
            _viewModel.MessageAdded -= ScrollToEnd;
        }
        _viewModel = e.NewValue as JomiViewModel;
        if (_viewModel is null) return;
        _viewModel.PropertyChanged += ViewModel_PropertyChanged;
        _viewModel.MessageAdded += ScrollToEnd;
        PlaceSprite();
        UpdateVisibility();
        UpdateModeDot();
    }

    private void ViewModel_PropertyChanged(object? sender, PropertyChangedEventArgs e)
    {
        switch (e.PropertyName)
        {
            case nameof(JomiViewModel.IsOpen):
                if (_viewModel!.IsOpen) ShowPanel(); else HidePanel();
                break;
            case nameof(JomiViewModel.IsExpanded):
                PlacePanel(animate: true);
                break;
            case nameof(JomiViewModel.IsHidden):
                UpdateVisibility();
                break;
            case nameof(JomiViewModel.ModeLabel):
                UpdateModeDot();
                break;
        }
    }

    private void UpdateVisibility()
    {
        Visibility = _viewModel?.IsHidden == true ? Visibility.Collapsed : Visibility.Visible;
        if (Visibility == Visibility.Visible) PlaceSprite();
    }

    private void UpdateModeDot()
    {
        if (_viewModel is null) return;
        ModeDot.SetResourceReference(System.Windows.Shapes.Shape.FillProperty, _viewModel.IsAIMode ? "SuccessBrush" : "WarningBrush");
    }

    // ───────────── Position ─────────────

    private double AreaWidth => Layer.ActualWidth;
    private double AreaHeight => Layer.ActualHeight;

    private void Layer_SizeChanged(object sender, SizeChangedEventArgs e)
    {
        PlaceSprite();
        PlacePanel(animate: false);
    }

    /// <summary>Puts the sprite at its saved edge and proportional height (also after a window resize).</summary>
    private void PlaceSprite()
    {
        if (_viewModel is null || AreaWidth <= 0 || AreaHeight <= 0 || _dragging) return;
        var rect = JomiLayout.Sprite(_viewModel.SpriteOnRight, _viewModel.SpriteRatio, AreaWidth, AreaHeight);
        StopAnimation(Sprite, Canvas.LeftProperty);
        StopAnimation(Sprite, Canvas.TopProperty);
        Canvas.SetLeft(Sprite, rect.X);
        Canvas.SetTop(Sprite, rect.Y);
        PlaceTip();
    }

    private JomiLayout.Rect SpriteRect() => new(Canvas.GetLeft(Sprite) is var x && double.IsFinite(x) ? x : 0,
        Canvas.GetTop(Sprite) is var y && double.IsFinite(y) ? y : 0, JomiLayout.SpriteSize, JomiLayout.SpriteSize);

    private void PlacePanel(bool animate)
    {
        if (_viewModel is null || !_panelShown || AreaWidth <= 0) return;
        var rect = JomiLayout.Panel(SpriteRect(), _viewModel.IsExpanded, AreaWidth, AreaHeight);
        ChatPanel.Width = rect.Width;
        ChatPanel.Height = rect.Height;
        ChatPanel.RenderTransformOrigin = new Point(rect.X > SpriteRect().X ? 0 : 1, 1);
        if (animate && !ReducedMotion)
        {
            Animate(ChatPanel, Canvas.LeftProperty, rect.X, 0.22);
            Animate(ChatPanel, Canvas.TopProperty, rect.Y, 0.22);
        }
        else
        {
            StopAnimation(ChatPanel, Canvas.LeftProperty);
            StopAnimation(ChatPanel, Canvas.TopProperty);
            Canvas.SetLeft(ChatPanel, rect.X);
            Canvas.SetTop(ChatPanel, rect.Y);
        }
    }

    private void PlaceTip()
    {
        TipBubble.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        var sprite = SpriteRect();
        var width = TipBubble.DesiredSize.Width;
        var onRight = sprite.X + sprite.Width / 2 >= AreaWidth / 2;
        Canvas.SetLeft(TipBubble, onRight ? sprite.X - width - 8 : sprite.Right + 8);
        Canvas.SetTop(TipBubble, sprite.Y + sprite.Height / 2 - TipBubble.DesiredSize.Height / 2);
    }

    // ───────────── Drag (moves after 5 px; otherwise it is a click) ─────────────

    private void Sprite_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        _pressed = true;
        _dragging = false;
        _pressPoint = e.GetPosition(Layer);
        var rect = SpriteRect();
        _pressSpriteOrigin = new Point(rect.X, rect.Y);
        Sprite.CaptureMouse();
        e.Handled = true;
    }

    private void Sprite_MouseMove(object sender, MouseEventArgs e)
    {
        if (!_pressed) return;
        var point = e.GetPosition(Layer);
        var delta = point - _pressPoint;
        if (!_dragging)
        {
            if (Math.Abs(delta.X) < JomiLayout.DragThreshold && Math.Abs(delta.Y) < JomiLayout.DragThreshold) return;
            _dragging = true;
            TipBubble.Visibility = Visibility.Collapsed;
            StopAnimation(Sprite, Canvas.LeftProperty);
            StopAnimation(Sprite, Canvas.TopProperty);
            SetDragLook(true);
        }
        var x = Math.Clamp(_pressSpriteOrigin.X + delta.X, 0, Math.Max(0, AreaWidth - JomiLayout.SpriteSize));
        var y = Math.Clamp(_pressSpriteOrigin.Y + delta.Y, 0, Math.Max(0, AreaHeight - JomiLayout.SpriteSize));
        Canvas.SetLeft(Sprite, x);
        Canvas.SetTop(Sprite, y);
        PlacePanel(animate: false);
    }

    private void Sprite_MouseLeftButtonUp(object sender, MouseButtonEventArgs e)
    {
        if (!_pressed) return;
        var wasDragging = _dragging;
        EndPress();
        if (!wasDragging)
        {
            _viewModel?.ToggleOpen();
            return;
        }
        SnapToEdge();
    }

    private void Sprite_LostMouseCapture(object sender, MouseEventArgs e)
    {
        if (!_pressed) return;
        var wasDragging = _dragging;
        EndPress();
        if (wasDragging) SnapToEdge();
    }

    private void EndPress()
    {
        _pressed = false;
        _dragging = false;
        if (Sprite.IsMouseCaptured) Sprite.ReleaseMouseCapture();
        SetDragLook(false);
    }

    private void SnapToEdge()
    {
        if (_viewModel is null) return;
        var current = SpriteRect();
        var (right, ratio) = JomiLayout.Snap(current.X, current.Y, AreaWidth, AreaHeight);
        _viewModel.SavePosition(right, ratio);
        var target = JomiLayout.Sprite(right, ratio, AreaWidth, AreaHeight);
        if (ReducedMotion)
        {
            Canvas.SetLeft(Sprite, target.X);
            Canvas.SetTop(Sprite, target.Y);
            PlacePanel(animate: false);
        }
        else
        {
            Animate(Sprite, Canvas.LeftProperty, target.X, 0.42, new ElasticEase { Oscillations = 1, Springiness = 6, EasingMode = EasingMode.EaseOut });
            Animate(Sprite, Canvas.TopProperty, target.Y, 0.3);
            // The panel follows the snapped position.
            var panel = JomiLayout.Panel(target, _viewModel.IsExpanded, AreaWidth, AreaHeight);
            if (_panelShown)
            {
                ChatPanel.Width = panel.Width;
                ChatPanel.Height = panel.Height;
                Animate(ChatPanel, Canvas.LeftProperty, panel.X, 0.3);
                Animate(ChatPanel, Canvas.TopProperty, panel.Y, 0.3);
            }
        }
    }

    private void SetDragLook(bool dragging)
    {
        var scale = dragging ? 1.08 : 1.0;
        var angle = dragging ? -6.0 : 0.0;
        if (ReducedMotion)
        {
            DragScale.ScaleX = DragScale.ScaleY = scale;
            DragRotate.Angle = angle;
            return;
        }
        var duration = new Duration(TimeSpan.FromSeconds(0.15));
        DragScale.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(scale, duration));
        DragScale.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(scale, duration));
        DragRotate.BeginAnimation(RotateTransform.AngleProperty, new DoubleAnimation(angle, duration));
    }

    private void Sprite_MouseEnter(object sender, MouseEventArgs e)
    {
        if (_viewModel is null || _viewModel.IsOpen || _dragging) return;
        TipBubble.Visibility = Visibility.Visible;
        PlaceTip();
    }

    private void Sprite_MouseLeave(object sender, MouseEventArgs e) => TipBubble.Visibility = Visibility.Collapsed;

    // ───────────── Panel ─────────────

    private void ShowPanel()
    {
        TipBubble.Visibility = Visibility.Collapsed;
        _panelShown = true;
        ChatPanel.Visibility = Visibility.Visible;
        PlacePanel(animate: false);
        if (ReducedMotion)
        {
            ChatPanel.Opacity = 1;
            PanelScale.ScaleX = PanelScale.ScaleY = 1;
        }
        else
        {
            var duration = new Duration(TimeSpan.FromSeconds(0.25));
            var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
            ChatPanel.BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, duration) { EasingFunction = ease });
            PanelScale.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(0.86, 1, duration) { EasingFunction = ease });
            PanelScale.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(0.86, 1, duration) { EasingFunction = ease });
        }
        Dispatcher.BeginInvoke(DispatcherPriority.Input, new Action(() => InputBox.Focus()));
        ScrollToEnd();
    }

    private void HidePanel()
    {
        _panelShown = false;
        if (ReducedMotion)
        {
            ChatPanel.Visibility = Visibility.Collapsed;
            return;
        }
        var duration = new Duration(TimeSpan.FromSeconds(0.18));
        var fade = new DoubleAnimation(1, 0, duration);
        fade.Completed += (_, _) =>
        {
            if (!_panelShown) ChatPanel.Visibility = Visibility.Collapsed;
        };
        ChatPanel.BeginAnimation(OpacityProperty, fade);
        PanelScale.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(1, 0.9, duration));
        PanelScale.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(1, 0.9, duration));
    }

    private void Header_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ClickCount == 2 && e.OriginalSource is not TextBlock { Parent: Button }) _viewModel?.ToggleExpandCommand.Execute(null);
    }

    private void ChatPanel_PreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Escape) return;
        // Let an open drop-down close first.
        if (e.OriginalSource is DependencyObject source && FindParent<ComboBox>(source) is { IsDropDownOpen: true }) return;
        _viewModel?.Close();
        e.Handled = true;
    }

    private void InputBox_PreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter || Keyboard.Modifiers.HasFlag(ModifierKeys.Shift)) return;
        if (InputBox.IsInputMethodEnabled && e.ImeProcessedKey != Key.None) return;   // committing an IME composition
        e.Handled = true;
        _viewModel?.SendCommand.Execute(null);
    }

    private void ScrollToEnd() =>
        Dispatcher.BeginInvoke(DispatcherPriority.Background, new Action(() => MessagesScroll.ScrollToEnd()));

    // ───────────── Animation helpers ─────────────

    private void StartBobbing()
    {
        Bob.BeginAnimation(TranslateTransform.YProperty, null);
        Bob.Y = 0;
        if (ReducedMotion) return;
        var animation = new DoubleAnimation(0, -5, new Duration(TimeSpan.FromSeconds(1.4)))
        {
            AutoReverse = true,
            RepeatBehavior = RepeatBehavior.Forever,
            EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut },
        };
        Bob.BeginAnimation(TranslateTransform.YProperty, animation);
    }

    private static void Animate(UIElement element, DependencyProperty property, double to, double seconds, IEasingFunction? ease = null)
    {
        var from = (double)element.GetValue(property);
        if (!double.IsFinite(from)) from = to;
        var animation = new DoubleAnimation(from, to, new Duration(TimeSpan.FromSeconds(seconds)))
        {
            EasingFunction = ease ?? new CubicEase { EasingMode = EasingMode.EaseOut },
            FillBehavior = FillBehavior.Stop,
        };
        animation.Completed += (_, _) => element.SetValue(property, to);
        element.SetValue(property, to);
        element.BeginAnimation(property, animation);
    }

    private static void StopAnimation(UIElement element, DependencyProperty property)
    {
        var value = (double)element.GetValue(property);
        element.BeginAnimation(property, null);
        if (double.IsFinite(value)) element.SetValue(property, value);
    }

    private static T? FindParent<T>(DependencyObject child) where T : DependencyObject
    {
        for (var current = child; current is not null; current = current is Visual or System.Windows.Media.Media3D.Visual3D ? VisualTreeHelper.GetParent(current) : LogicalTreeHelper.GetParent(current))
            if (current is T match) return match;
        return null;
    }
}
