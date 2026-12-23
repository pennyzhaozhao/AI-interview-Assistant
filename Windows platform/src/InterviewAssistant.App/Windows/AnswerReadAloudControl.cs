using System.Speech.Synthesis;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Media;
using InterviewAssistant.Infrastructure;
using InterviewAssistant.Services;

namespace InterviewAssistant.Windows;

public sealed class AnswerReadAloudControl : StackPanel, IDisposable
{
    private static readonly Regex Unspoken = new(
        @"(?s)\x60+[^\n]+?\x60+|\\\[[\s\S]*?\\\]|\\\(.*?\\\)|\$\$.*?\$\$|(?<![\\$])\$(?![\s$])[^$\n]+?\$(?![\d$])|\\begin\{([^}]+)\}.*?\\end\{\1\}");
    private static readonly Regex SentenceBreak = new(
        @"\r?\n+|(?<!\be\.g\.)(?<!\bi\.e\.)(?<!\bMr\.)(?<!\bMs\.)(?<!\bDr\.)(?<=[.!?])\s+",
        RegexOptions.IgnoreCase);
    private static readonly Regex EnglishText = new(@"[A-Za-z]");
    private static readonly Regex EastAsianText = new(@"[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]");
    private static readonly Regex WordPattern = new(@"[\p{L}\p{N}]+(?:[’'-][\p{L}\p{N}]+)*");
    private static readonly Brush SpokenInk = new SolidColorBrush(Color.FromRgb(0xFF, 0xE2, 0x59));

    private sealed record VisualWord(string Value, TextBlock Block, TextRange Range);
    private sealed record WordPosition(int Offset, int End, VisualWord Visual);

    private readonly Button _transport;
    private readonly Button _speed;
    private readonly TextBlock _status = new() { Foreground = Brushes.White, Visibility = Visibility.Collapsed };
    private readonly FrameworkElement _playIcon = CreateIcon("M5 9.331C5 5.686 5 3.795 6.405 3.007C7.811 2.219 9.424 3.206 12.533 5.108L16.897 7.777C19.746 9.52 21.28 10.458 21.28 12C21.28 13.542 19.746 14.48 16.897 16.223L12.533 18.892C9.424 20.794 7.811 21.781 6.405 20.993C5 20.205 5 18.314 5 14.669Z");
    private readonly FrameworkElement _pauseIcon = CreateIcon("M4 5.5C4 4.85 4 4.025 4.513 3.513C5.025 3 5.85 3 6.5 3L6.5 3C7.15 3 7.975 3 8.487 3.513C9 4.025 9 4.85 9 5.5L9 18.5C9 19.15 9 19.975 8.487 20.487C7.975 21 7.15 21 6.5 21L6.5 21C5.85 21 5.025 21 4.513 20.487C4 19.975 4 19.15 4 18.5Z M15 5.5C15 4.85 15 4.025 15.513 3.513C16.025 3 16.85 3 17.5 3L17.5 3C18.15 3 18.975 3 19.487 3.513C20 4.025 20 4.85 20 5.5L20 18.5C20 19.15 20 19.975 19.487 20.487C18.975 21 18.15 21 17.5 21L17.5 21C16.85 21 16.025 21 15.513 20.487C15 19.975 15 19.15 15 18.5Z");
    private readonly Dictionary<VisualWord, Brush> _colored = new();
    private SpeechSynthesizer? _speech;
    private Prompt? _active;
    private Panel? _answer;
    private string? _markdown;
    private string[] _sentences = [];
    private List<WordPosition>[] _wordPositions = [];
    private int _index, _offset, _utteranceOffset, _readThrough;
    private bool _started, _paused, _finished;
    private bool _slow = true;

