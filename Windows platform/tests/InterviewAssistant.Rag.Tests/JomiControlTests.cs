using InterviewAssistant.Services.Jomi;

namespace InterviewAssistant.Rag.Tests;

/// <summary>Phase 4: online/offline mode, settings by chat, pasted text for a knowledge base, interview advice.</summary>
public sealed class JomiControlTests
{
    private static readonly JomiBundle Bundle = JomiTests.SharedJomiBundle;
    private static readonly JomiAgent Agent = new(Bundle);

    private static JomiContext Context(bool chinese = true, bool online = true, bool configured = true, string capture = "on",
        string dock = "off", string theme = "dark", string platform = "windows") => new()
    {
        Chinese = chinese, HasAI = online && configured, AIConfigured = configured, Platform = platform,
        Settings = new Dictionary<string, string>
        {
            ["jomi"] = online && configured ? "online" : "offline", ["capture"] = capture, ["dock"] = dock,
            ["theme"] = theme, ["language"] = chinese ? "zh" : "en",
        },
    };

    [Theory]
    [InlineData("共享屏幕的时候会被看到吗？", "capture", null)]
    [InlineData("共享屏幕时帮我隐藏提示板", "capture", "on")]
    [InlineData("我希望共享屏幕的时候面试官看不到提示板", "capture", "on")]
    [InlineData("帮我取消隐藏提示板", "capture", "off")]
    [InlineData("共享屏幕的时候让对方看到提示板", "capture", "off")]
    [InlineData("Can the interviewer see the prompt board when I share my screen?", "capture", null)]
    [InlineData("please hide the prompt board from screen sharing", "capture", "on")]
    [InlineData("面试的时候帮我隐藏任务栏图标", "dock", "on")]
    [InlineData("面试时不要隐藏程序坞", "dock", "off")]
    [InlineData("hide the Dock icon during interviews", "dock", "on")]
    [InlineData("切换成深色模式", "theme", "dark")]
    [InlineData("帮我换成浅色主题", "theme", "light")]
    [InlineData("switch to light mode", "theme", "light")]
    [InlineData("界面切换成英文", "language", "en")]
    [InlineData("switch to chinese", "language", "zh")]
    [InlineData("切换到离线模式", "jomi", "offline")]
    [InlineData("切到在线模式", "jomi", "online")]
    [InlineData("帮我切换成AI模式", "jomi", "online")]
    [InlineData("现在是离线模式吗", "jomi", null)]
    public void Setting_requests_route_with_the_wanted_value(string text, string setting, string? value)
    {
        var intent = Bundle.Intents.Route(text, hasUnreadError: false);
        Assert.Equal(setting, intent.Setting);
        Assert.Equal(value, intent.Value);
    }

    [Theory]
    [InlineData("怎么打开屏幕录制权限")]
    [InlineData("截图没反应怎么办")]
    [InlineData("怎么配置 AI 模型？")]
    [InlineData("怎么导入简历？")]
    public void Help_questions_are_not_settings(string text)
    {
        Assert.Null(Bundle.Intents.Route(text, hasUnreadError: false).Setting);
    }

    [Fact]
    public void A_question_reports_the_state_and_offers_the_other_value()
    {
        var reply = Agent.Respond("共享屏幕的时候提示板会被看到吗", Context(capture: "on"));
        Assert.Contains("**隐藏**", reply.Text);
        Assert.Contains(Agent.T("setting.note.capture.on", true), reply.Text);
        Assert.Equal([JomiAgent.SettingAction("capture", "off")], reply.Actions);
        Assert.Equal("改成「不隐藏」", Agent.ActionLabel(reply.Actions[0], true));
    }

    [Fact]
    public void A_change_needs_a_click_and_the_same_value_needs_none()
    {
        var change = Agent.Respond("共享屏幕时帮我隐藏提示板", Context(capture: "off"));
        Assert.Equal([JomiAgent.SettingAction("capture", "on")], change.Actions);
        Assert.Null(change.Card);
        var same = Agent.Respond("我已经开启提示板隐藏了，共享屏幕时帮我隐藏提示板", Context(capture: "on"));
        Assert.Contains("已经是", same.Text);
        Assert.Empty(same.Actions);
    }

    [Fact]
    public void Dock_wording_follows_the_platform()
    {
        Assert.Contains("任务栏", Agent.Respond("面试时隐藏任务栏图标", Context()).Text);
        Assert.Contains("程序坞", Agent.Respond("面试时隐藏程序坞图标", Context(platform: "macos")).Text);
        var done = Agent.SettingApplied("dock", "on", Context(platform: "macos"));
        Assert.Contains("程序坞", done.Text);
        Assert.Equal(JomiMoods.Success, done.Mood);
    }

    [Fact]
    public void Going_online_needs_a_configured_model()
    {
        var reply = Agent.Respond("切到在线模式", Context(online: false, configured: false));
        Assert.Equal(Agent.T("mode.needsAPI", true), reply.Text);
        Assert.Equal(["open_settings:api"], reply.Actions);
        var offline = Agent.Respond("切到在线模式", Context(online: false, configured: true));
        Assert.Equal([JomiAgent.SettingAction("jomi", "online")], offline.Actions);
    }

