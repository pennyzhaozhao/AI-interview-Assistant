using System.Net;
using System.Net.Http;
using InterviewAssistant.Services.Jomi;

namespace InterviewAssistant.Rag.Tests;

public sealed class JomiTests
{
    private static readonly Lazy<JomiBundle> SharedBundle = new(() => JomiBundle.LoadFromDirectory(SharedDirectory()));
    private static JomiBundle Bundle => SharedBundle.Value;
    private static readonly JomiAgent Agent = new(Bundle);
    private static readonly DateTime Now = new(2026, 12, 13, 15, 0, 0);

    /// <summary>Every shared/ folder above the test output: "Windows platform/shared" (copy) first, then the repository's.</summary>
    private static List<string> SharedDirectories()
    {
        var found = new List<string>();
        for (var directory = new DirectoryInfo(AppContext.BaseDirectory); directory is not null; directory = directory.Parent)
        {
            var candidate = Path.Combine(directory.FullName, "shared");
            if (File.Exists(Path.Combine(candidate, "jomi", "strings.json"))) found.Add(candidate);
        }
        return found;
    }

    /// <summary>The repository's shared/ (source of truth) when present, else the Windows copy.</summary>
    private static string SharedDirectory() =>
        SharedDirectories().LastOrDefault() ?? throw new DirectoryNotFoundException("shared/jomi not found above the test output folder.");

    [Fact]
    public void Windows_copy_of_shared_matches_the_repository()
    {
        var directories = SharedDirectories();
        if (directories.Count < 2) return;   // only one copy available (e.g. "Windows platform" built alone)
        static Dictionary<string, string> Files(string root) => new[] { Path.Combine("help", "zh"), Path.Combine("help", "en"), "jomi" }
            .SelectMany(folder => Directory.EnumerateFiles(Path.Combine(root, folder))
                .Where(file => file.EndsWith(".md", StringComparison.Ordinal) && !folder.Equals("jomi", StringComparison.Ordinal) || file.EndsWith(".json", StringComparison.Ordinal)))
            .ToDictionary(file => Path.GetRelativePath(root, file), file => File.ReadAllText(file).Replace("\r\n", "\n"));
        var copy = Files(directories[0]);
        var source = Files(directories[^1]);
        Assert.True(copy.Count == source.Count && source.All(pair => copy.TryGetValue(pair.Key, out var text) && text == pair.Value),
            "'Windows platform/shared' differs from the repository's shared/. Refresh it (see Windows platform/shared/README.md).");
    }

    internal static JomiBundle SharedJomiBundle => Bundle;

    private static JomiContext Context(bool chinese = true, string? error = null, JomiInterviewInfo? linked = null, IReadOnlyList<JomiInterviewInfo>? upcoming = null,
        IReadOnlyList<JomiFeedbackInfo>? feedback = null) => new()
    {
        Chinese = chinese, UnreadErrorCode = error, Linked = linked, Upcoming = upcoming ?? [], Feedback = feedback ?? [], Now = Now,
    };

    [Fact]
    public void Help_articles_parse_and_match_across_languages()
    {
        Assert.Equal(16, Bundle.HelpZh.Count);
        Assert.Equal(Bundle.HelpZh.Select(item => item.Id), Bundle.HelpEn.Select(item => item.Id));
        foreach (var article in Bundle.HelpZh.Concat(Bundle.HelpEn))
        {
            Assert.InRange(article.Questions.Count, 5, 10);
            Assert.NotEmpty(article.Keywords);
            Assert.NotEmpty(article.Actions);
            Assert.False(string.IsNullOrWhiteSpace(article.Body));
        }
        var zh = Bundle.HelpZh.ToDictionary(item => item.Id);
        foreach (var article in Bundle.HelpEn) Assert.Equal(zh[article.Id].Actions, article.Actions);
    }

