using System.ComponentModel;
using System.IO;
using System.Speech.Synthesis;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using InterviewAssistant.Models;
using InterviewAssistant.Rag;
using InterviewAssistant.Services;

namespace InterviewAssistant.Windows;

public partial class MockInterviewWindow : UserControl
{
    private readonly MockInterviewLaunchConfig _config;
    private readonly AppDataStore _store = AppServices.Current.DataStore;
    private readonly SpeechRecognitionService _speech = new();
    private readonly SpeechSynthesizer _speaker = new();
    private readonly CancellationTokenSource _cancellation = new();
    private List<MockQuestionDraft> _questions = [];
    private InterviewSessionModel? _session;
    private int _currentIndex;
    private bool _isRecording;
    private bool _hasStarted;
    private bool _isClosed;
    private readonly System.Windows.Threading.DispatcherTimer _elapsedTimer = new() { Interval = TimeSpan.FromSeconds(1) };
    private readonly HashSet<Guid> _selectedKnowledgeBaseIds;
    private readonly HashSet<Guid> _selectedQuestionBankIds = [];
    private MockQuestionSource _questionSource = MockQuestionSource.Mixed;
    private int _questionCount = 6;
    private double _knowledgeBankRatio = 0.5;
    private bool _dynamicFollowUps = true;
    private bool _terminatedEarly;

    public event Action? CloseRequested;

    public MockInterviewWindow(MockInterviewLaunchConfig config)
    {
        _config = config;
        _selectedKnowledgeBaseIds = config.ActiveKnowledgeBaseIds.ToHashSet();
        InitializeComponent();
        Loaded += (_, _) =>
        {
            if (_hasStarted) return;
            _hasStarted = true;
            RoleBox.Text = _config.Role;
            PopulateKnowledgeBases();
            PopulateQuestionBanks(selectNew: true);
            UpdateRatioText();
            SetVisiblePanel(PreparationPanel);
        };
        _speech.Recognized += Speech_Recognized;
        _speech.PartialRecognized += text => Dispatcher.BeginInvoke(new Action(() => SpeechStatusText.Text = text));
        _speech.StatusChanged += text => Dispatcher.BeginInvoke(new Action(() => SpeechStatusText.Text = text));
        _elapsedTimer.Tick += (_, _) => UpdateElapsedTime();
    }

    private void PopulateKnowledgeBases()
    {
        KnowledgeBaseList.ItemsSource = _store.Data.KnowledgeBases.Select(item => new PreparationChoice(
            item.Id,
            item.Name,
            $"{item.Entries.Count(entry => entry.IsEnabled)} {LocalizationManager.Text("sources")}",
            _selectedKnowledgeBaseIds.Contains(item.Id))).ToList();
    }

    private void PopulateQuestionBanks(bool selectNew)
    {
        var banks = AvailableQuestionBanks().ToList();
        if (selectNew)
        {
            foreach (var item in banks) _selectedQuestionBankIds.Add(item.Entry.Id);
        }
        _selectedQuestionBankIds.IntersectWith(banks.Select(item => item.Entry.Id));
        QuestionBankList.ItemsSource = banks.Select(item => new PreparationChoice(
            item.Entry.Id,
            item.Entry.Title,
            $"{item.Base.Name} · {QuestionBankService.Decode(item.Entry.Content).Questions.Count} {LocalizationManager.Text("main questions")}",
            _selectedQuestionBankIds.Contains(item.Entry.Id))).ToList();
    }

    private IEnumerable<(KnowledgeBaseModel Base, KnowledgeEntryModel Entry)> AvailableQuestionBanks() =>
        _store.Data.KnowledgeBases
            .Where(item => _selectedKnowledgeBaseIds.Contains(item.Id))
            .SelectMany(item => item.Entries
                .Where(entry => entry.IsEnabled && KnowledgeEntryKinds.Of(entry) == KnowledgeEntryKinds.QuestionBank)
                .Select(entry => (item, entry)));

    private void KnowledgeSelection_Changed(object sender, RoutedEventArgs e)
    {
        if (sender is not CheckBox { Tag: Guid id } box) return;
        if (box.IsChecked == true) _selectedKnowledgeBaseIds.Add(id); else _selectedKnowledgeBaseIds.Remove(id);
        if (IsLoaded) PopulateQuestionBanks(selectNew: box.IsChecked == true);
    }

    private void QuestionBankSelection_Changed(object sender, RoutedEventArgs e)
    {
        if (sender is not CheckBox { Tag: Guid id } box) return;
        if (box.IsChecked == true) _selectedQuestionBankIds.Add(id); else _selectedQuestionBankIds.Remove(id);
    }

    private void QuestionSource_Changed(object sender, RoutedEventArgs e)
    {
        if (!IsInitialized) return;
        _questionSource = AISourceButton.IsChecked == true ? MockQuestionSource.AI : BankSourceButton.IsChecked == true ? MockQuestionSource.QuestionBank : MockQuestionSource.Mixed;
        if (QuestionBankSection is not null) QuestionBankSection.Visibility = _questionSource == MockQuestionSource.AI ? Visibility.Collapsed : Visibility.Visible;
        if (RatioSection is not null) RatioSection.Visibility = _questionSource == MockQuestionSource.Mixed ? Visibility.Visible : Visibility.Collapsed;
    }