    public AnswerReadAloudControl()
    {
        Margin = new Thickness(0, 0, 0, 4);
        Visibility = Visibility.Collapsed;
        var bar = new WrapPanel();
        var speaker = AddButton(bar, "Read from the beginning", () => Start(0, 0));
        speaker.Content = CreateIcon("M2 9.723C2 9.508 2 8.613 2.556 8.056C3.113 7.5 4.008 7.5 4.223 7.5L4.223 7.5C4.25 7.5 4.377 7.5 4.484 7.458C4.59 7.416 4.683 7.329 4.702 7.311L5.063 6.974C6.688 5.458 7.436 4.76 8.218 5.099C9 5.439 9 6.462 9 8.685L9 15.315C9 17.538 9 18.561 8.218 18.901C7.436 19.24 6.688 18.542 5.063 17.026L4.702 16.689C4.683 16.671 4.59 16.584 4.484 16.542C4.377 16.5 4.25 16.5 4.223 16.5L4.223 16.5C4.008 16.5 3.113 16.5 2.556 15.944C2 15.387 2 14.492 2 14.277Z M12.621 9.879A3 3 0 0 1 12.621 14.121 M15.627 6.873A7.25 7.25 0 0 1 15.627 17.127 M18.632 3.868A11.5 11.5 0 0 1 18.632 20.132");
        _speed = AddButton(bar, "Slow speed", ChangeSpeed);
        _transport = AddButton(bar, "Start or resume reading", TogglePlayback);
        bar.Children.Add(_status);
        Children.Add(bar);
        IsVisibleChanged += (_, _) => { if (!IsVisible && _active is not null) Stop(); };
    }

    public bool IsSpeaking => _active is not null && !_paused;

    public void Update(string markdown, Panel answer)
    {
        if (!ReferenceEquals(_answer, answer))
        {
            if (_answer is not null) _answer.PreviewMouseLeftButtonDown -= SeekOnDoubleClick;
            _answer = answer;
            answer.PreviewMouseLeftButtonDown += SeekOnDoubleClick;
        }
        if (_markdown != markdown)
        {
            var next = MarkdownAnswerRenderer.ReadAloudProse(markdown)
                .SelectMany(text => SentenceBreak.Split(Unspoken.Replace(text, " ")))
                .Select(Clean)
                .Where(text => EnglishText.IsMatch(text) && !EastAsianText.IsMatch(text))
                .ToArray();
            if (_started && (_index >= next.Length || !_sentences.Take(_index + 1).SequenceEqual(next.Take(_index + 1))))
            {
                Stop();
                _index = 0;
                _started = false;
                _finished = false;
            }
            _sentences = next;
            _markdown = markdown;
        }
        ClearHighlight();
        MapWords(answer);
        Paint();
        Refresh();
    }

    private static string Clean(string text)
    {
        text = Regex.Replace(text, @"^\s*(?:#{1,6}|[>*+-]|\d+[.)])\s+", "");
        text = Regex.Replace(text, @"\[(?<label>[^\]]+)\]\([^)]+\)", "$1");
        text = Regex.Replace(text, @"\*\*|__|(?<!\w)[*_]|[*_](?!\w)", "");
        return Regex.Replace(text, @"\s+", " ").Trim();
    }

    private static Button AddButton(Panel bar, string label, Action action)
    {
        var button = new Button
        {
            Content = LocalizationManager.Text(label),
            Margin = new Thickness(0, 0, 6, 2),
            Padding = new Thickness(6, 2, 6, 2),
            FontSize = 12
        };
        button.SetResourceReference(StyleProperty, "ReadAloudButtonStyle");
        System.Windows.Automation.AutomationProperties.SetName(button, LocalizationManager.Text(label));
        button.Click += (_, _) => action();
        bar.Children.Add(button);
        return button;
    }

    private static FrameworkElement CreateIcon(string path)
    {
        var canvas = new Canvas { Width = 24, Height = 24 };
        canvas.Children.Add(new System.Windows.Shapes.Path
        {
            Data = Geometry.Parse(path),
            Stroke = Brushes.WhiteSmoke,
            StrokeThickness = 1.75,
            StrokeLineJoin = PenLineJoin.Round,
            StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round
        });
        return new Viewbox { Width = 20, Height = 20, Child = canvas };
    }

