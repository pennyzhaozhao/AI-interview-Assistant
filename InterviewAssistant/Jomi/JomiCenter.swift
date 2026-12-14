import Foundation
import Observation
import SwiftData

/// App-wide Jomi state: the bundled help/spec files, the unread error (red dot), the chat and whether
/// an interview is running (Jomi hides). Offline mode answers from local help only; online mode (a configured model
/// and the user's choice) also drafts interviews, sorts knowledge and gives interview advice. Every change to the
/// user's data or settings happens only from a card or button the user clicked.
@MainActor
@Observable
final class JomiCenter {
    static let shared = JomiCenter()

    @ObservationIgnored private var cachedAgent: JomiAgent?
    @ObservationIgnored private var updater: JomiContentUpdater?
    /// Newer help downloaded while the app runs (observed, so open views pick it up).
    private var updatedAgent: JomiAgent?
    @ObservationIgnored private var loadAttempted = false
    @ObservationIgnored private var moodTask: Task<Void, Never>?
    @ObservationIgnored private var historyLoaded = false
    @ObservationIgnored private var feedbackChecked = false
    @ObservationIgnored private var pendingImportContents: [String: (name: String, text: String)] = [:]

    // Red dot
    private(set) var unreadErrorCode: String?
    private(set) var unreadErrorDetail: String?
    private(set) var feedbackUpdate: String?

    // Hidden while a formal interview window or the mock interview is open.
    private var interviewWindows = 0
    var mockInterviewActive = false

    // Chat
    private(set) var messages: [JomiMessage] = []
    private(set) var isOpen = false
    var isExpanded = UserDefaults.standard.bool(forKey: "jomi_expanded") {
        didSet { UserDefaults.standard.set(isExpanded, forKey: "jomi_expanded") }
    }
    private(set) var isThinking = false
    /// What Jomi is doing right now, shown live while it thinks and then folded under the reply.
    private(set) var thinkingSteps: [String] = []
    @ObservationIgnored private var thinkStarted: Date?
    private var transientMood: JomiMood?
    var inputText = ""
    /// The interview the chat is about (string UUID): the one last named in chat ("百度的面试"), else the home page's current one.
    private(set) var linkedInterviewID: String?
    @ObservationIgnored private var linkInitialized = false
    /// Whether an AI model is configured (set by the overlay from the API settings).
    var hasAI = false
    /// The user switched Jomi to offline: no AI calls even when a model is configured.
    var offline = UserDefaults.standard.bool(forKey: "jomi_offline") {
        didSet { UserDefaults.standard.set(offline, forKey: "jomi_offline") }
    }
    /// Online mode: a model is configured and Jomi is not switched to offline.
    var isOnline: Bool { hasAI && !offline }
    /// Bumped whenever a message is added, so the view can scroll to the bottom.
    private(set) var scrollToken = 0

    // Requests for ContentView / SettingsView (consumed there).
    var pendingAction: String?
    var pendingPrepareID: UUID?
    var pendingSettingsSection: String?
    var pendingKnowledgeBaseID: UUID?
    var pendingInterviewID: UUID?

    private init() {}

    var agent: JomiAgent? {
        if !loadAttempted {
            loadAttempted = true
            if let loaded = Self.loadAgent() {
                cachedAgent = loaded.agent
                updater = loaded.updater
            }
        }
        return updatedAgent ?? cachedAgent
    }

    /// Version of the downloaded help in use, or nil for the copy bundled with the app.
    var contentVersion: String? { updater?.currentVersion }

    /// Fetches newer help from the support Worker (at most every 10 minutes unless forced) and switches to it.
    /// Only downloads; nothing about the user is sent. Offline or on any error the current help stays.
    func checkContentUpdate(force: Bool = false) {
        guard agent != nil, let updater else { return }
        Task {
            guard let bundle = await updater.check(force: force) else { return }
            updatedAgent = Self.makeAgent(bundle)
        }
    }

    /// Same host as SupportLogUploader's feedback endpoint; keep them in sync.
    private static let contentEndpoint = URL(string: "https://interview-assistant-log-upload.zhaopeiyu1507288.workers.dev/v1/jomi/content?format=\(JomiContentPackage.format)")!

