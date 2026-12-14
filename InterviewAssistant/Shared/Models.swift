import Foundation
import SwiftData

enum InterviewSessionKind: String, CaseIterable, Identifiable {
    case formal
    case mock
    case director

    var id: String { rawValue }

    var title: String {
        switch self {
        case .formal: return L.t("Formal Interview")
        case .mock: return L.t("Mock Interview")
        case .director: return L.t("Director Mode")
        }
    }
}

enum ScheduledInterviewStatus: String, CaseIterable, Identifiable, Codable {
    case pending, completed, awaitingResult, passed, failed, offer, withdrawn
    var id: String { rawValue }
}

enum ScheduledInterviewMode: String, CaseIterable, Identifiable, Codable {
    case online, offline
    var id: String { rawValue }
}

enum ScheduledInterviewCreator: String, Codable { case user, jomi }

@Model
final class ScheduledInterview {
    @Attribute(.unique) var id: UUID
    var company: String
    var role: String
    var round: String
    var startAt: Date
    var durationMinutes: Int
    var modeRaw: String
    var location: String
    var statusRaw: String
    var knowledgeBaseIdsData: Data
    var jobDescription: String
    var companyInfo: String
    var notes: String
    var calendarSyncEnabled: Bool
    var calendarEventId: String?
    var createdByRaw: String
    var createdAt: Date
    var updatedAt: Date