    [Fact]
    public void Every_string_action_and_error_is_defined_in_both_languages()
    {
        Assert.Equal(Bundle.Strings.Keys(true).Order(), Bundle.Strings.Keys(false).Order());
        var actions = Bundle.HelpZh.SelectMany(item => item.Actions)
            .Concat(Bundle.Errors.Codes.SelectMany(code => Bundle.Errors.Get(code)!.Actions.Select(action => action == "feedback_draft" ? "feedback_report" : action)))
            .Append("open_settings:feedback").Append("open_page:schedule").Distinct();
        foreach (var action in actions)
        {
            Assert.NotEqual("action." + action, Agent.ActionLabel(action, true));
            Assert.NotEqual("action." + action, Agent.ActionLabel(action, false));
        }
        foreach (var code in new[] { "ai.401", "ai.429", "ai.timeout", "ai.server", "mic.denied", "screen.denied", "kb.parse", "calendar.denied" })
        {
            var entry = Bundle.Errors.Get(code);
            Assert.NotNull(entry);
            Assert.NotEmpty(entry!.Steps(true));
            Assert.Equal(entry.Steps(true).Count, entry.Steps(false).Count);
            Assert.NotNull(Agent.Help(true).Find(entry.HelpId!));
        }
    }

    [Theory]
    // Phrasings that are not copied from the articles' question lists.
    [InlineData("api key 应该填在什么地方", "ai-model")]
    [InlineData("我想换一个模型", "ai-model")]
    [InlineData("DeepSeek 怎么接入", "ai-model")]
    [InlineData("本地模型怎么弄", "ollama")]
    [InlineData("ollama 连接不上", "ollama")]
    [InlineData("简历上传在哪", "resume")]
    [InlineData("pdf 导入以后没有文字", "import-files")]
    [InlineData("怎么导入 github 项目", "import-files")]
    [InlineData("怎么新建一个知识库", "knowledge-base")]
    [InlineData("怎么新增一场面试", "schedule")]
    [InlineData("面试能同步到日历吗", "schedule")]
    [InlineData("麦克风权限怎么开", "microphone")]
    [InlineData("截图快捷键按了没用", "screen-recording")]
    [InlineData("听不到面试官说话", "system-audio")]
    [InlineData("腾讯会议的声音识别不到", "system-audio")]
    [InlineData("豆包语音怎么配置", "speech-recognition")]
    [InlineData("快捷键冲突了怎么改", "shortcuts")]
    [InlineData("屏幕共享的时候别人能看到提示板吗", "prompter")]
    [InlineData("模拟面试的评估报告能导出吗", "mock-interview")]
    [InlineData("我的数据保存在哪", "privacy")]
    [InlineData("追踪码在哪里看", "feedback")]
    [InlineData("怎么升级到新版本", "updates")]
    public void Chinese_questions_find_the_right_article(string question, string expected)
    {
        var top = Agent.Help(true).Rank(question)[0];
        Assert.Equal(expected, top.Article.Id);
        var result = Agent.Help(true).Search(question);
        Assert.True(result.Answer?.Id == expected || result.Suggestions.Any(item => item.Id == expected), question);
    }

    [Theory]
    [InlineData("where do I put my api key", "ai-model")]
    [InlineData("switch to a different model", "ai-model")]
    [InlineData("use ollama locally", "ollama")]
    [InlineData("upload my CV", "resume")]
    [InlineData("the pdf I imported has no text", "import-files")]
    [InlineData("create a new knowledge base", "knowledge-base")]
    [InlineData("add an interview to my schedule", "schedule")]
    [InlineData("export ics calendar file", "schedule")]
    [InlineData("microphone permission", "microphone")]
    [InlineData("screenshot shortcut not working", "screen-recording")]
    [InlineData("zoom audio is not recognized", "system-audio")]
    [InlineData("configure doubao speech", "speech-recognition")]
    [InlineData("change a keyboard shortcut", "shortcuts")]
    [InlineData("hide the prompter when sharing my screen", "prompter")]
    [InlineData("practice with a mock interview", "mock-interview")]
    [InlineData("where is my data stored", "privacy")]
    [InlineData("check my tracking code", "feedback")]
    [InlineData("check for updates", "updates")]
    public void English_questions_find_the_right_article(string question, string expected)
    {
        Assert.Equal(expected, Agent.Help(false).Rank(question)[0].Article.Id);
    }

