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

    [Fact]
    public void One_off_request_does_not_change_the_following_questions()
    {
        string? sticky = null;
        var first = InterviewPromptBuilder.ResolveAnswerLanguage("zh-CN", "请用英文做个自我介绍", ref sticky);
        Assert.Equal(("en-US", true), first);
        Assert.Null(sticky);
        var next = InterviewPromptBuilder.ResolveAnswerLanguage("zh-CN", "说说你最有挑战的项目", ref sticky);
        Assert.Equal(("zh-CN", false), next);
    }

    [Fact]
    public void Switching_for_the_rest_of_the_interview_sticks_until_switched_back()
    {
        string? sticky = null;
        Assert.Equal("en-US", InterviewPromptBuilder.ResolveAnswerLanguage("zh-CN", "接下来我们用英文聊吧", ref sticky).LanguageCode);
        Assert.Equal("en-US", sticky);
        Assert.Equal(("en-US", true), InterviewPromptBuilder.ResolveAnswerLanguage("zh-CN", "说说你最有挑战的项目", ref sticky));
        Assert.Equal("zh-CN", InterviewPromptBuilder.ResolveAnswerLanguage("zh-CN", "好，我们切回中文", ref sticky).LanguageCode);
        Assert.Null(sticky);
        Assert.Equal(("zh-CN", false), InterviewPromptBuilder.ResolveAnswerLanguage("zh-CN", "你为什么离职", ref sticky));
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
