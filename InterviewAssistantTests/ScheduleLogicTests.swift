import XCTest
import SwiftData
@testable import InterviewAssistant

final class ScheduleLogicTests: XCTestCase {
    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }()

    func testGroupingUsesLocalCalendarDays() throws {
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 15)))
        XCTAssertEqual(ScheduleLogic.group(for: now.addingTimeInterval(60), now: now, calendar: calendar), .today)
        XCTAssertEqual(ScheduleLogic.group(for: calendar.date(byAdding: .day, value: 1, to: now)!, now: now, calendar: calendar), .tomorrow)
        XCTAssertEqual(ScheduleLogic.group(for: calendar.date(byAdding: .day, value: 7, to: now)!, now: now, calendar: calendar), .withinSevenDays)
        XCTAssertEqual(ScheduleLogic.group(for: calendar.date(byAdding: .day, value: 8, to: now)!, now: now, calendar: calendar), .later)
        XCTAssertEqual(ScheduleLogic.group(for: now.addingTimeInterval(-1), now: now, calendar: calendar), .past)
    }

    func testCountdownTransitions() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(ScheduleLogic.countdown(to: now.addingTimeInterval(49 * 3_600), now: now), .inDays(3))
        XCTAssertEqual(ScheduleLogic.countdown(to: now.addingTimeInterval(61 * 60), now: now), .inHours(2))
        XCTAssertEqual(ScheduleLogic.countdown(to: now.addingTimeInterval(61), now: now), .inMinutes(2))
        XCTAssertEqual(ScheduleLogic.countdown(to: now.addingTimeInterval(-30), now: now), .started)
        XCTAssertEqual(ScheduleLogic.countdown(to: now.addingTimeInterval(-3_601), now: now), .elapsed)
    }

    func testDuplicateKeepsTimeAndContentButResetsIdentityAndStatus() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let source = ScheduledInterview(company: "Jomi", role: "Engineer", round: "二面", startAt: start,
                                        status: .failed, knowledgeBaseIds: [UUID()], jobDescription: "JD",
                                        companyInfo: "Info", notes: "Notes", calendarEventId: "event")
        let copy = ScheduleLogic.duplicateForNextRound(source, now: start.addingTimeInterval(1))
        XCTAssertNotEqual(copy.id, source.id)
        XCTAssertEqual(copy.round, "三面")
        XCTAssertEqual(copy.startAt, source.startAt)
        XCTAssertEqual(copy.status, .pending)
        XCTAssertEqual(copy.knowledgeBaseIds, source.knowledgeBaseIds)
        XCTAssertNil(copy.calendarEventId)
    }

    func testICSHasStableUIDUtcDatesAndTwoAlerts() {
        let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let interview = ScheduledInterview(id: id, company: "Jomi, Inc", role: "Engineer", round: "Final",
                                           startAt: start, durationMinutes: 60, location: "https://meet.example/a;b",
                                           notes: "Line 1\nLine 2", updatedAt: start)
        let text = ICalendarExporter.string(for: interview, knowledgeBaseNames: ["Resume"])
        XCTAssertTrue(text.contains("UID:11111111-2222-3333-4444-555555555555@jomi.app"))
        XCTAssertTrue(text.contains("DTSTART:20270115T080000Z"))
        XCTAssertTrue(text.contains("TRIGGER:-P1D"))
        XCTAssertTrue(text.contains("TRIGGER:-PT1H"))
        XCTAssertTrue(text.contains("Jomi\\, Inc"))
        XCTAssertTrue(text.hasSuffix("\r\n"))
        XCTAssertFalse(text.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
    }

    func testJomiInterviewParserKeepsUnknownFieldsEmptyAndRejectsInventedReferences() throws {
        let valid = UUID().uuidString
        let raw = """
        ```json
        {"company":"Acme","role":"Engineer","round":"","startAt":"","mode":"remote","location":"",\
        "jobDescription":"Build APIs","websiteURL":"acme.example","recommendedKnowledgeBaseIDs":["\(valid)","made-up"]}
        ```
        """
        let draft = try JomiPhase3.parseInterview(raw, validKnowledgeBaseIDs: [valid])
        XCTAssertEqual(draft.company, "Acme")
        XCTAssertEqual(draft.startAt, "")
        XCTAssertEqual(draft.mode, "")
        XCTAssertEqual(draft.websiteURL, "")
        XCTAssertEqual(draft.recommendedKnowledgeBaseIDs, [valid])
        XCTAssertFalse(draft.canCreate)
    }

    func testJomiInterviewParserAcceptsExplicitOffsetAndOfficialURL() throws {
        let raw = """
        {"company":"Acme","role":"Engineer","round":"Final","startAt":"2027-01-15T09:30:00+01:00",\
        "mode":"online","location":"https://meet.example/1","jobDescription":"JD",\
        "websiteURL":"https://www.acme.example/jobs","recommendedKnowledgeBaseIDs":[]}
        """
        let draft = try JomiPhase3.parseInterview(raw, validKnowledgeBaseIDs: [])
        XCTAssertTrue(draft.canCreate)
        XCTAssertEqual(draft.mode, "online")
        XCTAssertEqual(draft.websiteURL, "https://www.acme.example/jobs")
    }

    func testJomiFilePromptOmitsLocalPathsAndLimitsExcerpt() {
        let prompt = JomiPhase3.filePrompt([.init(id: "1", fileName: "resume.pdf", excerpt: String(repeating: "a", count: 2000), localPath: "/secret/resume.pdf")])
        XCTAssertFalse(prompt.contains("/secret"))
        XCTAssertFalse(prompt.contains(String(repeating: "a", count: 1501)))
    }

    func testJomiPastedTextSplitsIntoRequestAndContent() {
        let colon = JomiPhase3.splitKnowledgeText("加到 Java 知识库：Q: HashMap 的原理？\nA: 数组加链表")
        XCTAssertEqual(colon.request, "加到 Java 知识库")
        XCTAssertEqual(colon.content, "Q: HashMap 的原理？\nA: 数组加链表")
        XCTAssertEqual(JomiPhase3.splitKnowledgeText("帮我把 https://github.com/a/b 加到项目知识库").content, "https://github.com/a/b")
        XCTAssertFalse(JomiPhase3.hasKnowledgeContent(JomiPhase3.splitKnowledgeText("帮我加到知识库").content))
    }

    func testJomiKnowledgeBaseNamesMatchExistingThenNew() {
        let bases = [JomiKnowledgeSummary(id: "1", name: "Java", description: ""), JomiKnowledgeSummary(id: "2", name: "Java 后端", description: "")]
        XCTAssertEqual(JomiPhase3.matchKnowledgeBase("加到 Java 后端知识库", knowledgeBases: bases), JomiKnowledgeTarget(id: "2", newName: nil))
        XCTAssertEqual(JomiPhase3.matchKnowledgeBase("帮我存到「字节面试」知识库", knowledgeBases: bases), JomiKnowledgeTarget(id: nil, newName: "字节面试"))
        XCTAssertNil(JomiPhase3.matchKnowledgeBase("加到我的知识库", knowledgeBases: bases))
    }

    func testJomiSettingActionsParse() {
        XCTAssertEqual(JomiAgent.parseSettingAction("set_setting:capture:on")?.key, "capture")
        XCTAssertEqual(JomiAgent.parseSettingAction("set_setting:capture:on")?.value, "on")
        XCTAssertNil(JomiAgent.parseSettingAction("open_page:schedule"))
    }

    func testJomiCoachPromptCarriesNamesAndSkillsOnly() {
        let prompt = JomiPhase3.coachUserPrompt(JomiCoachInput(question: "该准备什么", company: "字节跳动", role: "后端", round: "一面",
            jobDescription: String(repeating: "J", count: 9000), companyInfo: "",
            knowledgeBases: [JomiCoachKnowledge(name: "Java", description: "", skills: ["Redis"])]))
        XCTAssertTrue(prompt.contains("Redis"))
        XCTAssertFalse(prompt.contains(String(repeating: "J", count: 6001)))
    }

    func testJomiWriteToolsAlwaysRequireConfirmation() {
        XCTAssertTrue(JomiPhase3.requiresConfirmation("create_interview"))
        XCTAssertTrue(JomiPhase3.requiresConfirmation("import_files"))
        XCTAssertTrue(JomiPhase3.requiresConfirmation("save_company_info"))
        XCTAssertFalse(JomiPhase3.requiresConfirmation("fetch_company_info"))
        XCTAssertThrowsError(try JomiPhase3.parseToolCall("{\"name\":\"delete_everything\",\"arguments\":{}}"))
    }

    @MainActor
    func testJomiLiveEvaluationWithConfiguredModel() async throws {
        guard ProcessInfo.processInfo.environment["JOMI_LIVE_EVAL"] == "1" else { throw XCTSkip("Opt-in live model evaluation") }
        struct Expected: Decodable { let company: String; let role: String; let startAt: String; let mode: String }
        struct Sample: Decodable { let id: String; let input: String; let expected: Expected }
        struct Fixture: Decodable { let samples: [Sample] }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: root.appendingPathComponent("shared/jomi/evaluation/interview_samples.json")))
        let container = try DataStorageManager.makeModelContainer()
        let context = ModelContext(container)
        let config = AIService.config(from: context)
        guard KnowledgeAssistant.isAIConfigured(config) else { throw XCTSkip("No configured model in the app data store") }
        var fieldCorrect = 0, fields = 0, exact = 0
        var rows: [[String: Any]] = []
        for sample in fixture.samples {
            let raw = try await AIService.callAIModel(config: config,
                systemPrompt: JomiPhase3.interviewSystemPrompt(now: Date(timeIntervalSince1970: 1_797_163_200), timeZone: TimeZone(identifier: "Europe/London")!, knowledgeBases: []),
                question: sample.input, maxTokens: 800, reportsFailure: false)
            let draft = try JomiPhase3.parseInterview(raw, validKnowledgeBaseIDs: [])
            let pairs = [(draft.company, sample.expected.company), (draft.role, sample.expected.role), (draft.startAt, sample.expected.startAt), (draft.mode, sample.expected.mode)]
            let correct = pairs.filter { $0.0.caseInsensitiveCompare($0.1) == .orderedSame }.count
            fieldCorrect += correct; fields += pairs.count; if correct == pairs.count { exact += 1 }
            rows.append(["id": sample.id, "correctFields": correct, "company": draft.company, "role": draft.role, "startAt": draft.startAt, "mode": draft.mode])
        }
        let report: [String: Any] = ["model": config.model, "samples": fixture.samples.count, "fieldAccuracy": Double(fieldCorrect) / Double(fields), "exactAccuracy": Double(exact) / Double(fixture.samples.count), "results": rows]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: "/tmp/jomi-phase3-evaluation.json"))
        XCTAssertEqual(fixture.samples.count, 20)
    }
}