    private void QuestionRatioSlider_ValueChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        _knowledgeBankRatio = e.NewValue / 100;
        UpdateRatioText();
    }

    private void UpdateRatioText()
    {
        if (BankRatioText is null || AIRatioText is null) return;
        BankRatioText.Text = $"{LocalizationManager.Text("Q&A Bank")} {(int)Math.Round(_knowledgeBankRatio * 100)}%";
        AIRatioText.Text = $"{LocalizationManager.Text("AI Generated")} {100 - (int)Math.Round(_knowledgeBankRatio * 100)}%";
    }

    private async void StartPreparedInterview_Click(object sender, RoutedEventArgs e)
    {
        if (_questionSource != MockQuestionSource.AI && _selectedQuestionBankIds.Count == 0)
        {
            MessageBox.Show(LocalizationManager.Text("Select at least one structured Q&A bank."), "Interview AI", MessageBoxButton.OK, MessageBoxImage.Information);
            return;
        }
        if (CountCustomButton.IsChecked == true)
        {
            if (!int.TryParse(CustomCountBox.Text.Trim(), out _questionCount) || _questionCount is < 1 or > 50)
            {
                MessageBox.Show(LocalizationManager.Text("Enter a number from 1 to 50."), "Interview AI", MessageBoxButton.OK, MessageBoxImage.Information);
                CustomCountBox.Focus();
                CustomCountBox.SelectAll();
                return;
            }
        }
        else
        {
            _questionCount = Count15Button.IsChecked == true ? 15 : Count10Button.IsChecked == true ? 10 : Count3Button.IsChecked == true ? 3 : 6;
        }
        _dynamicFollowUps = DynamicFollowUpsCheck.IsChecked == true;
        await StartInterviewAsync();
    }

    private void CustomCountBox_GotKeyboardFocus(object sender, KeyboardFocusChangedEventArgs e)
    {
        CountCustomButton.IsChecked = true;
    }

    public void CloseSession()
    {
        if (_isClosed) return;
        _isClosed = true;
        _cancellation.Cancel();
        _elapsedTimer.Stop();
        _speech.Dispose();
        try { _speaker.SpeakAsyncCancelAll(); _speaker.Dispose(); } catch { }
        if (_session is { EndedAt: null })
        {
            _session.EndedAt = DateTimeOffset.Now;
            _session.UpdatedAt = DateTimeOffset.Now;
            _store.ScheduleSave();
        }
    }

    private async Task StartInterviewAsync()
    {
        SetVisiblePanel(LoadingPanel);
        try
        {
            var context = await BuildContextAsync();
            try
            {
                _questions = await GenerateQuestionsAsync(context, _cancellation.Token);
            }
            catch (Exception exception) when (exception is not OperationCanceledException)
            {
                _questions = FallbackQuestions();
                SpeechStatusText.Text = exception.Message;
            }
            if (_questions.Count == 0) _questions = FallbackQuestions();
            _session = new InterviewSessionModel
            {
                Title = $"{LocalizationManager.Text("Mock Interview")} - {RoleValue}",
                Role = RoleValue,
                Context = context,
                ActiveKnowledgeBaseIds = _selectedKnowledgeBaseIds.ToList(),
                Kind = "mock"
            };
            _store.Data.Sessions.Add(_session);
            _store.ScheduleSave();
            _currentIndex = 0;
            ElapsedText.Visibility = Visibility.Visible;
            _elapsedTimer.Start();
            UpdateElapsedTime();
            ShowCurrentQuestion();
            SetVisiblePanel(InterviewPanel);
            SpeakCurrentQuestion();
        }
        catch (OperationCanceledException) { }
        catch (Exception exception)
        {
            ErrorText.Text = exception.Message;
            SetVisiblePanel(ErrorPanel);
        }
    }

    private void UpdateElapsedTime()
    {
        if (_session is null) return;
        var elapsed = DateTimeOffset.Now - _session.StartedAt;
        ElapsedText.Text = $"◷ {(int)elapsed.TotalMinutes:00}:{elapsed.Seconds:00}";
    }

    private async Task<List<MockQuestionDraft>> GenerateQuestionsAsync(string context, CancellationToken cancellationToken)
    {
        var prepared = PreparedQuestionDrafts();
        if (_questionSource == MockQuestionSource.QuestionBank) return prepared.Take(_questionCount).ToList();
        if (_questionSource == MockQuestionSource.Mixed)
        {
            var bankCount = Math.Min(prepared.Count, Math.Max(1, (int)Math.Round(_questionCount * _knowledgeBankRatio)));
            var generated = await GenerateAIQuestionsAsync(_questionCount - bankCount, context, cancellationToken);
            return prepared.Take(bankCount).Concat(generated).ToList();
        }
        return await GenerateAIQuestionsAsync(_questionCount, context, cancellationToken);
    }

    private List<MockQuestionDraft> PreparedQuestionDrafts()
    {
        var result = AvailableQuestionBanks()
            .Where(item => _selectedQuestionBankIds.Contains(item.Entry.Id))
            .SelectMany(item => QuestionBankService.Decode(item.Entry.Content).Questions
                .Where(question => !string.IsNullOrWhiteSpace(question.Question))
                .Select(question => NormalizeQuestionDraft(new MockQuestionDraft(item.Entry.Title, question.Question.Trim(), 0))))
            .ToList();
        if (RandomOrderButton.IsChecked == true) result = result.OrderBy(_ => Random.Shared.Next()).ToList();
        return result;
    }

    private async Task<List<MockQuestionDraft>> GenerateAIQuestionsAsync(int count, string context, CancellationToken cancellationToken)
    {
        if (count <= 0) return [];
        var language = OutputLanguage();
        var prompt = $$"""
            Generate {{count}} realistic MAIN interview questions for a mock interview. Skip self-introduction.
            Role: {{RoleValue}}
            Job description: {{_config.JobDescription}}
            Interviewer language: {{language}}

            Use the candidate knowledge base to ask personal, project-specific questions. Prioritize personal responsibilities, decisions, implementation details, trade-offs, failure handling, fallback plans, and measurable results. Include project deep-dives, role fundamentals, behavioral questions, and realistic scenarios. Avoid obscure trivia.
            Every question must be exactly one concise interrogative sentence. Do not combine multiple sub-questions. Keep Chinese questions within about 45 Chinese characters and English questions within about 25 words.
            All category and question values must be written in {{language}}.
            Return strict JSON only:
            {"questions":[{"category":"Project Deep Dive","question":"..."}]}

            Context:
            {{context}}
            """;
        var raw = await AppServices.Current.AI.CompleteAsync(CurrentAIConfig(), $"You are a realistic interviewer. Return valid JSON only. Write all content in {language}.", prompt, 1800, cancellationToken);
        var decoded = JsonSerializer.Deserialize<MockQuestionEnvelope>(ExtractJson(raw), JsonOptions);
        return decoded?.Questions?.Where(item => !string.IsNullOrWhiteSpace(item.Question)).Take(count).Select(NormalizeQuestionDraft).ToList() ?? [];
    }

    private MockQuestionDraft NormalizeQuestionDraft(MockQuestionDraft item)
    {
        item.Category = NormalizeCategory(item.Category);
        item.Question = CompactQuestion(item.Question);
        return item;
    }

    private string NormalizeCategory(string category)
    {
        var clean = Regex.Replace(category ?? "", @"\s+", " ").Trim();
        if (OutputLanguage() == "Simplified Chinese")
        {
            var key = clean.ToLowerInvariant();
            if (key.Contains("project")) return "项目经历";
            if (key.Contains("behavior") || key.Contains("decision")) return "行为面试";
            if (key.Contains("engineering") || key.Contains("performance") || key.Contains("practice")) return "技术实践";
            if (key.Contains("rag") || key.Contains("fine-tun") || key.Contains("alignment") || key.Contains("knowledge") || key.Contains("fundamental")) return "专业知识";
            if (key.Contains("evaluation") || key.Contains("lifecycle") || key.Contains("comprehensive")) return "综合问题";
            if (key.Contains("role") || key.Contains("fit")) return "岗位匹配";
            if (key.Contains("follow")) return "追问";
            return clean;
        }

        return clean switch
        {
            "项目经历" or "项目深挖" => "Project Deep Dive",
            "行为面试" or "行为面" => "Behavioral",
            "技术实践" => "Technical Practice",
            "专业知识" => "Professional Knowledge",
            "综合问题" => "Comprehensive",
            "岗位匹配" => "Role Fit",
            "追问" => "Follow-up",
            _ => clean
        };
    }

    private static string CompactQuestion(string value)
    {
        var clean = Regex.Replace(value ?? "", @"\s+", " ").Trim();
        if (clean.Length == 0) return clean;
        var questionEnd = clean.IndexOfAny(new[] { '？', '?' });
        if (questionEnd >= 0)
        {
            var before = clean[..(questionEnd + 1)];
            var lastBreak = Math.Max(Math.Max(before.LastIndexOf('。'), before.LastIndexOf('.')), Math.Max(before.LastIndexOf('！'), before.LastIndexOf('!')));
            if (lastBreak >= 0 && lastBreak + 1 < before.Length - 8) before = before[(lastBreak + 1)..].Trim();
            return before;
        }
        var sentenceEnd = clean.IndexOfAny(new[] { '。', '.', '！', '!' });
        return sentenceEnd >= 0 ? clean[..(sentenceEnd + 1)] : clean;
    }

    private void ShowCurrentQuestion()
    {
        var question = _questions[_currentIndex];
        ProgressText.Text = $"{LocalizationManager.Text("Question")} {_currentIndex + 1} / {_questions.Count}";
        ProgressPercentText.Text = $"{(_currentIndex + 1) * 100 / _questions.Count}%";
        InterviewProgress.Value = (double)(_currentIndex + 1) / _questions.Count;
        QuestionText.Text = question.Question;
        CategoryText.Text = question.Category;
        CategoryBadge.Visibility = string.IsNullOrWhiteSpace(question.Category) ? Visibility.Collapsed : Visibility.Visible;
        AnswerBox.Text = "";
        SubmitButtonText.Text = LocalizationManager.Text("Complete Answer");
        SpeechStatusText.Text = LocalizationManager.Text("Ready to record");
        ProgressList.ItemsSource = _questions.Select((item, index) => new ProgressItem(
            index < _currentIndex ? "\uE930" : index == _currentIndex ? "\uE91F" : "\uEA3A",
            string.IsNullOrWhiteSpace(item.Category) ? $"{LocalizationManager.Text("Question")} {index + 1}" : item.Category,
            index == _currentIndex ? "#2F6BFF" : index < _currentIndex ? "#22A55A" : "#8190A8",
            index == _currentIndex ? "#162F6BFF" : "#00000000")).ToList();
        RefreshTranscript();
    }

    private async void RecordButton_Click(object sender, RoutedEventArgs e)
    {
        if (_isRecording)
        {
            StopRecording();
            return;
        }
        _speaker.SpeakAsyncCancelAll();
        _isRecording = await _speech.StartAsync(SpeechLanguageCode());
        UpdateRecordButton();
    }

    private void StopRecording()
    {
        _speech.Stop();
        _isRecording = false;
        UpdateRecordButton();
    }

    private void UpdateRecordButton()
    {
        RecordButtonText.Text = LocalizationManager.Text(_isRecording ? "Stop Recording" : "Start Recording");
        RecordIcon.Text = _isRecording ? "\uE71A" : "\uE720";
        // Like macOS: the record button turns prominent while listening.
        RecordButton.Style = (Style)FindResource(_isRecording ? "PrimaryButtonStyle" : "SecondaryButtonStyle");
    }

    private void Speech_Recognized(string text)
    {
        Dispatcher.BeginInvoke(new Action(() =>
        {
            var clean = text.Trim();
            if (clean.Length == 0) return;
            AnswerBox.Text = string.IsNullOrWhiteSpace(AnswerBox.Text) ? clean : $"{AnswerBox.Text.TrimEnd()} {clean}";
            AnswerBox.CaretIndex = AnswerBox.Text.Length;
            AnswerBox.ScrollToEnd();
            SpeechStatusText.Text = LocalizationManager.Text("Speech recognized");
            RefreshTranscript();
        }));
    }

    private void RefreshTranscript()
    {
        var builder = new StringBuilder();
        if (_session is not null)
        {
            foreach (var turn in _session.Turns)
            {
                builder.AppendLine(LocalizationManager.Text("AI Interviewer"));
                builder.AppendLine(turn.Question).AppendLine();
                builder.AppendLine(LocalizationManager.Text("My Answer"));
                builder.AppendLine(turn.Answer).AppendLine().AppendLine();
            }
        }
        if (!string.IsNullOrWhiteSpace(AnswerBox.Text))
        {
            builder.AppendLine(LocalizationManager.Text("My Answer"));
            builder.Append(AnswerBox.Text.Trim());
        }
        TranscriptText.Text = builder.ToString();
    }

    private async void SubmitAnswer_Click(object sender, RoutedEventArgs e)
    {
        if (_session is null) return;
        StopRecording();
        var answer = AnswerBox.Text.Trim();
        if (answer.Length == 0)
        {
            SpeechStatusText.Text = LocalizationManager.Text("Record or type an answer first.");
            return;
        }
        var question = _questions[_currentIndex];
        var turn = new ConversationTurnModel { Question = question.Question, Category = question.Category, Answer = answer, SpeakerLabel = "candidate" };
        _session.Turns.Add(turn);
        _session.UpdatedAt = DateTimeOffset.Now;
        _store.ScheduleSave();
        SubmitAnswerButton.IsEnabled = false;
        SubmitButtonText.Text = LocalizationManager.Text("Preparing Next Question...");
        try
        {
            var assessment = await AssessAnswerAsync(question, answer);
            turn.Score = Math.Clamp(assessment.Score, 0, 10);
            if (ShouldTerminateEarly())
            {
                _terminatedEarly = true;
                SetVisiblePanel(EvaluatingPanel);
                await EvaluateAsync();
                return;
            }
            if (_dynamicFollowUps && assessment.ShouldFollowUp && _questions.Count < 16 && question.FollowUpDepth < 2 && !string.IsNullOrWhiteSpace(assessment.Question))
            {
                _questions.Insert(_currentIndex + 1, NormalizeQuestionDraft(new MockQuestionDraft(
                    string.IsNullOrWhiteSpace(assessment.Category) ? LocalizationManager.Text("Follow-up") : assessment.Category,
                    assessment.Question.Trim(),
                    question.FollowUpDepth + 1)));
            }
        }
        catch (Exception exception) when (exception is not OperationCanceledException)
        {
            SpeechStatusText.Text = exception.Message;
        }
        finally
        {
            _store.ScheduleSave();
        }
        if (_currentIndex < _questions.Count - 1)
        {
            _currentIndex++;
            ShowCurrentQuestion();
            SpeakCurrentQuestion();
            return;
        }
        SetVisiblePanel(EvaluatingPanel);
        await EvaluateAsync();
    }

    private async Task<MockAnswerAssessment> AssessAnswerAsync(MockQuestionDraft question, string answer)
    {
        if (_session is null) return new(6, false, "", "");
        var recent = string.Join("\n\n", _session.Turns.TakeLast(4).Select(turn => $"Q: {turn.Question}\nA: {turn.Answer}"));
        var prompt = $$"""
            Silently score the latest answer from 0 to 10, then decide whether a realistic interviewer should ask a follow-up.
            A score of 6 is passing. Judge authenticity, technical correctness, logic, personal contribution, detail, and evidence. Ignore likely speech-recognition homophones, typos, and transcription errors. Never reveal the score in the follow-up.
            Ask a follow-up only to verify authenticity, clarify personal contribution, explore implementation/trade-offs/failure handling, or test a technical claim. Do not repeat the original question, coach the candidate, or ask obscure trivia.
            The follow-up must be exactly one concise interrogative sentence with no bundled sub-questions.
            A simple answer gets at most one follow-up; a complex implementation answer may get a second-level follow-up.
            Dynamic follow-ups enabled: {{_dynamicFollowUps}}
            Follow-up depth: {{question.FollowUpDepth}}
            Language: {{OutputLanguage()}}

            Latest question: {{question.Question}}
            Latest answer: {{answer}}

            Recent interview:
            {{recent}}

            Return JSON only:
            {"score":8,"shouldFollowUp":true,"category":"Follow-up","question":"..."}
            """;
        var raw = await AppServices.Current.AI.CompleteAsync(CurrentAIConfig(), "You are a rigorous but fair interviewer. Return valid JSON only.", prompt, 550, _cancellation.Token);
        return JsonSerializer.Deserialize<MockAnswerAssessment>(ExtractJson(raw), JsonOptions) ?? new(6, false, "", "");
    }

    private bool ShouldTerminateEarly()
    {
        if (_session is null) return false;
        var scores = _session.Turns.Select(turn => turn.Score).Where(score => score > 0).ToList();
        return (scores.Count >= 3 && scores.TakeLast(3).All(score => score < 6)) || scores.Count(score => score < 6) >= 5;
    }

    private async Task EvaluateAsync()
    {
        if (_session is null) return;
        try
        {
            var interview = string.Join("\n\n", _session.Turns.Select((turn, index) => $"Q{index + 1} [{turn.Category}] {turn.Question}\nAnswer: {turn.Answer}"));
            var language = OutputLanguage();
            var prompt = $$"""
                Evaluate this mock interview for role "{{_session.Role}}".
                Evaluation language: {{language}}
                Interview terminated early by the failure rule: {{_terminatedEarly}}
                Give polished, professional, specific coaching like a senior interviewer. Ignore likely speech-recognition homophones, typos, and transcription errors; judge intended technical content and logic. Every strength and improvement must cite evidence.
                Scoring and decision rules:
                - Score each answer from 0 to 10; 6 is passing.
                - Generic "how I used X" questions are lower-weight authenticity checks. Reasonable answers normally score 6-8.
                - Clearly fabricated or seriously implausible claims score 5 or below. Doubtful or incomplete details lose 0.5-1 point in the reasoning.
                - Strong answers (7.5+) may establish valid technical context for later follow-ups.
                - The result is FAILED after 3 consecutive scores below 6 or 5 total scores below 6; otherwise PASSED after the planned interview.
                - Give exactly 2-3 core improvement suggestions.
                For each question:
                - feedback must evaluate the user's actual answer: what was strong, what was missing, why it matters, and one concrete next action.
                - suggestedAnswer must be a rewritten model answer in first person, customized to the user's answer, role, JD, and context.
                - feedback and suggestedAnswer must NOT be the same text.
                - If the user's answer is short, explicitly say which details are missing and produce a stronger sample answer with plausible structure, not a generic template.
                Return strict JSON only:
                {
                  "overallScore": 76,
                  "summary": "Start with PASSED or FAILED and the reason, then summarize role fit, authenticity, structure, evidence, and readiness.",
                  "strengths": ["Specific observed strength with evidence", "Specific observed strength with evidence", "Specific observed strength with evidence"],
                  "improvements": ["Concrete improvement with next action", "Concrete improvement with next action", "Concrete improvement with next action"],
                  "questions": [
                    {"index":1,"score":8,"feedback":"Specific critique of this answer only. Mention evidence and missing details.","suggestedAnswer":"First-person polished answer that the candidate could say."}
                  ]
                }
                Include one questions item for every interview question.

                Interview:
                {{interview}}

                Context:
                {{_session.Context}}
                """;
            var raw = await AppServices.Current.AI.CompleteAsync(CurrentAIConfig(), $"You are a senior interview coach. Return valid JSON only. Write all feedback and suggested answers in {language}.", prompt, 3600, _cancellation.Token);
            ApplyEvaluation(raw);
        }
        catch (Exception exception) when (exception is not OperationCanceledException)
        {
            ApplyFallbackEvaluation(exception.Message);
        }
        _session.EndedAt = DateTimeOffset.Now;
        _session.UpdatedAt = DateTimeOffset.Now;
        await _store.SaveAsync();
        ShowResults();
    }

    private void ApplyEvaluation(string raw)
    {
        if (_session is null) return;
        var evaluation = JsonSerializer.Deserialize<MockEvaluation>(ExtractJson(raw), JsonOptions)
            ?? throw new InvalidDataException("The evaluation response was not valid JSON.");
        _session.OverallScore = Math.Clamp(evaluation.OverallScore, 0, 100);
        _session.SummaryFeedback = evaluation.Summary ?? "";
        if (_terminatedEarly && !_session.SummaryFeedback.StartsWith("FAILED", StringComparison.OrdinalIgnoreCase) && !_session.SummaryFeedback.StartsWith("失败", StringComparison.Ordinal))
            _session.SummaryFeedback = (OutputLanguage() == "Simplified Chinese" ? "失败：已触发提前终止规则。" : "FAILED: the early-termination rule was triggered. ") + _session.SummaryFeedback;
        _session.StrengthsText = BulletList(evaluation.Strengths);
        _session.ImprovementsText = BulletList(evaluation.Improvements);
        foreach (var item in evaluation.Questions ?? [])
        {
            var index = item.Index - 1;
            if (index < 0 || index >= _session.Turns.Count) continue;
            _session.Turns[index].Score = Math.Clamp(item.Score, 0, 10);
            _session.Turns[index].Feedback = item.Feedback ?? "";
            _session.Turns[index].SuggestedAnswer = item.SuggestedAnswer ?? "";
        }
        FillMissingEvaluation();
    }

    private void ApplyFallbackEvaluation(string error)
    {
        if (_session is null) return;
        var scores = _session.Turns.Select(turn => turn.Answer.Length switch { < 30 => 4, < 100 => 6, _ => 8 }).ToArray();
        _session.OverallScore = scores.Length == 0 ? 0 : (int)Math.Round(scores.Average() * 10);
        var outcome = _terminatedEarly ? (OutputLanguage() == "Simplified Chinese" ? "失败：已触发提前终止规则。" : "FAILED: the early-termination rule was triggered.") : LocalizationManager.Text("Evaluation complete.");
        _session.SummaryFeedback = $"{outcome} {error}";
        _session.StrengthsText = "• " + LocalizationManager.Text("Completed the mock interview with recorded answers.");
        _session.ImprovementsText = "• " + LocalizationManager.Text("Use the STAR structure and add concrete evidence to every answer.");
        for (var index = 0; index < _session.Turns.Count; index++)
        {
            _session.Turns[index].Score = scores[index];
            _session.Turns[index].Feedback = LocalizationManager.Text("Add clearer context, your specific actions, and measurable results.");
            _session.Turns[index].SuggestedAnswer = LocalizationManager.Text("Rewrite this answer with Situation, Task, Action, and Result, then connect it to the target role.");
        }
    }

    private void FillMissingEvaluation()
    {
        if (_session is null) return;
        if (string.IsNullOrWhiteSpace(_session.SummaryFeedback)) _session.SummaryFeedback = LocalizationManager.Text("Evaluation complete.");
        if (string.IsNullOrWhiteSpace(_session.StrengthsText)) _session.StrengthsText = "• " + LocalizationManager.Text("Completed the mock interview with recorded answers.");
        if (string.IsNullOrWhiteSpace(_session.ImprovementsText)) _session.ImprovementsText = "• " + LocalizationManager.Text("Use the STAR structure and add concrete evidence to every answer.");
        foreach (var turn in _session.Turns)
        {
            if (turn.Score <= 0) turn.Score = turn.Answer.Length < 60 ? 5 : 7;
            if (string.IsNullOrWhiteSpace(turn.Feedback)) turn.Feedback = LocalizationManager.Text("Add clearer context, your specific actions, and measurable results.");
            if (string.IsNullOrWhiteSpace(turn.SuggestedAnswer)) turn.SuggestedAnswer = LocalizationManager.Text("Rewrite this answer with Situation, Task, Action, and Result, then connect it to the target role.");
        }
    }

    private void ShowResults()
    {
        if (_session is null) return;
        _elapsedTimer.Stop();
        ScoreText.Text = _session.OverallScore.ToString();
        SummaryText.Text = _session.SummaryFeedback;
        StrengthsText.Text = _session.StrengthsText;
        ImprovementsText.Text = _session.ImprovementsText;
        ReviewList.ItemsSource = _session.Turns.Select((turn, index) => new ReviewItem(index + 1, turn)).ToList();
        SetVisiblePanel(ResultsPanel);
    }

    private void SpeakCurrentQuestion()
    {
        try
        {
            _speaker.SpeakAsyncCancelAll();
            _speaker.Rate = 0;
            var language = SpeechLanguageCode() == "zh-Hans" ? "zh-CN" : "en-US";
            var voice = _speaker.GetInstalledVoices()
                .FirstOrDefault(item => item.Enabled && item.VoiceInfo.Culture.Name.Equals(language, StringComparison.OrdinalIgnoreCase));
            if (voice is not null) _speaker.SelectVoice(voice.VoiceInfo.Name);
            _speaker.SpeakAsync(_questions[_currentIndex].Question);
        }
        catch (Exception exception) { SpeechStatusText.Text = exception.Message; }
    }

    /// <summary>
    /// Mock-interview context: role, JD, skills, the compact core profile and passages retrieved locally for the role
    /// and job description (one per document, for breadth) — not the whole knowledge base.
    /// </summary>
    private async Task<string> BuildContextAsync()
    {
        var ids = _selectedKnowledgeBaseIds;
        var skills = KnowledgeContextFormatter.Skills(_store.Data.KnowledgeBases, ids);
        var focus = $"{RoleValue}\n{PromptTokenBudget.Fit(_config.JobDescription, 300)}";
        KnowledgePromptContext knowledge;
        try
        {
            knowledge = await RagPromptContext.BuildAsync(AppServices.Current.KnowledgeIndex, focus, _store.Data.KnowledgeBases, ids, [], RoleValue,
                PromptBudget.Default with { CoreProfile = 600 }, options: RetrievalOptions.Default with { TopK = 8, MaxChunksPerEntry = 1 });
        }
        catch (Exception)
        {
            knowledge = new KnowledgePromptContext(KnowledgeContextFormatter.CoreProfile(_store.Data.KnowledgeBases, ids, 600), "", RetrievalResult.Empty(RetrievalMode.None));
        }
        var text = $"Target role: {RoleValue}\n\nJob description:\n{PromptTokenBudget.Fit(_config.JobDescription, PromptBudget.Default.JobContext)}\n\n"
            + (skills.Count > 0 ? $"Candidate skills (ask about these where relevant): {string.Join(", ", skills)}\n\n" : "")
            + $"Candidate profile:\n{knowledge.CoreProfile}"
            + (knowledge.RetrievedKnowledge.Length > 0 ? $"\n\n{knowledge.RetrievedKnowledge}" : "");
        return text;
    }

    private List<MockQuestionDraft> FallbackQuestions()
    {
        var role = RoleValue;
        if (OutputLanguage() == "Simplified Chinese")
        {
            return new List<MockQuestionDraft>
            {
                new("项目经历", "请介绍一个与你申请岗位最相关的项目，以及你在其中承担的具体工作。"),
                new("问题解决", "请讲述一个你遇到的困难问题，以及你是如何解决它的。"),
                new("团队协作", "请分享一次你处理团队分歧或沟通冲突的经历。"),
                new("岗位理解", $"如果你入职成为 {role}，前九十天会优先完成哪些事情？"),
                new("自我反思", "你目前正在主动改善的一项职业弱点是什么？"),
                new("影响力", "请讲述一次你在没有正式职权的情况下推动他人达成目标的经历。"),
                new("优先级", "当多个紧急任务同时出现时，你如何判断优先级并保证交付质量？"),
                new("学习能力", $"请分享一次你快速学习新知识并将它应用到 {role} 相关工作中的经历。"),
                new("职业动机", "你为什么想离开目前的岗位，以及你希望下一份工作带来什么？")
            }.Take(_questionCount).Select(NormalizeQuestionDraft).ToList();
        }
        return new List<MockQuestionDraft>
        {
            new("Experience", "Tell me about the most relevant project you have completed."),
            new("Problem Solving", "Describe a difficult problem you faced and how you solved it."),
            new("Collaboration", "Tell me about a time you handled disagreement in a team."),
            new("Role Specific", $"What would be your priorities in your first 90 days as a {role}?"),
            new("Reflection", "What is one professional weakness you are actively improving?"),
            new("Influence", "Tell me about a time you influenced others without formal authority."),
            new("Prioritization", "How do you prioritize when several urgent tasks arrive at the same time?"),
            new("Learning", $"Describe a time you quickly learned something new and applied it to work relevant to {role}."),
            new("Motivation", "Why are you considering leaving your current role, and what are you looking for next?")
        }.Take(_questionCount).Select(NormalizeQuestionDraft).ToList();
    }

    private string RoleValue => string.IsNullOrWhiteSpace(RoleBox.Text)
        ? (LocalizationManager.Instance.IsChinese ? "通用面试" : "General Interview")
        : RoleBox.Text.Trim();

    private AIConfig CurrentAIConfig()
    {
        if (!Enum.TryParse<AIProvider>(_store.Data.Preferences.Provider, true, out var provider)) provider = AIProvider.DeepSeek;
        var settings = _store.GetProviderSettings(provider);
        var key = AppServices.Current.Credentials.Read(provider.ToString().ToLowerInvariant());
        return new AIConfig(provider, settings.ApiUrl, key, settings.Model);
    }

    private string OutputLanguage()
    {
        var language = _config.Language.Equals("followApp", StringComparison.OrdinalIgnoreCase) ? _store.Data.Preferences.Language : _config.Language;
        return language.StartsWith("zh", StringComparison.OrdinalIgnoreCase) ? "Simplified Chinese" : "English";
    }

    private string SpeechLanguageCode() => OutputLanguage() == "Simplified Chinese" ? "zh-Hans" : "en";

    private static string ExtractJson(string raw)
    {
        var first = raw.IndexOf('{');
        var last = raw.LastIndexOf('}');
        return first >= 0 && last > first ? raw[first..(last + 1)] : raw.Trim();
    }

    private static string BulletList(IEnumerable<string>? values) => string.Join("\n", (values ?? []).Where(value => !string.IsNullOrWhiteSpace(value)).Select(value => $"• {value.Trim()}"));

    private void SetVisiblePanel(UIElement panel)
    {
        foreach (var item in new UIElement[] { PreparationPanel, LoadingPanel, InterviewPanel, EvaluatingPanel, ResultsPanel, ErrorPanel }) item.Visibility = ReferenceEquals(item, panel) ? Visibility.Visible : Visibility.Collapsed;
        PageScroller.ScrollToTop();
    }

    private void AnswerBox_TextChanged(object sender, System.Windows.Controls.TextChangedEventArgs e)
    {
        SubmitAnswerButton.IsEnabled = AnswerBox.Text.Trim().Length > 0;
        if (TranscriptText is not null) RefreshTranscript();
    }

    private void VoiceMode_Click(object sender, RoutedEventArgs e)
    {
        VoiceAnswerPanel.Visibility = Visibility.Visible;
        AnswerBox.Visibility = Visibility.Collapsed;
        VoiceModeButton.Style = (Style)FindResource("PrimaryButtonStyle");
        TextModeButton.Style = (Style)FindResource("SecondaryButtonStyle");
    }

    private void TextMode_Click(object sender, RoutedEventArgs e)
    {
        StopRecording();
        VoiceAnswerPanel.Visibility = Visibility.Collapsed;
        AnswerBox.Visibility = Visibility.Visible;
        VoiceModeButton.Style = (Style)FindResource("SecondaryButtonStyle");
        TextModeButton.Style = (Style)FindResource("PrimaryButtonStyle");
        AnswerBox.Focus();
    }

    private void StartAnother_Click(object sender, RoutedEventArgs e)
    {
        _session = null;
        _terminatedEarly = false;
        _questions = [];
        _currentIndex = 0;
        AnswerBox.Clear();
        SetVisiblePanel(PreparationPanel);
    }

    private void ClearAnswer_Click(object sender, RoutedEventArgs e) => AnswerBox.Clear();
    private void ReplayQuestion_Click(object sender, RoutedEventArgs e) => SpeakCurrentQuestion();
    private async void RetryButton_Click(object sender, RoutedEventArgs e) => await StartInterviewAsync();
    private void CloseButton_Click(object sender, RoutedEventArgs e) => CloseRequested?.Invoke();
    private void TitleBar_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (e.LeftButton == MouseButtonState.Pressed) Window.GetWindow(this)?.DragMove();
    }

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true,
        AllowTrailingCommas = true,
        ReadCommentHandling = JsonCommentHandling.Skip,
        NumberHandling = System.Text.Json.Serialization.JsonNumberHandling.AllowReadingFromString
    };
    private sealed class MockQuestionDraft
    {
        public MockQuestionDraft() { }
        public MockQuestionDraft(string category, string question, int followUpDepth = 0)
        {
            Category = category;
            Question = question;
            FollowUpDepth = followUpDepth;
        }
        public string Category { get; set; } = "";
        public string Question { get; set; } = "";
        public int FollowUpDepth { get; set; }
    }
    private sealed record MockAnswerAssessment(int Score, bool ShouldFollowUp, string Category, string Question);
    private sealed class PreparationChoice(Guid id, string title, string subtitle, bool isSelected)
    {
        public Guid Id { get; } = id;
        public string Title { get; } = title;
        public string Subtitle { get; } = subtitle;
        public bool IsSelected { get; set; } = isSelected;
    }
    private sealed record ProgressItem(string Icon, string Title, string Foreground, string Background);
    private enum MockQuestionSource { AI, QuestionBank, Mixed }

    /// <summary>Row model for the "Question Review Details" list.</summary>
    public sealed class ReviewItem(int number, ConversationTurnModel turn)
    {
        public int Number { get; } = number;
        public string Category { get; } = turn.Category;
        public string Question { get; } = turn.Question;
        public string Answer { get; } = turn.Answer;
        public string Feedback { get; } = turn.Feedback;
        public string SuggestedAnswer { get; } = turn.SuggestedAnswer;
        public string ScoreText { get; } = $"{turn.Score} {LocalizationManager.Text("Score")}";
        public Visibility CategoryVisibility => string.IsNullOrWhiteSpace(Category) ? Visibility.Collapsed : Visibility.Visible;
        public Visibility ScoreVisibility { get; } = turn.Score > 0 ? Visibility.Visible : Visibility.Collapsed;
        public Visibility FeedbackVisibility => string.IsNullOrWhiteSpace(Feedback) ? Visibility.Collapsed : Visibility.Visible;
        public Visibility SuggestedVisibility => string.IsNullOrWhiteSpace(SuggestedAnswer) ? Visibility.Collapsed : Visibility.Visible;
    }
    private sealed record MockQuestionEnvelope(List<MockQuestionDraft>? Questions);
    private sealed record MockEvaluation(int OverallScore, string? Summary, List<string>? Strengths, List<string>? Improvements, List<MockQuestionEvaluation>? Questions);
    private sealed record MockQuestionEvaluation(int Index, int Score, string? Feedback, string? SuggestedAnswer);
}