    private void Start(int passage, int offset)
    {
        if (passage >= _sentences.Length) return;
        Stop();
        ClearHighlight();
        _index = passage;
        _offset = _readThrough = offset;
        _started = true;
        _finished = false;
        _status.Visibility = Visibility.Collapsed;
        Paint();
        Speak();
    }

    private void TogglePlayback()
    {
        if (!_started || _finished) { Start(0, 0); return; }
        if (IsSpeaking)
        {
            _speech?.Pause();
            _paused = true;
        }
        else
        {
            _paused = false;
            if (_active is not null) _speech?.Resume(); else Speak();
        }
        Refresh();
    }

    private void ChangeSpeed()
    {
        _slow = !_slow;
        if (_active is not null)
        {
            var wasPlaying = IsSpeaking;
            Stop();
            if (wasPlaying) Speak();
        }
        Refresh();
    }

    private SpeechSynthesizer? GetSpeech()
    {
        if (_speech is not null) return _speech;
        var speaker = new SpeechSynthesizer();
        var voice = speaker.GetInstalledVoices()
            .Where(item => item.Enabled && item.VoiceInfo.Culture.TwoLetterISOLanguageName == "en")
            .OrderByDescending(item => item.VoiceInfo.Culture.Name == "en-US")
            .FirstOrDefault();
        if (voice is null)
        {
            speaker.Dispose();
            return null;
        }
        _speech = speaker;
        speaker.SelectVoice(voice.VoiceInfo.Name);
        speaker.SpeakProgress += (_, args) => Dispatcher.InvokeAsync(() =>
        {
            if (!ReferenceEquals(args.Prompt, _active) || _paused) return;
            _offset = _utteranceOffset + args.CharacterPosition;
            _readThrough = _offset + args.CharacterCount;
            Paint(follow: true);
        });
        speaker.SpeakCompleted += (_, args) => Dispatcher.InvokeAsync(() =>
        {
            if (!ReferenceEquals(args.Prompt, _active)) return;
            _active = null;
            if (args.Error is not null) { ShowError(); Refresh(); return; }
            if (args.Cancelled) { Refresh(); return; }
            _readThrough = _sentences[_index].Length;
            Paint();
            if (_index + 1 < _sentences.Length)
            {
                _index++;
                _offset = _readThrough = 0;
                if (!_paused) Speak();
            }
            else
            {
                _finished = true;
                Refresh();
            }
        });
        return speaker;
    }

    private void Speak()
    {
        if (_index >= _sentences.Length) return;
        try
        {
            if (GetSpeech() is not { } speaker) { ShowError(); return; }
            speaker.Rate = _slow ? -3 : 0;
            _utteranceOffset = _offset;
            _active = speaker.SpeakAsync(_sentences[_index][_offset..]);
            Refresh();
        }
        catch (InvalidOperationException)
        {
            _speech?.Dispose();
            _speech = null;
            ShowError();
        }
    }

    public void Stop()
    {
        if (_active is not null)
        {
            _active = null;
            _speech?.SpeakAsyncCancelAll();
            if (_speech?.State == SynthesizerState.Paused) _speech.Resume();
        }
        _paused = false;
        Refresh();
    }

    private void ShowError()
    {
        _status.Text = LocalizationManager.Text("English voice unavailable");
        _status.Visibility = Visibility.Visible;
    }

    private void Refresh()
    {
        Visibility = _sentences.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        _transport.Content = IsSpeaking ? _pauseIcon : _playIcon;
        System.Windows.Automation.AutomationProperties.SetName(_transport,
            LocalizationManager.Text(IsSpeaking ? "Pause reading" : "Start or resume reading"));
        var speedLabel = LocalizationManager.Text(_slow ? "Slow speed" : "Normal speed");
        _speed.Content = speedLabel;
        System.Windows.Automation.AutomationProperties.SetName(_speed, speedLabel);
    }