    [Fact]
    public void Online_only_requests_offer_to_go_online_when_a_model_is_set_up()
    {
        var reply = Agent.Respond("我后天有个面试，字节跳动后端开发", Context(online: false, configured: true));
        Assert.Equal(Agent.T("needsAI.offline", true), reply.Text);
        Assert.Equal([JomiAgent.SettingAction("jomi", "online"), "open_page:schedule"], reply.Actions);
    }

    [Fact]
    public void Unsupported_settings_fall_back_to_help()
    {
        var context = new JomiContext { Chinese = true };
        Assert.DoesNotContain(Agent.Respond("切换成深色模式", context).Actions, action => action.StartsWith(JomiAgent.SettingActionPrefix));
    }

    [Fact]
    public void Setting_actions_parse_and_validate()
    {
        Assert.Equal(("capture", "on"), JomiAgent.ParseSettingAction("set_setting:capture:on"));
        Assert.Null(JomiAgent.ParseSettingAction("open_page:schedule"));
        Assert.Null(JomiAgent.ParseSettingAction("set_setting:capture"));
        Assert.True(Agent.IsValidSetting("theme", "light"));
        Assert.False(Agent.IsValidSetting("theme", "pink"));
        Assert.False(Agent.IsValidSetting("apiKey", "x"));
    }

    [Theory]
    [InlineData("我后天有个面试，公司是字节跳动", "ai_add_interview")]
    [InlineData("这场面试我该准备什么？", "ai_coach")]
    [InlineData("加到 Java 知识库：\nHashMap 的原理是什么？", "kb_add_text")]
    [InlineData("怎么把文件加到知识库", "help")]
    [InlineData("add this to my Java knowledge base: what is a HashMap?", "kb_add_text")]
    public void New_requests_route(string text, string expected)
    {
        Assert.Equal(expected, Bundle.Intents.Route(text, hasUnreadError: false).Id);
    }

    [Fact]
    public void Pasted_text_splits_into_request_and_content()
    {
        Assert.Equal(("加到 Java 知识库", "Q: HashMap 的原理？\nA: 数组加链表"), JomiPhase3.SplitKnowledgeText("加到 Java 知识库：Q: HashMap 的原理？\nA: 数组加链表"));
        Assert.Equal(("帮我存到项目知识库", "项目介绍\n这是一个面试助手"), JomiPhase3.SplitKnowledgeText("帮我存到项目知识库\n项目介绍\n这是一个面试助手"));
        Assert.Equal("https://github.com/a/b", JomiPhase3.SplitKnowledgeText("帮我把 https://github.com/a/b 加到项目知识库").Content);
        Assert.Equal("https://example.com/x", JomiPhase3.SplitKnowledgeText("加到知识库 https://example.com/x").Content);
        Assert.False(JomiPhase3.HasKnowledgeContent(JomiPhase3.SplitKnowledgeText("帮我加到知识库").Content));
        Assert.False(JomiPhase3.HasKnowledgeContent(JomiPhase3.SplitKnowledgeText("add this to my knowledge base").Content));
    }

    [Fact]
    public void Knowledge_base_names_match_existing_then_new()
    {
        JomiKnowledgeSummary[] bases = [new("1", "Java", ""), new("2", "Java 后端", ""), new("3", "Projects", "")];
        Assert.Equal(new JomiKnowledgeTarget("2", null), JomiPhase3.MatchKnowledgeBase("加到 Java 后端知识库", bases));
        Assert.Equal(new JomiKnowledgeTarget("3", null), JomiPhase3.MatchKnowledgeBase("add to my projects knowledge base", bases));
        Assert.Equal(new JomiKnowledgeTarget(null, "字节面试"), JomiPhase3.MatchKnowledgeBase("帮我存到「字节面试」知识库", bases));
        Assert.Equal(new JomiKnowledgeTarget(null, "Go"), JomiPhase3.MatchKnowledgeBase("add this to my Go knowledge base", bases));
        Assert.Null(JomiPhase3.MatchKnowledgeBase("加到我的知识库", bases));
        Assert.Null(JomiPhase3.MatchKnowledgeBase("加到知识库", bases));
        Assert.Equal(new JomiKnowledgeTarget(null, ""), JomiPhase3.MatchKnowledgeBase("新建一个知识库放这些", bases));
    }

    [Fact]
    public void Entry_titles_are_short()
    {
        Assert.Equal("HashMap 的原理", JomiPhase3.KnowledgeEntryTitle("## HashMap 的原理\n数组加链表"));
        Assert.Equal("github.com/a/b", JomiPhase3.KnowledgeEntryTitle("https://github.com/a/b"));
        Assert.EndsWith("…", JomiPhase3.KnowledgeEntryTitle(new string('长', 60)));
    }

    [Fact]
    public void Coach_prompt_carries_names_and_skills_but_no_entry_contents()
    {
        var prompt = JomiPhase3.CoachUserPrompt(new JomiCoachInput("该准备什么", "字节跳动", "后端开发", "一面", new string('J', 9000), "",
            [new JomiCoachKnowledge("Java", "后端面试题", ["Java", "Redis"])]));
        Assert.Contains("字节跳动", prompt);
        Assert.Contains("Redis", prompt);
        Assert.DoesNotContain(new string('J', 6001), prompt);
        Assert.Contains("Simplified Chinese", JomiPhase3.CoachSystemPrompt(true));
        Assert.Contains("never invent", JomiPhase3.CoachSystemPrompt(false));
    }
}