    private static var contentDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("InterviewAssistant/Jomi", isDirectory: true)
    }

    var isHidden: Bool { interviewWindows > 0 || mockInterviewActive || agent == nil }
    var hasBadge: Bool { unreadErrorCode != nil || feedbackUpdate != nil }

    var mood: JomiMood {
        if isThinking { return .think }
        if let transientMood { return transientMood }
        if !isOpen { return hasBadge ? .oops : .idle }
        return .listen
    }

    var chinese: Bool { AppLanguage.current == .chinese }

    func t(_ key: String, _ args: String...) -> String {
        agent?.bundle.strings.get(key, chinese: chinese, args) ?? key
    }

    // MARK: - Reports from the rest of the app

    /// Records an error for Jomi to explain. Unknown codes are ignored. Never opens the chat by itself.
    func report(_ code: String, detail: String? = nil) {
        guard agent?.bundle.errors.get(code) != nil else { return }
        unreadErrorDetail = detail
        unreadErrorCode = code
    }

    /// Thread-safe entry point for services that are not on the main actor.
    nonisolated static func post(_ code: String, detail: String? = nil) {
        Task { @MainActor in JomiCenter.shared.report(code, detail: detail) }
    }

    /// Reports an AI request failure (cancellations and unknown errors are ignored).
    nonisolated static func postAIError(_ error: Error) {
        guard let code = JomiErrorCatalog.code(forAIError: error) else { return }
        post(code, detail: error.localizedDescription)
    }

    func beginInterviewWindow() {
        interviewWindows += 1
        isOpen = false
    }

    func endInterviewWindow() {
        interviewWindows = max(0, interviewWindows - 1)
    }

    func setMockInterviewActive(_ active: Bool) {
        mockInterviewActive = active
        if active { isOpen = false }
    }

    // MARK: - Linked interview

    /// Follows the home page's current interview (called on launch and when it changes there).
    func followCurrentInterview(_ id: String?) {
        let clean = id?.trimmingCharacters(in: .whitespaces)
        linkedInterviewID = (clean?.isEmpty ?? true) ? nil : clean
        linkInitialized = true
    }

    func initializeLink(_ id: String?) {
        guard !linkInitialized else { return }
        followCurrentInterview(id)
    }

    // MARK: - Chat

    func toggle(_ context: JomiContext) {
        if isOpen { close() } else { open(context) }
    }

    func open(_ context: JomiContext) {
        guard let agent else { return }
        loadHistoryIfNeeded()
        checkContentUpdate()
        isOpen = true
        if let code = unreadErrorCode {
            var explanation = agent.explainError(code, detail: unreadErrorDetail, context)
            explanation.text = t("welcome.error") + "\n\n" + explanation.text
            addJomi(explanation)
            markErrorRead()
        }
        if let update = feedbackUpdate {
            addJomi(JomiMessage(text: update, actions: ["open_settings:feedback"]))
            feedbackUpdate = nil
        }
        if messages.isEmpty { addJomi(agent.welcome(context)) }
        scrollToken += 1
    }

    func close() { isOpen = false }

    func markErrorRead() {
        unreadErrorCode = nil
        unreadErrorDetail = nil
    }

    func newChat(_ context: JomiContext) {
        guard let agent else { return }
        messages.removeAll()
        addJomi(JomiMessage(text: t("cleared")))
        addJomi(agent.welcome(context))
    }

    func send(_ text: String, modelContext: ModelContext? = nil, _ context: JomiContext) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !isThinking, let agent else { return }
        if !isOpen { open(context) }
        inputText = ""
        add(.user(clean))
        isThinking = true
        beginThinking()
        Task {
            // A short beat so the reply reads as an answer, not an echo.
            try? await Task.sleep(for: .milliseconds(260))
            await route(clean, agent: agent, modelContext: modelContext, context)
            isThinking = false
        }
    }

    /// Decides what a message asks for. Each step it takes is shown to the user as "thinking".
    private func route(_ clean: String, agent: JomiAgent, modelContext: ModelContext?, _ startContext: JomiContext) async {
        var context = startContext
        let intent = agent.bundle.intents.route(clean, hasUnreadError: context.unreadErrorCode != nil)
        if !context.hasAI { think("think.offline") }

        // "确认" / "好的" while a card waits: point at its button. Jomi never clicks it for the user.
        if JomiPhase3.isConfirmWord(clean) {
            if let waiting = openDraftCard() {
                let label = confirmLabel(waiting)
                think("think.intent", t("think.intent.confirm"))
                think("think.pendingCard", label)
                addJomi(JomiMessage(text: t("pending.click", label), mood: JomiMood.listen.rawValue))
                return
            }
            if intent.id == "help" {
                think("think.intent", t("think.intent.confirm"))
                think("think.noCard")
                addJomi(JomiMessage(text: t("pending.none")))
                return
            }
        }

        let shortRequest = JomiPhase3.isShortRequest(clean)
        let bases = modelContext.flatMap { try? $0.fetch(FetchDescriptor<KnowledgeBase>()) } ?? []
        let summaries = bases.map { JomiKnowledgeSummary(id: $0.id.uuidString, name: $0.name, description: $0.desc) }
        let interviews = modelContext.flatMap { try? $0.fetch(FetchDescriptor<ScheduledInterview>()) } ?? []

        // "放到 data analysis 知识库" while files wait on an import card: change where they go.
        if ["help", "kb_add_text"].contains(intent.id), shortRequest, let importID = openImportCardID() {
            if let target = JomiPhase3.matchKnowledgeBase(clean, knowledgeBases: summaries) {
                think("think.intent", t("think.intent.retarget"))
                retargetImport(importID, target: target, bases: bases)
                return
            }
            if JomiPhase3.refersToFile(clean) || intent.id == "kb_add_text" {
                think("think.intent", t("think.intent.retarget"))
                think("think.noMatch")
                addJomi(JomiMessage(text: t("kbImport.pickTarget"), mood: JomiMood.listen.rawValue))
                return
            }
        }

        // A company named in the message ("百度的面试") becomes the interview Jomi talks about.
        if !["kb_create", "kb_add_text", "open_item"].contains(intent.id),
           let named = JomiPhase3.matchInterview(clean, interviews: interviewSummaries(interviews), now: .now),
           named.caseInsensitiveCompare(linkedInterviewID ?? "") != .orderedSame,
           let interview = interviews.first(where: { $0.id.uuidString.caseInsensitiveCompare(named) == .orderedSame }) {
            linkedInterviewID = interview.id.uuidString
            context.linked = JomiInterviewInfo(id: interview.id.uuidString, title: JomiContextBuilder.title(interview), startAt: interview.startAt)
            think("think.focus", JomiContextBuilder.title(interview))
        }

        // Online: a reply to an unfinished interview draft ("是百度公司的") completes that draft.
        if context.hasAI, intent.id == "help", let modelContext, let draftID = openInterviewDraftID(),
           agent.help(context.chinese).search(clean).answer == nil {
            think("think.intent", t("think.intent.refine"))
            await refineInterview(draftID, followUp: clean, modelContext: modelContext)
            return
        }

        think("think.intent", intentLabel(intent.id))
        if intent.id == "open_item" {
            openItem(clean, agent: agent, interviews: interviews, bases: bases, context)
            return
        }
        if intent.id == "kb_create", let modelContext {
            draftKnowledgeBase(clean, modelContext: modelContext)
            return
        }
        if intent.id == "kb_add_text" || (intent.id == "ai_import" && shortRequest) {
            // "把刚刚的pdf加入 X 知识库" with no file: the file has to come through 📎.
            if JomiPhase3.refersToFile(clean) {
                think("think.noFile")
                addJomi(JomiMessage(text: t(context.hasAI ? "kbImport.needFile" : "kbImport.needFileOffline"),
                                    actions: ["open_page:knowledge"], mood: JomiMood.listen.rawValue))
                return
            }
            if intent.id == "kb_add_text", let modelContext {
                await draftKnowledgeText(clean, context: context, modelContext: modelContext)
                return
            }
        }
        if context.hasAI, intent.id == "ai_coach", let modelContext {
            await coach(clean, context: context, modelContext: modelContext)
            return
        }
        if context.hasAI, intent.id == "ai_add_interview", let modelContext {
            await draftInterview(clean, context: context, modelContext: modelContext)
            return
        }
        if context.hasAI, intent.id == "ai_company_info", let modelContext {
            await draftCompanyInfo(clean, modelContext: modelContext)
            return
        }
        if context.hasAI, intent.id == "help", let modelContext {
            await chat(clean, context: context, agent: agent, modelContext: modelContext)
            return
        }
        if intent.setting != nil { think("think.setting") }
        if intent.id == "help" { thinkHelp(clean, agent: agent, chinese: context.chinese) }
        let reply = await Task.detached(priority: .userInitiated) { agent.respond(clean, context) }.value
        addJomi(reply)
    }

    private func intentLabel(_ id: String) -> String {
        let key = id.hasPrefix("setting_") ? "think.intent.setting" : "think.intent." + id
        return agent?.bundle.strings.has(key) == true ? t(key) : t("think.intent.help")
    }

    private func thinkHelp(_ text: String, agent: JomiAgent, chinese: Bool) {
        if let article = agent.help(chinese).search(text).answer { think("think.help", article.title) }
        else { think("think.helpNone") }
    }

    // MARK: - Thinking steps

    private func beginThinking() {
        thinkingSteps = []
        thinkStarted = Date()
    }

    private func think(_ key: String, _ args: String...) {
        guard thinkStarted != nil, let agent else { return }
        let step = agent.bundle.strings.get(key, chinese: chinese, args)
        if thinkingSteps.last != step { thinkingSteps.append(step) }
        scrollToken += 1
    }

    /// One model call, shown as two thinking steps.
    private func askAI(config: APIConfig, systemPrompt: String, question: String, maxTokens: Int) async throws -> String {
        think("think.askAI")
        let asked = Date()
        let raw = try await AIService.callAIModel(config: config, systemPrompt: systemPrompt, question: question, maxTokens: maxTokens)
        think("think.aiDone", String(format: "%.1f", Date().timeIntervalSince(asked)))
        return raw
    }

    /// The newest card among Jomi's last few messages that still waits for its button.
    private func openDraftCard() -> JomiCard? {
        messages.dropLast().suffix(8).reversed().compactMap(\.card).first { $0.state == .draft }
    }

    private func confirmLabel(_ card: JomiCard) -> String {
        switch card.kind {
        case .feedback: t("feedback.send")
        case .interview: t("interview.confirm")
        case .kbImport: t("kb.confirmImport")
        case .companyInfo: t("company.confirm")
        case .kbText: t("kbText.confirm")
        case .kbCreate: t("kbCreate.confirm")
        case .prepare: t("prepare.ok")
        }
    }

    // MARK: - Open an interview or a knowledge base by name

    private func interviewSummaries(_ interviews: [ScheduledInterview]) -> [JomiInterviewSummary] {
        interviews.map { JomiInterviewSummary(id: $0.id.uuidString, company: $0.company, role: $0.role, startAt: $0.startAt) }
    }

    /// "帮我看看百度的面试" / "打开 data analysis 知识库": goes there (navigation only, nothing is changed).
    private func openItem(_ text: String, agent: JomiAgent, interviews: [ScheduledInterview], bases: [KnowledgeBase], _ context: JomiContext) {
        let summaries = bases.map { JomiKnowledgeSummary(id: $0.id.uuidString, name: $0.name, description: $0.desc) }
        guard let target = JomiPhase3.openTarget(text, interviews: interviewSummaries(interviews), knowledgeBases: summaries, now: .now) else {
            thinkHelp(text, agent: agent, chinese: context.chinese)
            addJomi(agent.respond(text, context))
            return
        }
        if target.kind == "kb" {
            guard let id = target.id, let kb = bases.first(where: { $0.id.uuidString == id }) else {
                think("think.noMatch"); think("think.navigate")
                pendingAction = "open_page:knowledge"
                addJomi(JomiMessage(text: t("open.noKb"), actions: ["open_page:knowledge"]))
                return
            }
            think("think.matchKb", kb.name); think("think.navigate")
            let action = "open_kb:" + kb.id.uuidString
            pendingAction = action
            addJomi(JomiMessage(text: t("open.kb", kb.name), actions: [action], mood: JomiMood.success.rawValue))
            return
        }
        guard let id = target.id, let interview = interviews.first(where: { $0.id.uuidString == id }) else {
            think("think.noMatch"); think("think.navigate")
            pendingAction = "open_page:schedule"
            addJomi(JomiMessage(text: t("open.noInterview"), actions: ["open_page:schedule"]))
            return
        }
        linkedInterviewID = interview.id.uuidString
        let title = JomiContextBuilder.title(interview)
        think("think.matchInterview", title); think("think.navigate")
        let action = "open_interview:" + interview.id.uuidString
        pendingAction = action
        addJomi(JomiMessage(text: t("open.interview", title), actions: [action],
                            suggestions: context.hasAI ? [JomiSuggestion(label: t("coach.ask"), query: t("coach.ask"))] : [],
                            mood: JomiMood.success.rawValue))
    }

    private func draftCompanyInfo(_ source: String, modelContext: ModelContext) async {
        guard let id = linkedInterviewID.flatMap(UUID.init(uuidString:)),
              let interview = try? modelContext.fetch(FetchDescriptor<ScheduledInterview>()).first(where: { $0.id == id }) else {
            addJomi(JomiMessage(text: t("prepare.none"))); isThinking = false; return
        }
        let combined = source + "\n" + interview.jobDescription
        guard let match = combined.range(of: #"https?://[^\s<>()]+"#, options: .regularExpression),
              let url = JomiPhase3.explicitHTTPSURL(String(combined[match])) else {
            addJomi(JomiMessage(text: t("company.websiteNeeded"))); isThinking = false; return
        }
        think("think.focus", JomiContextBuilder.title(interview))
        think("think.askAI")
        do {
            let markdown = try await WebsiteResearchService.researchCompany(
                from: url, config: AIService.config(from: modelContext),
                answerLanguage: AppLanguage.current == .chinese ? .chinese : .english)
            addJomi(JomiMessage(text: t("company.source", url), card: JomiCard(
                kind: .companyInfo, interviewId: id.uuidString, interviewTitle: "\(interview.company) · \(interview.role)",
                companyInfoMarkdown: markdown, sourceURL: url), mood: JomiMood.listen.rawValue))
        } catch {
            addJomi(JomiMessage(text: error.localizedDescription, mood: JomiMood.oops.rawValue))
        }
        isThinking = false
    }

    private func draftInterview(_ source: String, context: JomiContext, modelContext: ModelContext) async {
        do {
            let bases = (try? modelContext.fetch(FetchDescriptor<KnowledgeBase>())) ?? []
            let summaries = bases.map { JomiKnowledgeSummary(id: $0.id.uuidString, name: $0.name, description: $0.desc) }
            let config = AIService.config(from: modelContext)
            let raw = try await askAI(
                config: config,
                systemPrompt: JomiPhase3.interviewSystemPrompt(now: .now, timeZone: .current, knowledgeBases: summaries),
                question: String(source.prefix(30_000)), maxTokens: 1400)
            let draft = try JomiPhase3.parseInterview(raw, validKnowledgeBaseIDs: Set(summaries.map(\.id)))
            addJomi(interviewDraftMessage(draft, source: source, updated: false, modelContext: modelContext))
        } catch {
            addJomi(JomiMessage(text: t("interview.parseFailed", error.localizedDescription), mood: JomiMood.oops.rawValue))
        }
        isThinking = false
    }

    /// A draft card, asking for what is still missing ("还差：公司、具体日期和时间").
    private func interviewDraftMessage(_ draft: JomiInterviewDraft, source: String, updated: Bool, modelContext: ModelContext) -> JomiMessage {
        let interviews = (try? modelContext.fetch(FetchDescriptor<ScheduledInterview>())) ?? []
        let conflict = draft.parsedStartAt.map { ScheduleLogic.hasConflict(start: $0, interviews: interviews) } ?? false
        let missing = JomiPhase3.missingInterviewFields(draft)
        let text = missing.isEmpty
            ? t(updated ? "interview.updated" : "interview.draftTitle")
            : t("interview.missing", missing.map { t("field." + $0) }.joined(separator: chinese ? "、" : ", "))
        return JomiMessage(text: text, card: JomiCard(kind: .interview, interviewDraft: draft, hasConflict: conflict,
                                                      draftSource: String(source.prefix(20_000))),
                           mood: JomiMood.listen.rawValue)
    }

    /// The id of Jomi's last message when it carries an interview draft that is still a draft.
    private func openInterviewDraftID() -> String? {
        // The user's new message is already the last one; look at the reply before it.
        guard messages.count >= 2 else { return nil }
        let previous = messages[messages.count - 2]
        guard !previous.isUser, let card = previous.card, card.kind == .interview, card.state == .draft else { return nil }
        return previous.id
    }

    private func refineInterview(_ messageID: String, followUp: String, modelContext: ModelContext) async {
        defer { isThinking = false }
        guard let card = messages.first(where: { $0.id == messageID })?.card, let current = card.interviewDraft else { return }
        do {
            let bases = (try? modelContext.fetch(FetchDescriptor<KnowledgeBase>())) ?? []
            let summaries = bases.map { JomiKnowledgeSummary(id: $0.id.uuidString, name: $0.name, description: $0.desc) }
            let source = card.draftSource ?? ""
            let raw = try await askAI(
                config: AIService.config(from: modelContext),
                systemPrompt: JomiPhase3.interviewSystemPrompt(now: .now, timeZone: .current, knowledgeBases: summaries),
                question: JomiPhase3.interviewFollowUpPrompt(previousSource: source, draft: current, followUp: followUp), maxTokens: 1400)
            let draft = try JomiPhase3.parseInterview(raw, validKnowledgeBaseIDs: Set(summaries.map(\.id)))
            updateCard(messageID) { $0.state = .cancelled }   // replaced by the updated draft below
            addJomi(interviewDraftMessage(draft, source: source + "\n" + followUp, updated: true, modelContext: modelContext))
        } catch {
            addJomi(JomiMessage(text: t("interview.parseFailed", error.localizedDescription), mood: JomiMood.oops.rawValue))
        }
    }

    /// The newest file-import card among Jomi's last few messages, while it is still a draft.
    private func openImportCardID() -> String? {
        messages.dropLast().suffix(12).last { $0.card?.kind == .kbImport && $0.card?.state == .draft }?.id
    }

    private func retargetImport(_ messageID: String, target: JomiKnowledgeTarget, bases: [KnowledgeBase]) {
        let name = target.id.flatMap { id in bases.first { $0.id.uuidString == id }?.name } ?? target.newName ?? ""
        guard !name.isEmpty else { addJomi(JomiMessage(text: t("kbText.needName"))); return }
        think(target.id == nil ? "think.newKb" : "think.matchKb", name)
        updateCard(messageID) { card in
            if let plan = card.importPlan { card.importPlan = JomiPhase3.retargetPlan(plan, to: target) }
        }
        addJomi(JomiMessage(text: t("kbImport.retargeted", name), mood: JomiMood.listen.rawValue))
    }

    // MARK: - New knowledge base

    private func draftKnowledgeBase(_ text: String, modelContext: ModelContext) {
        let split = JomiPhase3.splitKnowledgeText(text)
        let name = JomiPhase3.knowledgeBaseNameToCreate(split.request)
        let bases = (try? modelContext.fetch(FetchDescriptor<KnowledgeBase>())) ?? []
        let existing = name.isEmpty ? nil : bases.first { $0.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(name) == .orderedSame }
        // "新建一个知识库叫 Go：" followed by content: one card that creates it and adds the content.
        if split.request != text.trimmingCharacters(in: .whitespacesAndNewlines), JomiPhase3.hasKnowledgeContent(split.content) {
            let content = String(split.content.prefix(50_000))
            addJomi(JomiMessage(text: t("kbText.intro"), card: JomiCard(
                kind: .kbText,
                kbTargetId: existing?.id.uuidString, kbNewName: existing == nil ? name : nil,
                kbEntryTitle: JomiPhase3.knowledgeEntryTitle(content), kbEntryContent: content),
                mood: JomiMood.listen.rawValue))
            return
        }
        if let existing {
            think("think.matchKb", existing.name)
            addJomi(JomiMessage(text: t("kbCreate.exists", existing.name), actions: ["open_kb:" + existing.id.uuidString]))
            return
        }
        if !name.isEmpty { think("think.newKb", name) }
        addJomi(JomiMessage(text: t("kbCreate.intro"), card: JomiCard(kind: .kbCreate, kbNewName: name, kbDescription: ""),
                            mood: JomiMood.listen.rawValue))
    }

    /// Returns a hint to show on the card, or nil when the knowledge base was created.
    @discardableResult
    func confirmKnowledgeBase(_ messageID: String, modelContext: ModelContext) -> String? {
        guard let card = messages.first(where: { $0.id == messageID })?.card, card.state == .draft else { return nil }
        let name = (card.kbNewName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return t("kbCreate.needName") }
        let bases = (try? modelContext.fetch(FetchDescriptor<KnowledgeBase>())) ?? []
        if bases.contains(where: { $0.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(name) == .orderedSame }) {
            return t("kbCreate.exists", name)
        }
        let description = (card.kbDescription ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        modelContext.insert(KnowledgeBase(name: name, desc: description))
        do {
            try modelContext.save()
            updateCard(messageID) { $0.state = .done }
            addJomi(JomiMessage(text: t("kbCreate.done", name), actions: ["open_page:knowledge"], mood: JomiMood.success.rawValue))
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - Online chat

    /// Online answer for what no rule covers: a confident help article is still answered offline; otherwise the model
    /// sees the recent chat, the closest help articles and interview titles. Falls back to the offline answer on error.
    private func chat(_ text: String, context: JomiContext, agent: JomiAgent, modelContext: ModelContext) async {
        defer { isThinking = false }
        let search = agent.help(context.chinese).search(text)
        if let article = search.answer {
            think("think.help", article.title)
            addJomi(agent.articleMessage(article, context))
            return
        }
        let history = messages.dropLast().suffix(12).map { message in
            JomiChatTurn(role: message.isUser ? "user" : "jomi",
                         text: message.text + (message.card.map { " (the app showed a \($0.kind.rawValue) card here, status: \($0.state.rawValue))" } ?? ""))
        }
        if let first = search.suggestions.first { think("think.help", first.title) } else { think("think.helpNone") }
        if !history.isEmpty { think("think.memory", String(history.count)) }
        if let focus = context.linked { think("think.focus", focus.title) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let input = JomiChatInput(
            message: text, now: .now, linkedInterview: context.linked?.title,
            upcomingInterviews: context.upcoming.map { $0.title + " · " + formatter.string(from: $0.startAt) },
            help: search.suggestions.prefix(3).map { JomiHelpExcerpt(title: $0.title, text: $0.body) },
            history: Array(history))
        do {
            let raw = try await askAI(config: AIService.config(from: modelContext),
                                                      systemPrompt: JomiPhase3.chatSystemPrompt(chinese: context.chinese),
                                                      question: JomiPhase3.chatUserPrompt(input), maxTokens: 900)
            let answer = JomiPhase3.cleanChatReply(raw)
            guard !answer.isEmpty else { addJomi(agent.answerHelp(text, context)); return }
            addJomi(JomiMessage(text: answer, source: t("source.ai"),
                                suggestions: search.suggestions.prefix(3).map { JomiSuggestion(label: $0.title, articleId: $0.id) }))
        } catch {
            addJomi(agent.answerHelp(text, context))
        }
    }

    // MARK: - Online / offline and settings

    /// Switches Jomi online or offline (header label, or a button Jomi offered).
    func setMode(_ value: String) {
        guard let agent else { return }
        if value == "online", !hasAI {
            addJomi(JomiMessage(text: t("mode.needsAPI"), actions: ["open_settings:api"]))
            return
        }
        offline = value == "offline"
        addJomi(agent.settingApplied("jomi", isOnline ? "online" : "offline", settingsContext()))
    }

    /// Current values of the settings Jomi may change. Defaults match the Settings page's @AppStorage defaults.
    func currentSettings() -> [String: String] {
        let defaults = UserDefaults.standard
        let capture = defaults.object(forKey: AppPreferenceKey.hiddenFromScreenCapture) as? Bool ?? true
        return [
            "jomi": isOnline ? "online" : "offline",
            "capture": capture ? "on" : "off",
            "dock": defaults.bool(forKey: AppPreferenceKey.hideDockIcon) ? "on" : "off",
            "theme": AppThemeMode.current == .light ? "light" : "dark",
            "language": chinese ? "zh" : "en",
        ]
    }

    /// Enough context for setting replies (language, platform, current values).
    private func settingsContext() -> JomiContext {
        var context = JomiContext()
        context.chinese = chinese
        context.hasAI = isOnline
        context.aiConfigured = hasAI
        context.platform = "macos"
        context.settings = currentSettings()
        return context
    }

    /// A setting the user confirmed with a button. The Settings page reads the same UserDefaults keys (@AppStorage).
    private func applySetting(_ key: String, _ value: String) {
        guard let agent, agent.isValidSetting(key, value) else { return }
        let defaults = UserDefaults.standard
        switch key {
        case "jomi":
            setMode(value)
            return
        case "capture":
            defaults.set(value == "on", forKey: AppPreferenceKey.hiddenFromScreenCapture)
        case "dock":
            defaults.set(value == "on", forKey: AppPreferenceKey.hideDockIcon)
        case "theme":
            defaults.set(value == "light" ? AppThemeMode.light.rawValue : AppThemeMode.dark.rawValue, forKey: AppPreferenceKey.themeMode)
        case "language":
            defaults.set(value == "zh" ? AppLanguage.chinese.rawValue : AppLanguage.english.rawValue, forKey: AppPreferenceKey.language)
        default:
            return
        }
        // Read back after the change: a language switch answers in the new language.
        addJomi(agent.settingApplied(key, value, settingsContext()))
    }

    // MARK: - Pasted text → knowledge base

    private func draftKnowledgeText(_ text: String, context: JomiContext, modelContext: ModelContext) async {
        defer { isThinking = false }
        let split = JomiPhase3.splitKnowledgeText(text)
        guard JomiPhase3.hasKnowledgeContent(split.content) else {
            addJomi(JomiMessage(text: t("kbText.empty"), actions: ["open_page:knowledge"]))
            return
        }
        let content = String(split.content.prefix(50_000))
        let bases = (try? modelContext.fetch(FetchDescriptor<KnowledgeBase>())) ?? []
        let summaries = bases.map { JomiKnowledgeSummary(id: $0.id.uuidString, name: $0.name, description: $0.desc) }
        let title = JomiPhase3.knowledgeEntryTitle(content)
        var target = JomiPhase3.matchKnowledgeBase(split.request, knowledgeBases: summaries)
        var recommended = false
        if target == nil, context.hasAI {
            // Online: let the model pick from the knowledge-base names (it sees the title and the first 1,500 characters).
            let preview = JomiImportFilePreview(id: "text", fileName: title, excerpt: content)
            if let raw = try? await askAI(config: AIService.config(from: modelContext),
                                                          systemPrompt: JomiPhase3.importSystemPrompt(knowledgeBases: summaries),
                                                          question: JomiPhase3.filePrompt([preview]), maxTokens: 600),
               let plan = try? JomiPhase3.parseImportPlan(raw, files: [preview], validKnowledgeBaseIDs: Set(summaries.map(\.id))),
               let assignment = plan.assignments.first {
                target = JomiKnowledgeTarget(id: assignment.targetKnowledgeBaseID, newName: assignment.newKnowledgeBaseName)
                recommended = true
            }
        }
        let linkedID = linkedInterviewID.flatMap(UUID.init(uuidString:))
        let linked = linkedID.flatMap { id in (try? modelContext.fetch(FetchDescriptor<ScheduledInterview>()))?.first { $0.id == id } }
        if target == nil {
            let fallback = linked?.knowledgeBaseIds.lazy.compactMap { id in bases.first { $0.id == id } }.first ?? bases.first
            target = JomiKnowledgeTarget(id: fallback?.id.uuidString, newName: fallback == nil ? "" : nil)
        }
        if let name = target?.id.flatMap({ id in bases.first { $0.id.uuidString == id }?.name }) ?? target?.newName, !name.isEmpty {
            think(target?.id == nil ? "think.newKb" : "think.matchKb", name)
        }
        addJomi(JomiMessage(text: t("kbText.intro"), card: JomiCard(
            kind: .kbText,
            kbTargetId: target?.id, kbNewName: target?.newName ?? "", kbEntryTitle: title, kbEntryContent: content,
            kbRecommended: recommended), mood: JomiMood.listen.rawValue))
    }

    /// Returns a hint to show on the card, or nil when the text was added.
    @discardableResult
    func confirmKnowledgeText(_ messageID: String, modelContext: ModelContext) -> String? {
        guard let card = messages.first(where: { $0.id == messageID })?.card, card.state == .draft else { return nil }
        let content = (card.kbEntryContent ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return t("kbText.empty") }
        let bases = (try? modelContext.fetch(FetchDescriptor<KnowledgeBase>())) ?? []
        var base = card.kbTargetId.flatMap(UUID.init(uuidString:)).flatMap { id in bases.first { $0.id == id } }
        if base == nil {
            let name = (card.kbNewName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return t("kbText.needName") }
            base = bases.first { $0.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(name) == .orderedSame }
            if base == nil {
                let created = KnowledgeBase(name: name, desc: "")
                modelContext.insert(created)
                base = created
            }
        }
        guard let base else { return nil }
        let title = (card.kbEntryTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = KnowledgeEntry(title: title.isEmpty ? JomiPhase3.knowledgeEntryTitle(content) : title,
                                   content: content, source: "jomi", isEnabled: true, knowledgeBase: base)
        entry.kindRaw = KnowledgeEntryKind.material
        modelContext.insert(entry)
        base.entries.append(entry)
        base.updatedAt = .now
        do {
            try modelContext.save()
            updateCard(messageID) { $0.state = .done }
            addJomi(JomiMessage(text: t("kbText.done", base.name), actions: ["open_page:knowledge"], mood: JomiMood.success.rawValue))
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - Interview advice (online)

    private func coach(_ question: String, context: JomiContext, modelContext: ModelContext) async {
        defer { isThinking = false }
        let linkedID = linkedInterviewID.flatMap(UUID.init(uuidString:))
        let interview = linkedID.flatMap { id in (try? modelContext.fetch(FetchDescriptor<ScheduledInterview>()))?.first { $0.id == id } }
        // No linked interview: a pasted job description is enough; a short question is not.
        if interview == nil, question.count < 60 {
            addJomi(JomiMessage(text: t("coach.needInterview"), actions: ["open_page:schedule"]))
            return
        }
        if let interview { think("think.focus", JomiContextBuilder.title(interview)) }
        let all = (try? modelContext.fetch(FetchDescriptor<KnowledgeBase>())) ?? []
        var bases = interview.map { item in all.filter { item.knowledgeBaseIds.contains($0.id) } } ?? all
        if bases.isEmpty { bases = all }
        let input = JomiCoachInput(
            question: question, company: interview?.company ?? "", role: interview?.role ?? "", round: interview?.round ?? "",
            jobDescription: interview?.jobDescription ?? question, companyInfo: interview?.companyInfo ?? "",
            knowledgeBases: bases.map { JomiCoachKnowledge(name: $0.name, description: $0.desc, skills: $0.skills) })
        do {
            let raw = try await askAI(config: AIService.config(from: modelContext),
                                                      systemPrompt: JomiPhase3.coachSystemPrompt(chinese: context.chinese),
                                                      question: JomiPhase3.coachUserPrompt(input), maxTokens: 1600)
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw NSError(domain: "Jomi", code: 3, userInfo: [NSLocalizedDescriptionKey: context.chinese ? "模型没有返回内容" : "The model returned nothing"]) }
            addJomi(JomiMessage(text: text, source: t("coach.source"), actions: ["open_page:interview"]))
        } catch {
            addJomi(JomiMessage(text: t("coach.failed", error.localizedDescription), mood: JomiMood.oops.rawValue))
        }
    }

    func showArticle(id: String, label: String, _ context: JomiContext) {
        add(.user(label))
        if let message = agent?.article(id: id, context) { addJomi(message) }
    }

    func choose(_ suggestion: JomiSuggestion, _ context: JomiContext) {
        if let id = suggestion.articleId {
            showArticle(id: id, label: suggestion.label, context)
        } else if let query = suggestion.query {
            send(query, context)
        }
    }

    func run(_ action: String, from message: JomiMessage, _ context: JomiContext) {
        if let setting = JomiAgent.parseSettingAction(action) {
            applySetting(setting.key, setting.value)
            return
        }
        switch action {
        case "feedback_draft", "feedback_report":
            if let agent { addJomi(agent.feedbackDraft(message.feedbackPrefill ?? "", context)) }
        default:
            pendingAction = action
        }
    }

    // MARK: - Cards

    func updateCard(_ messageID: String, _ change: (inout JomiCard) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }), var card = messages[index].card else { return }
        change(&card)
        messages[index].card = card
        save()
    }

    func submitFeedback(_ messageID: String) {
        guard let card = messages.first(where: { $0.id == messageID })?.card, card.state == .draft || card.state == .failed else { return }
        guard !card.issue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            addJomi(JomiMessage(text: t("feedback.empty")))
            return
        }
        #if os(macOS)
        updateCard(messageID) { $0.state = .sending }
        Task {
            do {
                // Only here, after the user clicked "Send", does anything leave the device.
                let record = try await SupportLogUploader.submitFeedback(issue: card.issue, includeLogs: card.includeLogs)
                updateCard(messageID) {
                    $0.state = .sent
                    $0.resultCode = record.code
                }
                addJomi(JomiMessage(text: t("feedback.sent", "`" + record.code + "`"), actions: ["open_settings:feedback"], mood: JomiMood.success.rawValue))
            } catch {
                updateCard(messageID) { $0.state = .failed }
                addJomi(JomiMessage(text: t("feedback.failed", error.localizedDescription), mood: JomiMood.oops.rawValue))
            }
        }
        #else
        pendingAction = "open_settings:feedback"
        #endif
    }

    func cancelCard(_ messageID: String) {
        updateCard(messageID) { $0.state = .cancelled }
        addJomi(JomiMessage(text: t("feedback.cancelled")))
    }

    func confirmPrepare(_ messageID: String, validIDs: Set<UUID>) {
        guard let card = messages.first(where: { $0.id == messageID })?.card,
              let id = card.interviewId.flatMap(UUID.init(uuidString:)), validIDs.contains(id) else {
            updateCard(messageID) { $0.state = .cancelled }
            return
        }
        updateCard(messageID) { $0.state = .done }
        pendingPrepareID = id
        addJomi(JomiMessage(text: t("prepare.done", card.interviewTitle ?? ""), mood: JomiMood.success.rawValue))
    }

    func confirmInterview(_ messageID: String, modelContext: ModelContext) {
        guard let card = messages.first(where: { $0.id == messageID })?.card,
              card.state == .draft, let draft = card.interviewDraft,
              draft.canCreate, let start = draft.parsedStartAt else { return }
        let ids = draft.recommendedKnowledgeBaseIDs.compactMap(UUID.init(uuidString:))
        let interview = ScheduledInterview(
            company: draft.company, role: draft.role, round: draft.round, startAt: start,
            mode: draft.mode == "offline" ? .offline : .online, location: draft.location,
            knowledgeBaseIds: ids, jobDescription: draft.jobDescription,
            calendarSyncEnabled: card.calendarSync, createdBy: .jomi)
        modelContext.insert(interview)
        do {
            try modelContext.save()
            UserDefaults.standard.set(interview.id.uuidString, forKey: AppPreferenceKey.currentScheduledInterviewId)
            followCurrentInterview(interview.id.uuidString)
            updateCard(messageID) { $0.state = .done }
            addJomi(JomiMessage(text: t("interview.created"), actions: ["open_page:schedule", "open_page:interview"],
                                suggestions: isOnline ? [JomiSuggestion(label: t("coach.ask"), query: t("coach.ask"))] : [],
                                mood: JomiMood.success.rawValue))
            if card.calendarSync {
                let bases = (try? modelContext.fetch(FetchDescriptor<KnowledgeBase>())) ?? []
                let names = bases.filter { ids.contains($0.id) }.map(\.name)
                Task { try? await CalendarSyncService.shared.sync(interview, knowledgeBaseNames: names); try? modelContext.save() }
            }
        } catch {
            modelContext.delete(interview)
            updateCard(messageID) { $0.state = .failed }
            addJomi(JomiMessage(text: error.localizedDescription, mood: JomiMood.oops.rawValue))
        }
    }

    func confirmCompanyInfo(_ messageID: String, modelContext: ModelContext) {
        guard let card = messages.first(where: { $0.id == messageID })?.card,
              card.state == .draft, let id = card.interviewId.flatMap(UUID.init(uuidString:)),
              let markdown = card.companyInfoMarkdown, let source = card.sourceURL,
              let interview = try? modelContext.fetch(FetchDescriptor<ScheduledInterview>()).first(where: { $0.id == id }) else { return }
        interview.companyInfo = markdown + "\n\n" + t("company.source", source)
        interview.updatedAt = .now
        try? modelContext.save()
        updateCard(messageID) { $0.state = .done }
        addJomi(JomiMessage(text: t("company.saved"), mood: JomiMood.success.rawValue))
    }

    func planKnowledgeImport(_ urls: [URL], modelContext: ModelContext) async {
        guard !urls.isEmpty else { return }
        isThinking = true
        defer { isThinking = false }
        beginThinking()
        think("think.intent", t("think.intent.file"))
        do {
            var previews: [JomiImportFilePreview] = []
            var contents: [String: (name: String, text: String)] = [:]
            for url in urls {
                let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
                let text = try DocumentTextImporter.extractText(from: url, maxCharacters: 200_000)
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let id = UUID().uuidString
                let name = url.lastPathComponent
                previews.append(.init(id: id, fileName: name, excerpt: String(text.prefix(1500))))
                contents[id] = (name, text)
            }
            guard !previews.isEmpty else { throw NSError(domain: "JomiPhase3", code: 2, userInfo: [NSLocalizedDescriptionKey: L.t("No readable text was found in this file.")]) }
            think("think.readFiles", String(previews.count))
            let bases = (try? modelContext.fetch(FetchDescriptor<KnowledgeBase>())) ?? []
            let summaries = bases.map { JomiKnowledgeSummary(id: $0.id.uuidString, name: $0.name, description: $0.desc) }
            let raw = try await askAI(config: AIService.config(from: modelContext),
                systemPrompt: JomiPhase3.importSystemPrompt(knowledgeBases: summaries),
                question: JomiPhase3.filePrompt(previews), maxTokens: 1600)
            let plan = try JomiPhase3.parseImportPlan(raw, files: previews, validKnowledgeBaseIDs: Set(summaries.map(\.id)))
            var seen = Set<String>()
            for item in plan.assignments {
                if let id = item.targetKnowledgeBaseID, let name = summaries.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame })?.name {
                    if seen.insert(name).inserted { think("think.matchKb", name) }
                } else if let name = item.newKnowledgeBaseName, seen.insert(name).inserted {
                    think("think.newKb", name)
                }
            }
            pendingImportContents.merge(contents) { _, new in new }
            addJomi(JomiMessage(text: t("kb.localNotice"), card: JomiCard(kind: .kbImport, importFiles: previews, importPlan: plan), mood: JomiMood.listen.rawValue))
        } catch {
            addJomi(JomiMessage(text: error.localizedDescription, mood: JomiMood.oops.rawValue))
        }
    }

    func confirmKnowledgeImport(_ messageID: String, modelContext: ModelContext) {
        guard let card = messages.first(where: { $0.id == messageID })?.card, card.state == .draft,
              let plan = card.importPlan else { return }
        let existing = (try? modelContext.fetch(FetchDescriptor<KnowledgeBase>())) ?? []
        var byID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id.uuidString, $0) })
        var resumes: [(KnowledgeEntry, KnowledgeBase)] = []
        for item in plan.assignments {
            guard let content = pendingImportContents[item.fileID] else { continue }
            let base: KnowledgeBase
            if let id = item.targetKnowledgeBaseID, let found = byID[id] { base = found }
            else {
                base = KnowledgeBase(name: item.newKnowledgeBaseName ?? L.t("Knowledge Base"), desc: item.summary)
                modelContext.insert(base); byID[base.id.uuidString] = base
            }
            let entry = KnowledgeEntry(title: content.name, content: content.text, source: "file:\(content.name)", isEnabled: true, knowledgeBase: base)
            entry.kindRaw = KnowledgeAssistant.looksLikeResume(fileName: content.name, text: content.text) ? KnowledgeEntryKind.resume : KnowledgeEntryKind.material
            modelContext.insert(entry); base.entries.append(entry); base.updatedAt = .now
            if entry.kindRaw == KnowledgeEntryKind.resume { resumes.append((entry, base)) }
            pendingImportContents[item.fileID] = nil
        }
        do {
            try modelContext.save(); updateCard(messageID) { $0.state = .done }
            addJomi(JomiMessage(text: "✅ " + t("kb.confirmImport"), actions: ["open_page:knowledge"], mood: JomiMood.success.rawValue))
            let config = AIService.config(from: modelContext)
            for (entry, base) in resumes { Task { await enrichImportedResume(entry, base: base, config: config, modelContext: modelContext) } }
        } catch {
            updateCard(messageID) { $0.state = .failed }; addJomi(JomiMessage(text: error.localizedDescription, mood: JomiMood.oops.rawValue))
        }
    }

    private func enrichImportedResume(_ entry: KnowledgeEntry, base: KnowledgeBase, config: APIConfig, modelContext: ModelContext) async {
        guard let markdown = try? await KnowledgeAssistant.resumeToMarkdown(entry.content, config: config) else { return }
        entry.content = markdown
        if let digest = try? await KnowledgeAssistant.digestResume(markdown, config: config) {
            entry.summary = digest.summary; base.skills = KnowledgeAssistant.normalizeSkills(base.skills + digest.skills)
            for project in digest.projects where GitHubProjectImporter.isGitHubURL(project.url) {
                guard !base.entries.contains(where: { KnowledgeAssistant.sameURL($0.source, project.url) }),
                      let info = try? await GitHubProjectImporter.fetch(project.url).first else { continue }
                let projectEntry = KnowledgeEntry(title: info.name, content: GitHubProjectImporter.buildContent(info), source: info.url, knowledgeBase: base)
                projectEntry.kindRaw = KnowledgeEntryKind.project; projectEntry.meta = GitHubProjectImporter.buildMeta(info)
                if let summary = try? await KnowledgeAssistant.summarizeProject(name: info.name, readme: info.readme, description: info.description, config: config) { projectEntry.summary = summary }
                modelContext.insert(projectEntry); base.entries.append(projectEntry)
            }
        }
        entry.updatedAt = .now; base.updatedAt = .now; try? modelContext.save()
    }

    // MARK: - Feedback status

    /// Feedback records as Jomi may see them (code, status, issue; no logs).
    static func feedbackInfo() -> [JomiFeedbackInfo] {
        #if os(macOS)
        return SupportLogUploader.history().map {
            JomiFeedbackInfo(code: $0.code, status: $0.status.rawValue, issue: $0.issue, updatedAt: $0.updatedAt)
        }
        #else
        return []
        #endif
    }

    /// Checks submitted feedback once per launch; a status change shows the red dot.
    func checkFeedbackUpdates() {
        #if os(macOS)
        guard !feedbackChecked else { return }
        feedbackChecked = true
        let before = Dictionary(SupportLogUploader.history().map { ($0.code, $0.status) }, uniquingKeysWith: { first, _ in first })
        guard !before.isEmpty else { return }
        Task {
            let after = await SupportLogUploader.refreshHistory()
            guard let changed = after.first(where: { record in before[record.code].map { $0 != record.status } ?? false }),
                  let agent else { return }
            feedbackUpdate = agent.t("feedback.status.updated", chinese, changed.code, agent.statusLabel(changed.status.rawValue, chinese: chinese))
        }
        #endif
    }

    // MARK: - Messages

    private func addJomi(_ message: JomiMessage) {
        var message = message
        if let started = thinkStarted {
            if let card = message.card, card.kind != .feedback { think("think.card") }
            if !thinkingSteps.isEmpty {
                message.steps = thinkingSteps
                message.thinkSeconds = (Date().timeIntervalSince(started) * 10).rounded() / 10
            }
            thinkStarted = nil
            thinkingSteps = []
        }
        add(message)
        let mood = JomiMood(rawValue: message.mood) ?? .speak
        flash(mood == .speak || mood == .listen ? .speak : mood)
    }

    private func add(_ message: JomiMessage) {
        messages.append(message)
        if messages.count > JomiConversationStore.limit { messages.removeFirst(messages.count - JomiConversationStore.limit) }
        save()
        scrollToken += 1
    }

    private func flash(_ mood: JomiMood) {
        transientMood = mood
        moodTask?.cancel()
        moodTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            transientMood = nil
        }
    }

    private var conversationURL: URL {
        DataStorageManager.currentStoreURL.deletingLastPathComponent().appendingPathComponent("jomi-chat.json")
    }

    private func loadHistoryIfNeeded() {
        guard !historyLoaded else { return }
        historyLoaded = true
        messages = JomiConversationStore.load(conversationURL)
        checkFeedbackUpdates()
    }

    private func save() {
        guard historyLoaded else { return }
        JomiConversationStore.save(conversationURL, messages)
    }

    // MARK: - Loading

    /// shared/help and shared/jomi are copied into the app bundle as folder references (help/, jomi/).
    /// The bundled help, replaced by help downloaded on an earlier run when it is still compatible with this version.
    private static func loadAgent() -> (agent: JomiAgent, updater: JomiContentUpdater)? {
        guard let resources = Bundle.main.resourceURL else { return nil }
        do {
            let bundled = try JomiBundle.load(from: resources)
            guard !bundled.helpZh.isEmpty, !bundled.helpEn.isEmpty else {
                NSLog("[Jomi] no help articles in the app bundle")
                return nil
            }
            let updater = JomiContentUpdater(endpoint: contentEndpoint, cacheDirectory: contentDirectory, bundled: bundled)
            return (makeAgent(updater.loadCached() ?? bundled), updater)
        } catch {
            NSLog("[Jomi] could not load the help bundle: %@", error.localizedDescription)
            return nil
        }
    }

    private static func makeAgent(_ bundle: JomiBundle) -> JomiAgent {
        JomiAgent(bundle: bundle) { texts, asQueries in
            LocalRAGService.sharedCoordinator.value?.embedTexts(texts, asQueries: asQueries)
        }
    }
}