    [Theory]
    [InlineData("怎么配置 API", true)]
    [InlineData("怎么导入简历", true)]
    [InlineData("How do I set up the AI model", false)]
    [InlineData("How do I import my resume", false)]
    public void Listed_questions_are_answered_directly(string question, bool chinese)
    {
        Assert.NotNull(Agent.Help(chinese).Search(question).Answer);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void Listed_questions_mostly_get_a_direct_answer(bool chinese)
    {
        var retriever = Agent.Help(chinese);
        var questions = retriever.Articles.SelectMany(article => article.Questions.Select(question => (article.Id, question))).ToList();
        var wrong = questions.Where(item => retriever.Rank(item.question)[0].Article.Id != item.Id).Select(item => item.question).ToList();
        var direct = questions.Count(item => retriever.Search(item.question).Answer?.Id == item.Id);
        Assert.True(wrong.Count == 0, "Ranked wrong: " + string.Join(" | ", wrong));
        Assert.True(direct >= questions.Count * 0.9, $"Direct answers {direct}/{questions.Count}: " +
            string.Join(" | ", questions.Where(item => retriever.Search(item.question).Answer?.Id != item.Id).Select(item => item.question)));
    }

    [Theory]
    [InlineData("今天天气怎么样")]
    [InlineData("给我讲个笑话")]
    [InlineData("asdfgh")]
    public void Unrelated_questions_are_not_answered(string question)
    {
        var reply = Agent.Respond(question, Context());
        Assert.Null(reply.Source);
        Assert.Contains("feedback_draft", reply.Actions);
        Assert.Equal(question, reply.FeedbackPrefill);
    }

    [Theory]
    [InlineData("你好", "greeting")]
    [InlineData("谢谢！", "thanks")]
    [InlineData("我要反馈一个问题：截图时应用卡住了", "feedback")]
    [InlineData("I have a suggestion: dark mode for the prompter", "feedback")]
    [InlineData("怎么反馈问题", "help")]
    [InlineData("how do I report a bug", "help")]
    [InlineData("我的反馈进度怎么样了", "feedback_status")]
    [InlineData("A1B2C3D4E5 处理了吗", "feedback_status")]
    [InlineData("接下来有什么面试", "schedule_list")]
    [InlineData("帮我准备这场面试", "prepare")]
    [InlineData("帮我整理资料", "ai_import")]
    [InlineData("this debug panel", "help")]
    public void Intents_route_before_help(string text, string expected)
    {
        Assert.Equal(expected, Bundle.Intents.Route(text, hasUnreadError: false).Id);
    }

    [Fact]
    public void Error_intent_needs_an_unread_error()
    {
        Assert.Equal("help", Bundle.Intents.Route("刚才出了什么问题", hasUnreadError: false).Id);
        Assert.Equal("error_explain", Bundle.Intents.Route("刚才出了什么问题", hasUnreadError: true).Id);
    }

    [Fact]
    public void Error_explanation_has_steps_actions_and_report_prefill()
    {
        var reply = Agent.ExplainError("ai.401", "AI request failed (401)", Context());
        Assert.Contains("API Key", reply.Text);
        Assert.Contains("1. ", reply.Text);
        Assert.Equal(["open_settings:api", "feedback_report"], reply.Actions);
        Assert.Contains("ai.401", reply.FeedbackPrefill);
        Assert.Equal(JomiMoods.Oops, reply.Mood);

        var welcome = Agent.Welcome(Context(error: "mic.denied"));
        Assert.Contains("open_system:microphone", welcome.Actions);
    }

    [Fact]
    public void Ai_failures_map_to_catalog_codes()
    {
        Assert.Equal("ai.401", JomiErrorCatalog.CodeForAIException(new HttpRequestException("x", null, HttpStatusCode.Unauthorized), false));
        Assert.Equal("ai.429", JomiErrorCatalog.CodeForAIException(new HttpRequestException("AI request failed (429): slow down"), false));
        Assert.Equal("ai.server", JomiErrorCatalog.CodeForAIException(new HttpRequestException("HTTP 503"), false));
        Assert.Equal("ai.timeout", JomiErrorCatalog.CodeForAIException(new TaskCanceledException(), false));
        Assert.Null(JomiErrorCatalog.CodeForAIException(new TaskCanceledException(), true));
        Assert.Null(JomiErrorCatalog.CodeForAIException(new InvalidOperationException("Choose an AI model first."), false));
        Assert.Null(JomiErrorCatalog.CodeForAIException(new HttpRequestException("x", null, HttpStatusCode.BadRequest), false));
    }

    [Fact]
    public void Feedback_draft_is_a_card_and_keeps_the_users_words()
    {
        var reply = Agent.Respond("我要反馈：截图之后提示板消失了", Context());
        Assert.NotNull(reply.Card);
        Assert.Equal(JomiCardKinds.Feedback, reply.Card!.Kind);
        Assert.Equal(JomiCardStates.Draft, reply.Card.State);
        Assert.True(reply.Card.IncludeLogs);
        Assert.Equal("我要反馈：截图之后提示板消失了", reply.Card.Issue);

        Assert.Equal("", Agent.Respond("我想反馈问题", Context()).Card!.Issue);
        Assert.Contains("ai.429", Agent.Respond("我想反馈问题", Context(error: "ai.429")).Card!.Issue);
    }

    [Fact]
    public void Feedback_status_lists_local_records()
    {
        var records = new[] { new JomiFeedbackInfo("A1B2C3D4E5", "review", "截图失败", DateTimeOffset.Now) };
        Assert.Contains("处理中", Agent.Respond("我的反馈进度", Context(feedback: records)).Text);
        Assert.Contains("A1B2C3D4E5", Agent.Respond("a1b2c3d4e5 怎么样了", Context(feedback: records)).Text);
        Assert.Contains("FFFFFFFFFF", Agent.Respond("FFFFFFFFFF 呢", Context(feedback: records)).Text);
        Assert.Equal(Agent.T("feedback.status.none", true), Agent.Respond("反馈进度", Context()).Text);
    }

    [Fact]
    public void Schedule_and_prepare_use_the_linked_interview()
    {
        var baidu = new JomiInterviewInfo("1", "百度 · 产品经理 · 二面", Now.AddDays(2).Date.AddHours(14));
        var tomorrow = new JomiInterviewInfo("2", "腾讯 · 后端 · 一面", Now.AddDays(1).Date.AddHours(9).AddMinutes(30));

        var welcome = Agent.Welcome(Context(linked: baidu, upcoming: [tomorrow, baidu]));
        Assert.Contains("2 天后", welcome.Text);
        Assert.Contains("百度 · 产品经理 · 二面", welcome.Text);

        var list = Agent.Respond("接下来有什么面试", Context(upcoming: [baidu, tomorrow]));
        Assert.True(list.Text.IndexOf("腾讯", StringComparison.Ordinal) < list.Text.IndexOf("百度", StringComparison.Ordinal));
        Assert.Contains("明天 09:30", list.Text);

        Assert.Null(Agent.Respond("帮我准备", Context()).Card);
        var prepare = Agent.Respond("帮我准备", Context(linked: baidu));
        Assert.Equal(JomiCardKinds.Prepare, prepare.Card!.Kind);
        Assert.Equal("1", prepare.Card.InterviewId);
    }

    [Fact]
    public void Ai_intents_explain_they_need_the_next_version_offline()
    {
        var reply = Agent.Respond("帮我整理资料", Context());
        Assert.Equal(Agent.T("needsAI", true), reply.Text);
        Assert.Equal(["open_settings:api", "open_page:knowledge"], reply.Actions);
    }

    [Fact]
    public void Semantic_suggestions_fill_in_only_above_the_floor()
    {
        // "zzz" shares no token with any article, so only the (fake) model can suggest Ollama.
        float[] Vector(string text) => text.Contains("Ollama", StringComparison.Ordinal) || text == "zzz" ? [1, 0] : [0, 1];
        var agent = new JomiAgent(Bundle, (texts, _) => texts.Select(Vector).ToArray());
        var result = agent.Help(true).Search("zzz");
        Assert.Null(result.Answer);
        Assert.Contains(result.Suggestions, item => item.Id == "ollama");
        var none = new JomiAgent(Bundle, (texts, _) => null).Help(true).Search("给我讲个笑话");
        Assert.Empty(none.Suggestions);
    }

    [Fact]
    public void Conversation_store_keeps_the_last_200_messages()
    {
        var path = Path.Combine(Path.GetTempPath(), "jomi-test-" + Guid.NewGuid().ToString("N"), "jomi-chat.json");
        try
        {
            var messages = Enumerable.Range(0, 230).Select(index => new JomiMessage { Text = index.ToString() }).ToList();
            messages[^1].Card = new JomiCard { State = JomiCardStates.Sending };
            JomiConversationStore.Save(path, messages);
            var loaded = JomiConversationStore.Load(path);
            Assert.Equal(200, loaded.Count);
            Assert.Equal("30", loaded[0].Text);
            Assert.Equal(JomiCardStates.Failed, loaded[^1].Card!.State);
        }
        finally
        {
            Directory.Delete(Path.GetDirectoryName(path)!, true);
        }
    }

    [Fact]
    public void Layout_snaps_to_edges_and_keeps_the_panel_inside()
    {
        var (right, ratio) = JomiLayout.Snap(700, 300, 1000, 700);
        Assert.True(right);
        var sprite = JomiLayout.Sprite(right, ratio, 1000, 700);
        Assert.Equal(1000 - 18 - 78, sprite.X);
        Assert.Equal(300, sprite.Y, 3);
        Assert.False(JomiLayout.Snap(100, 0, 1000, 700).Right);

        // Too tall to sit above the sprite: pushed down to stay inside the area.
        var compact = JomiLayout.Panel(sprite, expanded: false, 1000, 700);
        Assert.Equal(390, compact.Width);
        Assert.True(compact.Right <= sprite.X);
        Assert.Equal(16, compact.Y, 3);

        var low = JomiLayout.Sprite(true, 1, 1000, 900);
        Assert.Equal(low.Bottom, JomiLayout.Panel(low, expanded: false, 1000, 900).Bottom, 3);

        var expanded = JomiLayout.Panel(sprite, expanded: true, 1000, 700);
        Assert.Equal(700 - 32, expanded.Height);
        Assert.True(expanded.X >= 16 && expanded.Right <= sprite.X);

        var bottom = JomiLayout.Sprite(false, 1, 600, 400);
        var small = JomiLayout.Panel(bottom, expanded: false, 600, 400);
        Assert.True(small.Y >= 16 && small.Bottom <= 384 && small.X >= bottom.Right);
    }
}

public sealed class JomiPhase3Tests
{
    [Fact]
    public void Interview_parser_keeps_unknowns_empty_and_filters_ids()
    {
        var valid = Guid.NewGuid().ToString();
        var raw = $$"""
            ```json
            {"company":"Acme","role":"Engineer","round":"","startAt":"","mode":"remote","location":"","jobDescription":"Build APIs","websiteURL":"acme.example","recommendedKnowledgeBaseIDs":["{{valid}}","made-up"]}
            ```
            """;
        var draft = JomiPhase3.ParseInterview(raw, new HashSet<string> { valid });
        Assert.Equal("", draft.StartAt);
        Assert.Equal("", draft.Mode);
        Assert.Equal("", draft.WebsiteURL);
        Assert.Equal([valid], draft.RecommendedKnowledgeBaseIDs);
        Assert.False(draft.CanCreate);
    }

