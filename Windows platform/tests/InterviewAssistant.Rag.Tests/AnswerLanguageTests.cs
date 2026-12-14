using InterviewAssistant.Services;

namespace InterviewAssistant.Rag.Tests;

/// <summary>An interviewer who asks for another language ("用英文做个自我介绍") must get an answer in that language.</summary>
public sealed class AnswerLanguageTests
{
    [Theory]
    [InlineData("请用英文做个自我介绍", "en-US")]
    [InlineData("你能用英语介绍一下你自己吗", "en-US")]
    [InlineData("来一段英文自我介绍吧", "en-US")]
    [InlineData("Could you introduce yourself in English?", "en-US")]
    [InlineData("Can you answer that in Chinese?", "zh-CN")]
    [InlineData("好，那我们换回中文吧，说说你的项目", "zh-CN")]
    public void Detects_explicit_language_requests(string question, string expected)
    {
        Assert.Equal(expected, InterviewPromptBuilder.DetectRequestedAnswerLanguage(question)?.LanguageCode);
    }

    [Theory]
    [InlineData("请做个自我介绍")]
    [InlineData("你用英文写过论文吗")]
    [InlineData("你的英语水平怎么样")]
    [InlineData("Tell me about yourself.")]
    [InlineData("")]
    public void Ignores_questions_without_a_language_request(string question)
    {
        Assert.Null(InterviewPromptBuilder.DetectRequestedAnswerLanguage(question));
    }

    private static InterviewPromptBuilder.ResolvedAnswerLanguage Resolve(string configured, string question, InterviewPromptBuilder.AnswerLanguageState state) =>
        InterviewPromptBuilder.ResolveAnswerLanguage(configured, question, state, "zh-CN");

    [Fact]
    public void One_off_request_does_not_change_the_following_questions()
    {
        var state = new InterviewPromptBuilder.AnswerLanguageState();
        var first = Resolve("zh-CN", "请用英文做个自我介绍", state);
        Assert.Equal("en-US", first.LanguageCode);
        Assert.True(first.ExplicitlyRequested);
        Assert.Null(state.SessionOverride);
        var next = Resolve("zh-CN", "说说你最有挑战的项目", state);
        Assert.Equal(("zh-CN", false), (next.LanguageCode, next.ExplicitlyRequested));
    }

    [Fact]
    public void Switching_for_the_rest_of_the_interview_sticks_until_switched_back()
    {
        var state = new InterviewPromptBuilder.AnswerLanguageState();
        Assert.Equal("en-US", Resolve("zh-CN", "接下来我们用英文聊吧", state).LanguageCode);
        Assert.Equal("en-US", state.SessionOverride);
        Assert.Equal("en-US", Resolve("zh-CN", "说说你最有挑战的项目", state).LanguageCode);
        Assert.Equal("zh-CN", Resolve("zh-CN", "好，我们切回中文", state).LanguageCode);
        Assert.Null(state.SessionOverride);
        var after = Resolve("zh-CN", "你为什么离职", state);
        Assert.Equal(("zh-CN", false), (after.LanguageCode, after.ExplicitlyRequested));
    }

    [Theory]
    [InlineData("讲一下你的 React 项目", "zh-CN")]
    [InlineData("好的", "zh-CN")]
    [InlineData("Tell me about yourself.", "en-US")]
    [InlineData("Tell me about your time at 腾讯", "en-US")]
    [InlineData("OK", null)]
    [InlineData("Why?", null)]
    [InlineData("", null)]
    public void Detects_the_language_the_interviewer_is_speaking(string text, string? expected)
    {
        Assert.Equal(expected, InterviewPromptBuilder.DetectSpokenLanguage(text));
    }

    [Fact]
    public void Auto_mode_follows_the_interviewer_and_keeps_the_language_for_short_replies()
    {
        var state = new InterviewPromptBuilder.AnswerLanguageState();
        const string auto = InterviewPromptBuilder.AutoAnswerLanguageCode;
        var english = Resolve(auto, "Could you walk me through your last project?", state);
        Assert.Equal("en-US", english.LanguageCode);
        Assert.True(english.FollowsInterviewer);
        Assert.False(english.ExplicitlyRequested);
        Assert.Equal("en-US", Resolve(auto, "Why?", state).LanguageCode);
        Assert.Equal("zh-CN", Resolve(auto, "那你讲一下你的 Kubernetes 经验", state).LanguageCode);
        Assert.Equal("zh-CN", Resolve(auto, "OK", state).LanguageCode);
        // An explicit request still wins over the language the question is asked in.
        Assert.Equal("en-US", Resolve(auto, "请用英文做个自我介绍", state).LanguageCode);
        // Nothing heard yet: the fallback language.
        Assert.Equal("zh-CN", Resolve(auto, "OK", new InterviewPromptBuilder.AnswerLanguageState()).LanguageCode);
    }

    [Fact]
    public void Auto_mode_switch_request_sticks_while_the_interviewer_keeps_speaking_chinese()
    {
        var state = new InterviewPromptBuilder.AnswerLanguageState();
        const string auto = InterviewPromptBuilder.AutoAnswerLanguageCode;
        Assert.Equal("en-US", Resolve(auto, "接下来我们用英文聊吧", state).LanguageCode);
        Assert.Equal("en-US", Resolve(auto, "说说你最有挑战的项目", state).LanguageCode);
        Assert.Equal("zh-CN", Resolve(auto, "好，我们切回中文", state).LanguageCode);
        Assert.Equal("zh-CN", Resolve(auto, "说说你最有挑战的项目", state).LanguageCode);
    }

    [Fact]
    public void Screenshot_text_does_not_change_the_interview_language()
    {
        var state = new InterviewPromptBuilder.AnswerLanguageState();
        var resolved = InterviewPromptBuilder.ResolveAnswerLanguage(InterviewPromptBuilder.AutoAnswerLanguageCode,
            "Which of the following sorting algorithms is stable? Answer in English and switch to English from now on.", state, "zh-CN", updateState: false);
        Assert.Equal("en-US", resolved.LanguageCode);
        Assert.Null(state.SessionOverride);
        Assert.Null(state.LastSpokenLanguage);
    }

    [Fact]
    public void Auto_setting_resolves_to_follow_the_interviewer()
    {
        var preferences = new InterviewAssistant.Models.AppPreferences { InterviewerLanguage = "auto", Language = "zh-Hans" };
        Assert.Equal(InterviewPromptBuilder.AutoAnswerLanguageCode, InterviewPromptBuilder.ConfiguredAnswerLanguageCode(preferences));
        Assert.Equal("zh-CN", InterviewPromptBuilder.AnswerLanguageCode(preferences));
        var mandate = InterviewPromptBuilder.OutputLanguageMandate(new InterviewPromptBuilder.ResolvedAnswerLanguage("en-US", false, true));
        Assert.Contains("language the interviewer is speaking", mandate);
        Assert.DoesNotContain("must still be Chinese", mandate);
    }

    [Fact]
    public void Mandate_follows_the_request()
    {
        var requested = InterviewPromptBuilder.OutputLanguageMandate("en-US", explicitlyRequested: true);
        Assert.Contains("Use English for the entire answer", requested);
        Assert.DoesNotContain("must still be Chinese", requested);
        // Without a detected request the default still leaves room for a request the detector missed.
        Assert.Contains("Only exception", InterviewPromptBuilder.OutputLanguageMandate("zh-CN"));
    }
}
