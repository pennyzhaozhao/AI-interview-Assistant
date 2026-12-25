import XCTest
@testable import InterviewAssistant

final class SpeechProtectionTests: XCTestCase {
    #if os(macOS)
    @MainActor
    func testTypedScreenshotChecks() async throws {
        let code = """
        ```python3
        class Solution:
            def isMatch(self, s: str, p: str) -> bool:
                m, n = len(s), len(p)
                dp = [[False]*(n+1) for _ in range(m+1)]
                dp[0][0] = True
                for i in range(m+1):
                    for j in range(1,n+1):
                        if p[j-1] == '*':
                            dp[i][j] = dp[i][j-2] or (i > 0 and p[j-2] in ('.',s[i-1]) and dp[i-1][j])
                        elif i and p[j-1] in ('.',s[i-1]):
                            dp[i][j] = dp[i-1][j-1]
                return dp[m][n]
        ```
        """
        let checks = #"""
        <checks>{"adapter":"import json\nfor _ in range(2): print(json.dumps(Solution().isMatch(*json.loads(_case_input))))","samples":[{"input":["aa","a"],"expected":false},{"input":["aa","a*"],"expected":true},{"input":["ab",".*"],"expected":true}],"edges":[{"args":["","a*"],"output":true},[["aab","c*a*b"],true],[["mississippi","mis*is*p*."],false]],"oracle":"import json,re\ncases=[]\nfor i in range(1,13):\n    s='a'*i+'b'\n    p=['a*b','a*c','.*b','a.b'][(_seed+i)%4]\n    cases.append([[s,p],bool(re.fullmatch(p,s))])\nprint(json.dumps(cases))"}</checks>
        """#
        for deep in [false,true] {
            var attempts = 0
            let result = try await CodeVerification.solve(question: "match", raw: "LeetCode", deep: deep, progress: { line in
                XCTAssertFalse(line.contains("<checks>"))
            }) { prompt in
                attempts += 1
                if attempts < (deep ? 6 : 2) { return code + #"<checks>{"adapter":"","samples":[{"input":0}]}</checks>"# }
                XCTAssertTrue(prompt.contains("Only return a corrected"))
                return checks
            }
            XCTAssertEqual(attempts, deep ? 6 : 2)
            XCTAssertTrue(result.contains(code))
            XCTAssertFalse(result.contains("<checks>"))
        }

        let wrong = code.replacingOccurrences(of: "return dp[m][n]", with: "return True")
        var sawDraft = false
        var generations = 0
        do {
            _ = try await CodeVerification.solve(question: "match", raw: "LeetCode", deep: false, progress: { line in
                if line.contains("return True") { sawDraft = true }
                XCTAssertFalse(line.contains("<checks>"))
            }) { _ in
                generations += 1
                return wrong + checks
            }
            XCTAssertTrue(false)
        } catch let failure as CodeVerification.Failure {
            XCTAssertEqual(generations, 6)
            XCTAssertTrue(sawDraft)
            XCTAssertTrue(failure.message.contains(wrong))
            XCTAssertTrue(failure.message.contains("expected false"))
            XCTAssertFalse(failure.message.contains("<checks>"))
        }
    }

    @MainActor
    func testCompiledScreenshotSandbox() async throws {
        let cases = [
            ["input":"2", "expected":"4"], ["input":"0", "expected":"0"], ["input":"-1", "expected":"-2"]
        ]
        let oracle = #"""
        #include <stdio.h>
        int main(void) {
            printf("[");
            for (int i=0; i<12; i++) {
                int x = 10 + _seed % 100 + i;
                printf("%s{\"input\":\"%d\",\"expected\":\"%d\"}", i?",":"", x, x+x);
            }
            puts("]");
            return 0;
        }
        """#
        for tag in ["c", "cpp"] {
            let c = tag == "c"
            let source = c
                ? "#include <stdio.h>\nint main(void){ int x; scanf(\"%d\",&x); printf(\"%d\",x*2); return 0; }"
                : "#include <bits/stdc++.h>\nclass Solution { public: int solve(int x){std::vector<int> v{x,x}; return std::accumulate(v.begin(),v.end(),0);} };"
            let plan: [String: Any] = [
                "samples": [cases[0]], "edges": Array(cases.dropFirst()), "oracle": oracle,
                "adapter": c ? "" : "int main(){int x;std::cin>>x;std::cout<<Solution().solve(x);}"
            ]
            let json = String(decoding: try JSONSerialization.data(withJSONObject: plan), as: UTF8.self)
            var attempts = 0
            var progress = [String]()
            let result = try await CodeVerification.solve(question: "double", raw: "sample input", deep: true,
                progress: { progress.append($0) }, generate: { prompt in
                    attempts += 1
                    if attempts == 2 { XCTAssertTrue(prompt.contains("clang:")) }
                    let code = c && attempts == 1 ? "int main( {" : source
                    let fence = String(repeating: "\u{60}", count: 3)
                    return "\(fence)\(tag)\n\(code)\n\(fence)\n<checks>\(json)</checks>"
                })
            XCTAssertEqual(attempts, c ? 2 : 1)
            XCTAssertTrue(result.contains("15 "))
            XCTAssertTrue(result.contains(source))
            XCTAssertFalse(result.contains("<checks>"))
            XCTAssertFalse(progress.isEmpty)
        }
    }

    @MainActor
    func testScreenshotSandbox() async throws {
        let root = try XCTUnwrap(Bundle.main.url(forResource: "verification", withExtension: nil))
        let cases = #"<checks>{"adapter":"","samples":[{"input":"2","expected":"4"}],"edges":[{"input":"0","expected":"0"},{"input":"1","expected":"2"}],"oracle":"import json;print(json.dumps([dict(input=str(i),expected=str(i*2)) for i in range(_seed+10,_seed+22)]))"}</checks>"#
        for (language, code, count) in [("python", "print(int(input())*2)", 15), ("javascript", "console.log(2*Number(_case_input))", 3), ("python", "print(0)", 0)] {
            let reply = "\u{60}\u{60}\u{60}\(language)\n\(code)\n\u{60}\u{60}\u{60}\n\(cases)"
            let result = try await CodeVerification.run(root: root, input: ["answer":reply, "required":true, "deep":count == 15]) { _, _ in }
            if count == 0 {
                XCTAssertNil(result["answer"])
                XCTAssertTrue((result["error"] as? String)?.contains("expected") == true)
            } else {
                XCTAssertEqual(result["passed"] as? Int, count, String(describing: result))
                XCTAssertFalse((result["answer"] as? String)?.contains("<checks>") ?? true)
            }
        }
    }
    #endif

    func testRoleDescriptionIsNotCandidateEvidence() {
        let prompt = KnowledgeContextBuilder.buildSystemPrompt(context: "Travel required", knowledge: .empty)
        XCTAssertTrue(prompt.contains("No candidate profile or retrieved materials"))
        XCTAssertTrue(prompt.contains("Do not turn requirements into personal claims"))
        var knowledge = KnowledgePromptContext.empty
        knowledge.coreProfile = "Designed a survey"
        let grounded = KnowledgeContextBuilder.buildSystemPrompt(context: "", knowledge: knowledge)
        XCTAssertFalse(grounded.contains("No candidate profile or retrieved materials"))
        XCTAssertTrue(grounded.contains("Designed a survey"))
    }

    func testFillerOnlyUtterancesAreIgnored() {
        for filler in ["嗯", "哦。", "嗯嗯", "啊", "好的", "um", "uh...", "yeah"] {
            XCTAssertTrue(SpeechProtectionPolicy.isFillerOnly(filler), filler)
        }
        XCTAssertFalse(SpeechProtectionPolicy.isFillerOnly("嗯，你能介绍一下这个项目吗？"))
        XCTAssertFalse(SpeechProtectionPolicy.isFillerOnly("okay, tell me about yourself"))
    }

    func testStrongQuestionRequiresWordingAndPause() {
        XCTAssertTrue(SpeechProtectionPolicy.isStrongQuestionSignal("可以介绍一下这个项目吗？", gapSincePreviousUtterance: 5.1))
        XCTAssertFalse(SpeechProtectionPolicy.isStrongQuestionSignal("可以介绍一下这个项目吗？", gapSincePreviousUtterance: 3.0))
        XCTAssertFalse(SpeechProtectionPolicy.isStrongQuestionSignal("然后我负责完成了交付", gapSincePreviousUtterance: 6.0))
        XCTAssertTrue(SpeechProtectionPolicy.isStrongQuestionSignal("Could you walk me through the design", gapSincePreviousUtterance: 5.5))
    }

    func testChineseBigramAndEnglishWordOverlap() {
        let chinese = SpeechProtectionPolicy.answerOverlap("我负责用户研究和设计系统", "建议强调你负责用户研究和设计系统的经历")
        XCTAssertGreaterThan(chinese, 0.7)
        let english = SpeechProtectionPolicy.answerOverlap("I led the user research", "Emphasize that you led user research and synthesis")
        XCTAssertGreaterThanOrEqual(english, 0.60)
        XCTAssertLessThan(SpeechProtectionPolicy.answerOverlap("数据库扩容", "I led user research"), 0.1)
    }

    func testContentFilterKeepsInterviewerQuestions() {
        let questions = [
            "可以介绍一下这个项目吗？",
            "你上一个项目",
            "我想问一下你对加班怎么看",
            "我们这边主要是做电商的，你有相关经验吗",
            "你为什么离开上一家公司",
            "讲讲你对微服务的理解",
            "Tell me about yourself",
            "What was the biggest challenge in that project"
        ]
        for question in questions {
            XCTAssertFalse(
                UtteranceIntentClassifier.shouldDrop(question, currentAnswer: "", speaker: .unknown, level: .strict),
                question
            )
        }
    }

    func testContentFilterDropsCandidateAnswers() {
        let answers = [
            "我负责用户研究和设计系统",
            "然后我们用了Redis做缓存",
            "嗯我当时主要负责后端的架构设计然后带领团队完成了迁移",
            "这个问题我觉得可以从两方面说",
            "好的，我先简单介绍一下我自己",
            "I led the migration to Kubernetes and we reduced costs",
            "So basically we built a caching layer"
        ]
        for answer in answers {
            XCTAssertTrue(
                UtteranceIntentClassifier.shouldDrop(answer, currentAnswer: "", speaker: .unknown, level: .standard),
                answer
            )
        }
    }

    func testContentFilterRespectsLevelAndSpeakerLabel() {
        let text = "我负责用户研究和设计系统"
        XCTAssertFalse(UtteranceIntentClassifier.shouldDrop(text, currentAnswer: "", speaker: .unknown, level: .off))
        XCTAssertFalse(UtteranceIntentClassifier.shouldDrop(text, currentAnswer: "", speaker: .unknown, level: .relaxed))
        // An explicit interviewer label needs stronger content evidence.
        XCTAssertFalse(UtteranceIntentClassifier.shouldDrop(text, currentAnswer: "", speaker: .interviewer, level: .standard))
        // Repeating the on-screen suggestion is strong evidence.
        XCTAssertTrue(UtteranceIntentClassifier.shouldDrop(
            "我负责用户研究和设计系统",
            currentAnswer: "建议强调你负责用户研究和设计系统的经历",
            speaker: .interviewer,
            level: .standard
        ))
    }

    func testPreparedAnswerSimilarityIgnoresPoliteFillers() {
        XCTAssertGreaterThan(PreparedAnswerLibrary.similarity("请做一下自我介绍", "自我介绍一下"), 0.8)
        XCTAssertEqual(PreparedAnswerLibrary.similarity("Tell me about yourself", "Tell me about yourself."), 1, accuracy: 0.0001)
        XCTAssertLessThan(PreparedAnswerLibrary.similarity("Redis 和 MySQL 的区别", "你的期望薪资是多少"), 0.1)
    }

    func testPreparedAnswersParsedFromMaterial() {
        let material = """
        # 常见问题
        Q: 为什么从上家公司离职？
        A: 我希望做更贴近用户的产品。
        补充一句。
        问：你的缺点是什么？
        答：我有时过于追求细节。
        """
        let items = PreparedAnswerLibrary.parseMaterial(material, title: "Notes")
        XCTAssertEqual(items.map(\.question), ["为什么从上家公司离职？", "你的缺点是什么？"])
        XCTAssertEqual(items.first?.answer, "我希望做更贴近用户的产品。\n补充一句。")
        XCTAssertEqual(items.last?.answer, "我有时过于追求细节。")
    }

    func testPreparedAnswerCandidatesGateFollowUps() {
        let items = [
            PreparedQA(question: "请做一下自我介绍", answer: "我是……", sourceTitle: "Bank"),
            PreparedQA(question: "具体说说难点", answer: "难点是……", sourceTitle: "Bank", parentQuestion: "介绍一下你最有挑战的项目")
        ]
        let selfIntro = PreparedAnswerLibrary.candidates(for: "自我介绍一下", previousQuestion: nil, items: items, retrievedChunks: [])
        XCTAssertEqual(selfIntro.map(\.question), ["请做一下自我介绍"])
        // A generic follow-up only applies right after its primary question.
        XCTAssertFalse(PreparedAnswerLibrary.candidates(for: "具体说说难点", previousQuestion: "你的期望薪资是多少", items: items, retrievedChunks: []).isEmpty)
        XCTAssertTrue(PreparedAnswerLibrary.candidates(for: "能展开讲讲吗", previousQuestion: "你的期望薪资是多少", items: items, retrievedChunks: []).isEmpty)
        XCTAssertEqual(
            PreparedAnswerLibrary.candidates(for: "能展开讲讲吗", previousQuestion: "介绍一下你最有挑战的项目", items: items, retrievedChunks: []).first?.question,
            "具体说说难点"
        )
    }

    func testQuestionBankIsChunkedAsQuestionAnswerPairs() {
        // Long enough to be split (short content intentionally stays one passage).
        var document = QuestionBankDocument()
        document.questions = (1...8).map { index in
            .init(
                question: "第\(index)题：请讲讲你在项目\(index)中遇到的问题？",
                answer: String(repeating: "在项目\(index)里我负责后端架构设计，并推动团队完成了性能优化和稳定性治理。", count: 6)
            )
        }
        let parts = KnowledgeChunker.splitContent(document.searchableText, options: .default)
        XCTAssertGreaterThanOrEqual(parts.count, 8)
        for part in parts {
            XCTAssertTrue(part.isQA)
            XCTAssertEqual(part.text.components(separatedBy: "\n").filter { $0.hasPrefix("Q: ") }.count, 1)
        }
    }

    func testInterviewerLanguageRequestIsDetected() {
        XCTAssertEqual(KnowledgeContextBuilder.requestedAnswerLanguage(in: "请用英文做个自我介绍")?.languageCode, "en-US")
        XCTAssertEqual(KnowledgeContextBuilder.requestedAnswerLanguage(in: "来一段英文自我介绍吧")?.languageCode, "en-US")
        XCTAssertEqual(KnowledgeContextBuilder.requestedAnswerLanguage(in: "Could you introduce yourself in English?")?.languageCode, "en-US")
        XCTAssertEqual(KnowledgeContextBuilder.requestedAnswerLanguage(in: "Can you answer that in Chinese?")?.languageCode, "zh-CN")
        XCTAssertNil(KnowledgeContextBuilder.requestedAnswerLanguage(in: "请做个自我介绍"))
        XCTAssertNil(KnowledgeContextBuilder.requestedAnswerLanguage(in: "你用英文写过论文吗"))
        XCTAssertNil(KnowledgeContextBuilder.requestedAnswerLanguage(in: "你的英语水平怎么样"))
    }

    private func resolve(_ configured: String, _ question: String, _ state: inout KnowledgeContextBuilder.AnswerLanguageState) -> KnowledgeContextBuilder.ResolvedAnswerLanguage {
        KnowledgeContextBuilder.resolveAnswerLanguage(configured: configured, question: question, state: &state, fallback: "zh-CN")
    }

    func testInterviewerLanguageSwitchSticksUntilSwitchedBack() {
        var state = KnowledgeContextBuilder.AnswerLanguageState()
        XCTAssertEqual(resolve("zh-CN", "请用英文做个自我介绍", &state).languageCode, "en-US")
        XCTAssertNil(state.sessionOverride)
        XCTAssertEqual(resolve("zh-CN", "接下来我们用英文聊吧", &state).languageCode, "en-US")
        XCTAssertEqual(state.sessionOverride, "en-US")
        XCTAssertEqual(resolve("zh-CN", "说说你最有挑战的项目", &state).languageCode, "en-US")
        XCTAssertEqual(resolve("zh-CN", "好，我们切回中文", &state).languageCode, "zh-CN")
        XCTAssertNil(state.sessionOverride)
        let mandate = KnowledgeContextBuilder.outputLanguageMandate(answerLanguage: "en-US", explicitlyRequested: true)
        XCTAssertFalse(mandate.contains("must still be Chinese"))
        XCTAssertTrue(KnowledgeContextBuilder.outputLanguageMandate(answerLanguage: "zh-CN").contains("Only exception"))
    }

    func testSpokenLanguageDetection() {
        XCTAssertEqual(KnowledgeContextBuilder.spokenLanguage(of: "讲一下你的 React 项目"), "zh-CN")
        XCTAssertEqual(KnowledgeContextBuilder.spokenLanguage(of: "Tell me about yourself."), "en-US")
        XCTAssertEqual(KnowledgeContextBuilder.spokenLanguage(of: "Tell me about your time at 腾讯"), "en-US")
        XCTAssertNil(KnowledgeContextBuilder.spokenLanguage(of: "OK"))
        XCTAssertNil(KnowledgeContextBuilder.spokenLanguage(of: "Why?"))
    }

    func testAutoModeFollowsTheInterviewer() {
        var state = KnowledgeContextBuilder.AnswerLanguageState()
        let auto = KnowledgeContextBuilder.autoAnswerLanguage
        let english = resolve(auto, "Could you walk me through your last project?", &state)
        XCTAssertEqual(english.languageCode, "en-US")
        XCTAssertTrue(english.followsInterviewer)
        XCTAssertEqual(resolve(auto, "Why?", &state).languageCode, "en-US")
        XCTAssertEqual(resolve(auto, "那你讲一下你的 Kubernetes 经验", &state).languageCode, "zh-CN")
        XCTAssertEqual(resolve(auto, "OK", &state).languageCode, "zh-CN")
        XCTAssertEqual(resolve(auto, "请用英文做个自我介绍", &state).languageCode, "en-US")
        XCTAssertTrue(KnowledgeContextBuilder.outputLanguageMandate(english).contains("language the interviewer is speaking"))

        var screenshotState = KnowledgeContextBuilder.AnswerLanguageState()
        _ = KnowledgeContextBuilder.resolveAnswerLanguage(
            configured: auto, question: "Switch to English from now on.", state: &screenshotState, fallback: "zh-CN", updateState: false)
        XCTAssertEqual(screenshotState, KnowledgeContextBuilder.AnswerLanguageState())
        XCTAssertEqual(MockInterviewLanguage.auto.speechCode(appLanguage: .chinese), "zh-CN")
    }

    func testScreenshotMultipleChoiceDetection() {
        XCTAssertTrue(KnowledgeContextBuilder.isMultipleChoiceQuestion("A. Linux\nB. Windows\nC. macOS"))
        XCTAssertTrue(KnowledgeContextBuilder.isMultipleChoiceQuestion("(A) 1 (B) 2 (C) 3"))
        XCTAssertTrue(KnowledgeContextBuilder.isMultipleChoiceQuestion("以下关于进程的说法正确的是\n进程是资源分配的基本单位\n线程是资源分配的基本单位"))
        XCTAssertFalse(KnowledgeContextBuilder.isMultipleChoiceQuestion("Implement a function that returns a sorted array of the input"))
        XCTAssertFalse(KnowledgeContextBuilder.isMultipleChoiceQuestion("给定一个数组，返回其中位数，要求时间复杂度 O(log n)"))
    }

    func testScreenshotPromptUsesRealOptionLabels() {
        let prompt = KnowledgeContextBuilder.buildQuestionPrompt(
            rawText: "下列排序算法中，平均时间复杂度为 O(nlogn) 的是\nA. 冒泡排序\nB. 快速排序",
            answerLanguage: "zh-CN"
        )
        XCTAssertTrue(prompt.contains("multiple-choice question"))
        XCTAssertFalse(prompt.contains("思路、步骤、代码、复杂度"))
        XCTAssertTrue(prompt.contains("never invent letters"))
        XCTAssertTrue(prompt.contains("第 3 个图形"))
    }

    func testAnswerOnlyPromptDropsExplanation() {
        let context = "Role: iOS\n\n" + KnowledgeContextBuilder.answerOnlyMarker
        XCTAssertTrue(KnowledgeContextBuilder.isAnswerOnly(context: context))
        let prompt = KnowledgeContextBuilder.buildQuestionPrompt(
            rawText: "下列排序算法中，平均时间复杂度为 O(nlogn) 的是\nA. 冒泡排序\nB. 快速排序",
            answerLanguage: "zh-CN",
            answerOnly: true
        )
        XCTAssertTrue(prompt.contains("ANSWER-ONLY MODE"))
        XCTAssertFalse(prompt.contains("解析：…"))
        let system = KnowledgeContextBuilder.buildStructuredTechnicalSystemPrompt(context: context, knowledge: .empty)
        XCTAssertFalse(system.contains("followed by a concise explanation"))
    }

    @MainActor
    func testExplanationIsStrippedInAnswerOnlyMode() {
        XCTAssertEqual(ReceiverCoordinator.strippingExplanation("答案：B. 快速排序\n解析：快速排序平均 O(nlogn)。"), "答案：B. 快速排序")
        XCTAssertEqual(ReceiverCoordinator.strippingExplanation("Answer: B\n**Explanation:** because"), "Answer: B")
        XCTAssertEqual(ReceiverCoordinator.strippingExplanation("答案：B"), "答案：B")
        let code = "```python\n# Reason: two pointers\nx = 1\n```"
        XCTAssertEqual(ReceiverCoordinator.strippingExplanation(code), code)
    }

    @MainActor
    func testHiddenReasoningIsStripped() {
        XCTAssertEqual(ReceiverCoordinator.strippingHiddenReasoning("<analysis>check B</analysis>答案：B. Linux"), "答案：B. Linux")
        XCTAssertEqual(ReceiverCoordinator.strippingHiddenReasoning("<analysis>still thinking"), "")
        XCTAssertEqual(ReceiverCoordinator.strippingHiddenReasoning("<think>x</think>答案：进程"), "答案：进程")
    }

    @MainActor
    func testDirectorConnectionReportsProgressAndConnects() async {
        let port: UInt16 = 19991
        let server = TCPLineServer(port: port, advertisesBonjour: false)
        server.start()
        defer { server.stop() }

        for _ in 0..<50 where !server.isRunning {
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(server.isRunning)

        let client = TCPLineConnection(port: port)
        client.connect(host: "127.0.0.1", mode: .sender)
        XCTAssertTrue(client.isConnecting || client.isConnected)

        for _ in 0..<50 where !client.isConnected {
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(client.isConnected, client.lastErrorText)
        XCTAssertEqual(client.state, .connected)
        client.disconnect()
    }

    @MainActor
    func testDirectorWebControllerServesPage() async throws {
        let port: UInt16 = 19992
        let server = TCPLineServer(port: port, advertisesBonjour: false)
        server.start()
        defer { server.stop() }

        for _ in 0..<50 where !server.isRunning {
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(server.isRunning, server.statusText)

        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/"))
        let (data, response) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let page = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(page.contains("Director Mode") || page.contains("导演模式"))
    }

    @MainActor
    func testDirectorWebControllerServesPageOnLANAddress() async throws {
        let port: UInt16 = 19993
        let server = TCPLineServer(port: port, advertisesBonjour: false)
        server.start()
        defer { server.stop() }

        for _ in 0..<50 where !server.isRunning {
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(server.isRunning, server.statusText)

        let ip = try XCTUnwrap(LocalNetworkInfo.wifiIPAddress())
        let url = try XCTUnwrap(URL(string: "http://\(ip):\(port)/"))
        let (data, response) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let page = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(page.contains("Director Mode") || page.contains("导演模式"))
    }

    @MainActor
    func testDirectorConnectionRejectsEmptyHostWithFeedback() {
        let client = TCPLineConnection()
        client.connect(host: "  ", mode: .sender)
        XCTAssertEqual(client.state, .failed)
        XCTAssertFalse(client.lastErrorText.isEmpty)
    }
}
