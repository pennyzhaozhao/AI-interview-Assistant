using System.Diagnostics;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media;

namespace InterviewAssistant.Infrastructure;

/// <summary>
/// Renders the small Markdown subset of Jomi messages and help articles into a TextBlock:
/// paragraphs, "- " and "1. " lists, **bold**, `code` and [links](https://…). Set via JomiMarkdown.Text="{Binding Text}".
/// </summary>
public static partial class JomiMarkdown
{
    public static readonly DependencyProperty TextProperty = DependencyProperty.RegisterAttached(
        "Text", typeof(string), typeof(JomiMarkdown), new PropertyMetadata("", OnTextChanged));

    public static string GetText(DependencyObject element) => (string)element.GetValue(TextProperty);
    public static void SetText(DependencyObject element, string value) => element.SetValue(TextProperty, value);

    private static void OnTextChanged(DependencyObject element, DependencyPropertyChangedEventArgs e)
    {
        if (element is not TextBlock block) return;
        block.Inlines.Clear();
        var lines = ((e.NewValue as string) ?? "").Replace("\r\n", "\n").Split('\n');
        var first = true;
        var pendingGap = false;
        foreach (var raw in lines)
        {
            var line = raw.TrimEnd();
            if (line.Length == 0)
            {
                pendingGap = !first;
                continue;
            }
            if (!first)
            {
                block.Inlines.Add(new LineBreak());
                if (pendingGap) block.Inlines.Add(new LineBreak());
            }
            pendingGap = false;
            first = false;

            var content = line.TrimStart();
            if (content.StartsWith("- ", StringComparison.Ordinal) || content.StartsWith("* ", StringComparison.Ordinal))
            {
                block.Inlines.Add(new Run("  •  "));
                content = content[2..];
            }
            else
            {
                var digits = 0;
                while (digits < content.Length && char.IsDigit(content[digits])) digits++;
                if (digits > 0 && digits + 1 < content.Length && content[digits] == '.' && content[digits + 1] == ' ')
                {
                    block.Inlines.Add(new Run("  " + content[..(digits + 1)] + " ") { FontWeight = FontWeights.SemiBold });
                    content = content[(digits + 2)..];
                }
            }
            AddInline(block, content);
        }
    }

    /// <summary>[label](https://…) only: help text can come from the server, so other schemes stay plain text.</summary>
    [GeneratedRegex(@"\[([^\]\n]+)\]\((https://[^\s)]+)\)")]
    private static partial Regex LinkPattern();

    private static void AddInline(TextBlock block, string text)
    {
        var index = 0;
        foreach (Match match in LinkPattern().Matches(text))
        {
            if (match.Index > index) AddStyled(block, text[index..match.Index]);
            if (Uri.TryCreate(match.Groups[2].Value, UriKind.Absolute, out var uri) && uri.Scheme == Uri.UriSchemeHttps)
            {
                var link = new Hyperlink(new Run(match.Groups[1].Value)) { NavigateUri = uri, ToolTip = uri.ToString(), Cursor = System.Windows.Input.Cursors.Hand };
                link.SetResourceReference(TextElement.ForegroundProperty, "PrimaryBrush");
                link.RequestNavigate += (_, e) =>
                {
                    try { Process.Start(new ProcessStartInfo(e.Uri.AbsoluteUri) { UseShellExecute = true }); }
                    catch { /* no browser available: nothing to do */ }
                    e.Handled = true;
                };
                block.Inlines.Add(link);
            }
            else
            {
                AddStyled(block, match.Value);
            }
            index = match.Index + match.Length;
        }
        if (index < text.Length) AddStyled(block, text[index..]);
    }

    private static void AddStyled(TextBlock block, string text)
    {
        var index = 0;
        while (index < text.Length)
        {
            var bold = text.IndexOf("**", index, StringComparison.Ordinal);
            var code = text.IndexOf('`', index);
            var next = bold < 0 ? code : code < 0 ? bold : Math.Min(bold, code);
            if (next < 0)
            {
                block.Inlines.Add(new Run(text[index..]));
                return;
            }
            if (next > index) block.Inlines.Add(new Run(text[index..next]));
            if (next == bold)
            {
                var end = text.IndexOf("**", bold + 2, StringComparison.Ordinal);
                if (end < 0) { block.Inlines.Add(new Run(text[bold..])); return; }
                block.Inlines.Add(new Run(text[(bold + 2)..end]) { FontWeight = FontWeights.SemiBold });
                index = end + 2;
            }
            else
            {
                var end = text.IndexOf('`', code + 1);
                if (end < 0) { block.Inlines.Add(new Run(text[code..])); return; }
                var run = new Run(text[(code + 1)..end]) { FontFamily = new FontFamily("Consolas") };
                run.SetResourceReference(TextElement.BackgroundProperty, "PrimarySoftBrush");
                block.Inlines.Add(run);
                index = end + 1;
            }
        }
    }
}