    [Fact]
    public void Interview_parser_accepts_only_explicit_offset_and_url()
    {
        const string raw = """{"company":"Acme","role":"Engineer","round":"Final","startAt":"2027-01-15T09:30:00+01:00","mode":"online","location":"https://meet.example/1","jobDescription":"JD","websiteURL":"https://www.acme.example/jobs","recommendedKnowledgeBaseIDs":[]}""";
        var draft = JomiPhase3.ParseInterview(raw, new HashSet<string>());
        Assert.True(draft.CanCreate);
        Assert.Equal("online", draft.Mode);
        Assert.Equal("https://www.acme.example/jobs", draft.WebsiteURL);
    }

    [Fact]
    public void File_prompt_omits_path_and_limits_excerpt()
    {
        var prompt = JomiPhase3.FilePrompt([new("1", "resume.pdf", new string('a', 2000), @"C:\secret\resume.pdf")]);
        Assert.DoesNotContain("secret", prompt);
        Assert.DoesNotContain(new string('a', 1501), prompt);
    }

    [Fact]
    public void Write_tools_require_confirmation_and_unknown_tools_fail()
    {
        Assert.True(JomiPhase3.RequiresConfirmation("create_interview"));
        Assert.True(JomiPhase3.RequiresConfirmation("import_files"));
        Assert.True(JomiPhase3.RequiresConfirmation("save_company_info"));
        Assert.False(JomiPhase3.RequiresConfirmation("fetch_company_info"));
        Assert.Throws<InvalidDataException>(() => JomiPhase3.ParseToolCall("{\"name\":\"delete_everything\",\"arguments\":{}}"));
    }
}
