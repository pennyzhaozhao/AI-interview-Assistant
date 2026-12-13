using System;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using InterviewAssistant.Services;

namespace InterviewAssistant.Windows;

internal sealed class FeedbackThreadWindow : Window
{
    private SupportFeedbackRecord _record;
    private readonly StackPanel _messages = new();
    private readonly ScrollViewer _scroller;
    private readonly TextBox _reply;
    private readonly Button _send;
    private readonly TextBlock _error;

    internal FeedbackThreadWindow(SupportFeedbackRecord record)
    {
        _record = record;
        Title = LocalizationManager.Text("Feedback Conversation");
        Width = 640;
        Height = 650;
        MinWidth = 500;
        MinHeight = 480;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        Background = ResourceBrush("SurfaceBrush", Brushes.White);

        var root = new Grid { Margin = new Thickness(22) };
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition());
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var header = new StackPanel { Margin = new Thickness(0, 0, 0, 16) };
        header.Children.Add(Text(LocalizationManager.Text("Feedback Conversation"), 24, FontWeights.Bold, "TextPrimaryBrush"));
        header.Children.Add(Text(record.Code, 11, FontWeights.Normal, "TextSecondaryBrush"));
        root.Children.Add(header);

        _scroller = new ScrollViewer
        {
            Content = _messages,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
        };
        Grid.SetRow(_scroller, 1);
        root.Children.Add(_scroller);

        var composer = new StackPanel { Margin = new Thickness(0, 16, 0, 0) };
        _reply = new TextBox
        {
            MinHeight = 78,
            MaxLength = 2000,
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Padding = new Thickness(11)
        };
        _reply.SetResourceReference(Control.BackgroundProperty, "InputBrush");
        _reply.SetResourceReference(Control.ForegroundProperty, "TextPrimaryBrush");
        _reply.SetResourceReference(Control.BorderBrushProperty, "BorderBrush");
        composer.Children.Add(_reply);
        _error = Text("", 11, FontWeights.Normal, "DangerBrush");
        _error.Margin = new Thickness(2, 6, 0, 0);
        composer.Children.Add(_error);
        _send = new Button
        {
            Content = LocalizationManager.Text("Send Reply"),
            HorizontalAlignment = HorizontalAlignment.Right,
            Padding = new Thickness(18, 9, 18, 9),
            Margin = new Thickness(0, 9, 0, 0)
        };
        _send.SetResourceReference(Control.BackgroundProperty, "PrimaryBrush");
        _send.Foreground = Brushes.White;
        _send.Click += async (_, _) => await SendAsync();
        composer.Children.Add(_send);
        Grid.SetRow(composer, 2);
        root.Children.Add(composer);
        Content = root;

        RenderMessages();
        Loaded += async (_, _) => await RefreshAsync();
    }

    private async Task RefreshAsync()
    {
        try
        {
            var records = await SupportLogUploader.RefreshHistoryAsync();
            _record = records.FirstOrDefault(item =>
                string.Equals(item.Code, _record.Code, StringComparison.OrdinalIgnoreCase)) ?? _record;
            RenderMessages();
        }
        catch
        {
            // The locally cached conversation remains usable when the service is unreachable.
        }
    }

    private async Task SendAsync()
    {
        var message = _reply.Text.Trim();
        if (message.Length == 0) return;
        _send.IsEnabled = false;
        _error.Text = "";
        try
        {
            _record = await SupportLogUploader.SendMessageAsync(_record.Code, message);
            _reply.Clear();
            RenderMessages();
        }
        catch (Exception exception)
        {
            _error.Text = exception.Message;
        }
        finally
        {
            _send.IsEnabled = true;
        }
    }

    private void RenderMessages()
    {
        _messages.Children.Clear();
        AddBubble("user", _record.Issue, _record.CreatedAt);
        foreach (var message in _record.Messages ?? []) AddBubble(message.Author, message.Body, message.CreatedAt);
        Dispatcher.BeginInvoke(new Action(() => _scroller.ScrollToEnd()));
    }

    private void AddBubble(string author, string body, DateTimeOffset createdAt)
    {
        var developer = string.Equals(author, "developer", StringComparison.OrdinalIgnoreCase);
        var content = new StackPanel();
        content.Children.Add(Text(body, 13, FontWeights.Normal, "TextPrimaryBrush"));
        var meta = Text($"{LocalizationManager.Text(developer ? "Developer" : "You")} · {createdAt.ToLocalTime():g}", 10, FontWeights.Normal, "TextSecondaryBrush");
        meta.Margin = new Thickness(0, 5, 0, 0);
        content.Children.Add(meta);
        var bubble = new Border
        {
            Child = content,
            CornerRadius = new CornerRadius(12),
            Padding = new Thickness(12),
            Margin = new Thickness(developer ? 85 : 0, 0, developer ? 0 : 85, 10),
            HorizontalAlignment = developer ? HorizontalAlignment.Right : HorizontalAlignment.Left,
            MaxWidth = 470
        };
        bubble.SetResourceReference(Border.BackgroundProperty, developer ? "PrimarySoftBrush" : "InputBrush");
        _messages.Children.Add(bubble);
    }

    private static TextBlock Text(string value, double size, FontWeight weight, string foregroundResource)
    {
        var text = new TextBlock { Text = value, FontSize = size, FontWeight = weight, TextWrapping = TextWrapping.Wrap };
        text.SetResourceReference(TextBlock.ForegroundProperty, foregroundResource);
        return text;
    }

    private static Brush ResourceBrush(string key, Brush fallback) =>
        Application.Current.TryFindResource(key) as Brush ?? fallback;
}