    private void Paint(bool follow = false)
    {
        if (!_started || _index >= _wordPositions.Length) return;
        for (var i = 0; i <= _index; i++)
        {
            var end = i == _index ? _readThrough : _sentences[i].Length;
            foreach (var word in _wordPositions[i])
            {
                if (word.End > end) continue;
                if (_colored.TryAdd(word.Visual,
                    word.Visual.Range.GetPropertyValue(TextElement.ForegroundProperty) as Brush ?? word.Visual.Block.Foreground))
                {
                    word.Visual.Range.ApplyPropertyValue(TextElement.ForegroundProperty, SpokenInk);
                }
            }
        }
        if (!follow) return;
        var current = _wordPositions[_index].FirstOrDefault(word => word.End > _offset);
        if (current is null) return;
        var rect = WordBounds(current.Visual);
        if (!rect.IsEmpty) current.Visual.Block.BringIntoView(rect);
    }

    private void ClearHighlight()
    {
        foreach (var (word, color) in _colored)
            word.Range.ApplyPropertyValue(TextElement.ForegroundProperty, color);
        _colored.Clear();
    }

    private void SeekOnDoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (e.ClickCount != 2) return;
        for (var i = 0; i < _wordPositions.Length; i++)
        {
            foreach (var word in _wordPositions[i])
            {
                if (!word.Visual.Block.IsMouseOver || !WordBounds(word.Visual).Contains(e.GetPosition(word.Visual.Block))) continue;
                Start(i, word.Offset);
                e.Handled = true;
                return;
            }
        }
    }

    private static Rect WordBounds(VisualWord word)
    {
        var start = word.Range.Start.GetCharacterRect(LogicalDirection.Forward);
        var end = word.Range.End.GetCharacterRect(LogicalDirection.Backward);
        start.Union(end);
        return start;
    }

    private void MapWords(Panel answer)
    {
        var available = VisualWords(answer).ToList();
        var from = 0;
        _wordPositions = _sentences.Select(sentence =>
        {
            var positions = new List<WordPosition>();
            foreach (Match word in WordPattern.Matches(sentence))
            {
                var found = available.FindIndex(from, visual => visual.Value == word.Value);
                if (found < 0) continue;
                positions.Add(new WordPosition(word.Index, word.Index + word.Length, available[found]));
                from = found + 1;
            }
            return positions;
        }).ToArray();
    }

    private static IEnumerable<VisualWord> VisualWords(Panel root)
    {
        foreach (UIElement child in root.Children)
        {
            if (child is Panel panel)
                foreach (var nested in VisualWords(panel)) yield return nested;
            var prose = child is Border { Child: TextBlock quote } ? quote : child;
            if (prose is not TextBlock block) continue; // Fenced code cards wrap a grid.
            var positions = new List<(TextPointer Start, TextPointer End)>();
            var plain = new StringBuilder();
            for (var point = block.ContentStart; point is not null && point.CompareTo(block.ContentEnd) < 0;)
            {
                var text = point.GetTextInRun(LogicalDirection.Forward);
                if (text.Length == 0)
                {
                    if (point.GetAdjacentElement(LogicalDirection.Forward) is LineBreak)
                    {
                        plain.Append(' ');
                        positions.Add((point, point));
                    }
                    point = point.GetNextContextPosition(LogicalDirection.Forward);
                    continue;
                }
                for (var offset = 0; offset < text.Length; offset++)
                {
                    var start = point.GetPositionAtOffset(offset, LogicalDirection.Forward)!;
                    var end = point.GetPositionAtOffset(offset + 1, LogicalDirection.Backward)!;
                    plain.Append(text[offset]);
                    positions.Add((start, end));
                }
                point = point.GetPositionAtOffset(text.Length, LogicalDirection.Forward);
            }
            foreach (Match word in WordPattern.Matches(plain.ToString()))
                yield return new VisualWord(word.Value, block,
                    new TextRange(positions[word.Index].Start, positions[word.Index + word.Length - 1].End));
        }
    }

    public void Dispose()
    {
        Stop();
        if (_answer is not null) _answer.PreviewMouseLeftButtonDown -= SeekOnDoubleClick;
        _speech?.Dispose();
        _speech = null;
    }
}