    var mode: ScheduledInterviewMode {
        get { ScheduledInterviewMode(rawValue: modeRaw) ?? .online }
        set { modeRaw = newValue.rawValue }
    }
    var status: ScheduledInterviewStatus {
        get { ScheduledInterviewStatus(rawValue: statusRaw) ?? .pending }
        set { statusRaw = newValue.rawValue }
    }
    var knowledgeBaseIds: [UUID] {
        get { (try? JSONDecoder().decode([UUID].self, from: knowledgeBaseIdsData)) ?? [] }
        set { knowledgeBaseIdsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    init(id: UUID = UUID(), company: String, role: String, round: String = "一面", startAt: Date,
         durationMinutes: Int = 60, mode: ScheduledInterviewMode = .online, location: String = "",
         status: ScheduledInterviewStatus = .pending, knowledgeBaseIds: [UUID] = [],
         jobDescription: String = "", companyInfo: String = "", notes: String = "",
         calendarSyncEnabled: Bool = true, calendarEventId: String? = nil,
         createdBy: ScheduledInterviewCreator = .user, createdAt: Date = .now, updatedAt: Date = .now) {
        self.id = id; self.company = company; self.role = role; self.round = round; self.startAt = startAt
        self.durationMinutes = durationMinutes; modeRaw = mode.rawValue; self.location = location
        statusRaw = status.rawValue; knowledgeBaseIdsData = (try? JSONEncoder().encode(knowledgeBaseIds)) ?? Data()
        self.jobDescription = jobDescription; self.companyInfo = companyInfo; self.notes = notes
        self.calendarSyncEnabled = calendarSyncEnabled; self.calendarEventId = calendarEventId
        createdByRaw = createdBy.rawValue; self.createdAt = createdAt; self.updatedAt = updatedAt
    }
}

enum MockInterviewLanguage: String, CaseIterable, Identifiable {
    case followApp
    /// Answer in the language the interviewer is speaking (Chinese or English). Live interviews only: a mock
    /// interviewer speaks one language, so elsewhere this resolves to the app language.
    case auto
    case chinese
    case english

    var id: String { rawValue }

    var title: String {
        switch self {
        case .followApp: return L.t("Follow App Language")
        case .auto: return L.t("Auto (Follow Interviewer, Chinese/English)")
        case .chinese: return "中文"
        case .english: return "English"
        }
    }

    func resolved(appLanguage: AppLanguage) -> AppLanguage {
        switch self {
        case .followApp, .auto: return appLanguage
        case .chinese: return .chinese
        case .english: return .english
        }
    }

    func instruction(appLanguage: AppLanguage) -> String {
        resolved(appLanguage: appLanguage) == .chinese ? "Chinese (Simplified Chinese)" : "English"
    }

    func speechCode(appLanguage: AppLanguage) -> String {
        resolved(appLanguage: appLanguage) == .chinese ? "zh-CN" : "en-US"
    }
}

@Model
final class KnowledgeBase {
    @Attribute(.unique) var id: UUID
    var name: String
    var desc: String
    var createdAt: Date
    var updatedAt: Date = Date.now
    @Relationship(deleteRule: .cascade, inverse: \KnowledgeEntry.knowledgeBase)
    var entries: [KnowledgeEntry]
    /// JSON array of skills for this role (extracted from the resume by AI, editable by the user).
    var skillsData: String = ""
    /// The user's own answer preferences for this role, appended to the system prompt.
    var customInstructions: String = ""

    var skills: [String] {
        get { (try? JSONDecoder().decode([String].self, from: Data(skillsData.utf8))) ?? [] }
        set { skillsData = (try? String(data: JSONEncoder().encode(newValue), encoding: .utf8)) ?? "" }
    }

    var resumeEntry: KnowledgeEntry? { entries.first { $0.kind == KnowledgeEntryKind.resume } }
    var projectEntries: [KnowledgeEntry] { entries.filter { $0.kind == KnowledgeEntryKind.project }.sorted { $0.createdAt < $1.createdAt } }
    var materialEntries: [KnowledgeEntry] { entries.filter { $0.kind == KnowledgeEntryKind.material || $0.kind == KnowledgeEntryKind.questionBank }.sorted { $0.createdAt > $1.createdAt } }

    init(id: UUID = UUID(), name: String, desc: String = "", createdAt: Date = .now, updatedAt: Date = .now, entries: [KnowledgeEntry] = []) {
        self.id = id
        self.name = name
        self.desc = desc
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.entries = entries
    }
}

@Model
final class KnowledgeEntry {
    @Attribute(.unique) var id: UUID
    var title: String
    var content: String
    var source: String
    var createdAt: Date
    var updatedAt: Date = Date.now
    var isEnabled: Bool = true
    var knowledgeBase: KnowledgeBase?
    /// "resume", "project" (GitHub repository) or "material". Empty for data saved by older versions.
    var kindRaw: String = ""
    /// AI summary (resume / project). `content` keeps the full original (Markdown for resumes).
    var summary: String = ""
    /// Short metadata line, e.g. "Python · ★ 12" for a GitHub project.
    var meta: String = ""

    /// Kind of the entry, inferred for entries saved before kinds existed.
    var kind: String {
        if !kindRaw.isEmpty { return kindRaw }
        return source.lowercased().contains("github.com/") ? KnowledgeEntryKind.project : KnowledgeEntryKind.material
    }

    /// Independent copy for "Duplicate knowledge base" / "Copy to…".
    func duplicate(into base: KnowledgeBase) -> KnowledgeEntry {
        let copy = KnowledgeEntry(title: title, content: content, source: source, isEnabled: isEnabled, knowledgeBase: base)
        copy.kindRaw = kind
        copy.summary = summary
        copy.meta = meta
        return copy
    }

    init(id: UUID = UUID(), title: String, content: String, source: String = "manual", createdAt: Date = .now, updatedAt: Date = .now, isEnabled: Bool = true, knowledgeBase: KnowledgeBase? = nil) {
        self.id = id
        self.title = title
        self.content = content
        self.source = source
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isEnabled = isEnabled
        self.knowledgeBase = knowledgeBase
    }
}

@Model
final class InterviewSession {
    @Attribute(.unique) var id: UUID
    var title: String
    var role: String
    var context: String
    var activeKBIdsData: Data
    var kindRaw: String = InterviewSessionKind.formal.rawValue
    var overallScore: Int = 0
    var summaryFeedback: String = ""
    var strengthsText: String = ""
    var improvementsText: String = ""
    var startedAt: Date
    var endedAt: Date?
    var updatedAt: Date = Date.now
    var scheduledInterviewId: UUID?
    @Relationship(deleteRule: .cascade, inverse: \ConversationTurn.session)
    var turns: [ConversationTurn]

    var activeKBIds: [UUID] {
        get { (try? JSONDecoder().decode([UUID].self, from: activeKBIdsData)) ?? [] }
        set { activeKBIdsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    var kind: InterviewSessionKind {
        get { InterviewSessionKind(rawValue: kindRaw) ?? .formal }
        set { kindRaw = newValue.rawValue }
    }

    init(id: UUID = UUID(), title: String, role: String = "", context: String = "", activeKBIds: [UUID] = [], kind: InterviewSessionKind = .formal, overallScore: Int = 0, summaryFeedback: String = "", strengthsText: String = "", improvementsText: String = "", startedAt: Date = .now, endedAt: Date? = nil, updatedAt: Date = .now, scheduledInterviewId: UUID? = nil, turns: [ConversationTurn] = []) {
        self.id = id
        self.title = title
        self.role = role
        self.context = context
        self.activeKBIdsData = (try? JSONEncoder().encode(activeKBIds)) ?? Data()
        self.kindRaw = kind.rawValue
        self.overallScore = overallScore
        self.summaryFeedback = summaryFeedback
        self.strengthsText = strengthsText
        self.improvementsText = improvementsText
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.updatedAt = updatedAt
        self.scheduledInterviewId = scheduledInterviewId
        self.turns = turns
    }
}

@Model
final class ConversationTurn {
    @Attribute(.unique) var id: UUID
    var question: String
    var answer: String
    var category: String = ""
    var feedback: String = ""
    var suggestedAnswer: String = ""
    var score: Int = 0
    var speakerLabelRaw: String = SpeakerLabel.unknown.rawValue
    @Attribute(.externalStorage) var screenshotData: Data?
    var createdAt: Date
    var session: InterviewSession?

    var speakerLabel: SpeakerLabel {
        get { SpeakerLabel(rawValue: speakerLabelRaw) ?? .unknown }
        set { speakerLabelRaw = newValue.rawValue }
    }

    init(id: UUID = UUID(), question: String, answer: String, category: String = "", feedback: String = "", suggestedAnswer: String = "", score: Int = 0, speakerLabel: SpeakerLabel = .unknown, screenshotData: Data? = nil, createdAt: Date = .now, session: InterviewSession? = nil) {
        self.id = id
        self.question = question
        self.answer = answer
        self.category = category
        self.feedback = feedback
        self.suggestedAnswer = suggestedAnswer
        self.score = score
        self.speakerLabelRaw = speakerLabel.rawValue
        self.screenshotData = screenshotData
        self.createdAt = createdAt
        self.session = session
    }
}

@Model
final class AppSetting {
    @Attribute(.unique) var key: String
    var value: String

    init(key: String, value: String = "") {
        self.key = key
        self.value = value
    }
}

extension ModelContext {
    func seedDefaultsIfNeeded() {
        let descriptor = FetchDescriptor<KnowledgeBase>()
        let count = (try? fetchCount(descriptor)) ?? 0
        guard count == 0 else { return }
        insert(KnowledgeBase(name: "UI/UX 经历", desc: "你的 UI/UX 项目、方法论、作品集故事"))
        insert(KnowledgeBase(name: "其他经历", desc: "其他岗位、项目或通用面试素材"))
        try? save()
    }

    func setting(_ key: String, default defaultValue: String = "") -> String {
        let descriptor = FetchDescriptor<AppSetting>(predicate: #Predicate { $0.key == key })
        return ((try? fetch(descriptor))?.first?.value) ?? defaultValue
    }

    func setSetting(_ key: String, value: String) {
        let descriptor = FetchDescriptor<AppSetting>(predicate: #Predicate { $0.key == key })
        if let existing = (try? fetch(descriptor))?.first {
            existing.value = value
        } else {
            insert(AppSetting(key: key, value: value))
        }
        try? save()
    }

}

enum KnowledgeEntryKind {
    static let resume = "resume"
    static let project = "project"
    static let material = "material"
    static let questionBank = "questionBank"
}

struct QuestionBankDocument: Codable, Sendable {
    struct FollowUp: Codable, Identifiable, Sendable {
        var id: UUID = UUID()
        var question: String = ""
        var answer: String = ""
    }

    struct PrimaryQuestion: Codable, Identifiable, Sendable {
        var id: UUID = UUID()
        var question: String = ""
        var answer: String = ""
        var followUps: [FollowUp] = []
    }

    var version: Int = 1
    var questions: [PrimaryQuestion] = []

    static func decode(_ content: String) -> QuestionBankDocument {
        guard let data = content.data(using: .utf8),
              let value = try? JSONDecoder().decode(QuestionBankDocument.self, from: data) else { return .init() }
        return value
    }

    func encoded() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? String(data: encoder.encode(self), encoding: .utf8)) ?? "{\"version\":1,\"questions\":[]}"
    }

    /// Indexed text. “Q:” / “A:” lines make the RAG chunker keep each question with its own
    /// answer (one chunk per pair, labelled as prepared Q&A in the prompt).
    var searchableText: String {
        questions.map { item in
            var blocks = ["Q: \(Self.oneLine(item.question))\nA: \(item.answer)"]
            for followUp in item.followUps {
                blocks.append("Q: \(Self.oneLine(followUp.question))（追问 · Follow-up to: \(Self.oneLine(item.question))）\nA: \(followUp.answer)")
            }
            return blocks.joined(separator: "\n\n")
        }.joined(separator: "\n\n")
    }

    private static func oneLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var previewText: String {
        guard !questions.isEmpty else { return L.t("No questions yet") }
        return questions.prefix(3).map { "Q: \($0.question)\nA: \($0.answer)" }.joined(separator: "\n\n")
    }
}