/// Builds what Jomi may know when answering: language, upcoming interviews, feedback status.
/// Never API keys, logs or knowledge-base content.
@MainActor
enum JomiContextBuilder {
    static func title(_ item: ScheduledInterview) -> String {
        [item.company, item.role, item.round]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// Pending interviews from two hours ago on, soonest first.
    static func upcoming(_ interviews: [ScheduledInterview], now: Date = .now) -> [ScheduledInterview] {
        interviews
            .filter { $0.status == .pending && $0.startAt >= now.addingTimeInterval(-2 * 3600) }
            .sorted { $0.startAt < $1.startAt }
    }

    static func make(interviews: [ScheduledInterview], center: JomiCenter) -> JomiContext {
        let now = Date()
        let upcoming = upcoming(interviews, now: now).map {
            JomiInterviewInfo(id: $0.id.uuidString, title: title($0), startAt: $0.startAt)
        }
        let linked = center.linkedInterviewID.flatMap { id in
            interviews.first { $0.id.uuidString.caseInsensitiveCompare(id) == .orderedSame }
        }.map { JomiInterviewInfo(id: $0.id.uuidString, title: title($0), startAt: $0.startAt) }
        var context = JomiContext()
        context.chinese = center.chinese
        context.hasAI = center.isOnline
        context.aiConfigured = center.hasAI
        context.platform = "macos"
        context.settings = center.currentSettings()
        context.unreadErrorCode = center.unreadErrorCode
        context.unreadErrorDetail = center.unreadErrorDetail
        context.linked = linked
        context.upcoming = upcoming
        context.feedback = JomiCenter.feedbackInfo()
        context.now = now
        return context
    }
}
