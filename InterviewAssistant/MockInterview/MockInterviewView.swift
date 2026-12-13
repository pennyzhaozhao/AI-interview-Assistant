import SwiftUI
import SwiftData
import AVFoundation

struct MockInterviewLaunchConfig: Identifiable {
    let id = UUID()
    var role: String
    var jobDescription: String
    var activeKBIds: Set<UUID>
    var scheduledInterviewId: UUID? = nil
    var language: MockInterviewLanguage = .followApp
    var questionCount: Int = 6
}

private enum MockQuestionSource: String, CaseIterable, Identifiable {
    case ai
    case questionBank
    case mixed

    var id: String { rawValue }
}

private enum MockAnswerMode {
    case voice
    case text
}

struct MockInterviewView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Query(sort: \KnowledgeBase.updatedAt, order: .reverse) private var knowledgeBases: [KnowledgeBase]
    @AppStorage(AppPreferenceKey.language) private var language = AppLanguage.english.rawValue

    @State private var role = ""
    @State private var jobDescription = ""
    @State private var selectedKBIds = Set<UUID>()
    @State private var interviewLanguage: MockInterviewLanguage = .followApp
    @State private var questionCount = 6
    @State private var questionSource: MockQuestionSource = .mixed
    @State private var selectedQuestionBankIDs = Set<UUID>()
    @State private var knowledgeBankRatio = 0.5
    @State private var randomOrder = true
    @State private var dynamicFollowUps = true
    @State private var answerMode: MockAnswerMode = .voice
    @State private var session: InterviewSession?
    @State private var questions: [MockQuestionDraft] = []
    @State private var currentIndex = 0
    @State private var answerDraft = ""
    @State private var isGeneratingQuestions = false
    @State private var isEvaluating = false
    @State private var isPreparingNextQuestion = false
    @State private var evaluationRingProgress: CGFloat = 0
    @State private var errorMessage = ""
    @State private var speech = SpeechEngine()
    @State private var questionSpeaker = AVSpeechSynthesizer()
    @FocusState private var answerFocused: Bool
    private let config: MockInterviewLaunchConfig?
    private let onEnd: () -> Void

    init(config: MockInterviewLaunchConfig? = nil, onEnd: @escaping () -> Void = {}) {
        self.config = config
        self.onEnd = onEnd
    }

    private var isCompact: Bool { horizontalSizeClass == .compact }
    private var currentLanguage: AppLanguage { AppLanguage(rawValue: language) ?? .english }
    private var isInterviewing: Bool { session != nil && !questions.isEmpty && currentIndex < questions.count }
    private var progress: Double { questions.isEmpty ? 0 : Double(currentIndex) / Double(questions.count) }
    private var availableQuestionBanks: [(base: KnowledgeBase, entry: KnowledgeEntry, document: QuestionBankDocument)] {
        knowledgeBases
            .filter { selectedKBIds.contains($0.id) }
            .flatMap { base in
                base.entries
                    .filter { $0.isEnabled && $0.kind == KnowledgeEntryKind.questionBank }
                    .map { (base, $0, QuestionBankDocument.decode($0.content)) }
            }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                if isEvaluating {
                    evaluationLoadingPanel
                } else if isInterviewing {
                    interviewPanel
                } else if let session, !session.summaryFeedback.isEmpty {
                    completionPanel(session)
                } else if !errorMessage.isEmpty {
                    errorPanel
                } else if isGeneratingQuestions {
                    loadingPanel
                } else {
                    preparationPanel
                }
            }
            .padding(isCompact ? 16 : 32)
            .padding(.bottom, isCompact ? 120 : 40)
            .frame(maxWidth: 1180, alignment: .center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(mockPageBackground)
        .onAppear {
            if let config {
                role = config.role
                jobDescription = config.jobDescription
                selectedKBIds = config.activeKBIds
                interviewLanguage = config.language
                questionCount = config.questionCount
            } else {
                role = modelContext.setting("last_role")
                jobDescription = modelContext.setting("last_job_description")
                selectedKBIds = Set(knowledgeBases.prefix(2).map(\.id))
                interviewLanguage = .followApp
            }
            selectedQuestionBankIDs = Set(availableQuestionBanks.map { $0.entry.id })
            speech.onRecognizedText = { text in
                Task { @MainActor in
                    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { return }
                    answerDraft = answerDraft.isEmpty ? clean : "\(answerDraft)\n\(clean)"
                }
            }
        }
        .onDisappear {
            speech.stop()
            questionSpeaker.stopSpeaking(at: .immediate)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            Spacer()
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.appPrimary)
                        .frame(width: 52, height: 52)
                    Image(systemName: "mic.fill")
                        .font(.system(size: 23, weight: .semibold))
                        .foregroundStyle(Color.white)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(L.t("Mock Interview"))
                        .font(isCompact ? .appTitleCompact : .appTitle)
                    Text(L.t("Answer with your own voice. AI asks, records, and evaluates after the interview."))
                        .font(.appBody)
                        .foregroundStyle(Color.appMuted)
                }
            }
            Spacer()
            if isInterviewing, let session {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Label(elapsedText(from: session.startedAt, to: context.date), systemImage: "clock")
                        .font(.system(size: 16, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.appMuted)
                }
            }
            endInterviewButton
        }
    }

    private func elapsedText(from start: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private var endInterviewButton: some View {
        Button {
            endInterview()
        } label: {
            Label(L.t("End Interview"), systemImage: "xmark")
                .labelStyle(.titleAndIcon)
        }
        .buttonStyle(AppButtonStyle())
    }

    private var loadingPanel: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text(L.t("Generating..."))
                .font(.appSection)
            Text(L.t("Generating mock interview questions from your role, JD, and selected knowledge bases."))
                .font(.appBody)
                .foregroundStyle(Color.appMuted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 260)
        .premiumCard()
    }

    private var preparationPanel: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                VStack(alignment: .leading, spacing: 7) {
                    Text(L.t("Mock Interview Preparation"))
                        .font(isCompact ? .appTitleCompact : .appTitle)
                    Text(L.t("Configure your questions and start a personalized mock interview."))
                        .font(.appBody)
                        .foregroundStyle(Color.appMuted)
                }
                Spacer()
                StatusPill(text: L.t("Candidate Perspective"), tint: .appPrimary)
            }

            preparationSection(title: L.t("Target Role"), subtitle: L.t("Questions will be tailored to this opportunity."), icon: "briefcase.fill") {
                TextField(L.t("Target role"), text: $role)
                    .textFieldStyle(.plain)
                    .darkField()
            }

            preparationSection(title: L.t("Link Knowledge Bases"), subtitle: L.t("Use multiple enabled knowledge bases to customize this interview."), icon: "externaldrive.fill") {
                VStack(spacing: 9) {
                    ForEach(knowledgeBases) { base in
                        selectionRow(
                            title: base.name,
                            subtitle: "\(base.entries.filter(\.isEnabled).count) \(L.t("sources"))",
                            selected: selectedKBIds.contains(base.id)
                        ) {
                            if selectedKBIds.contains(base.id) {
                                selectedKBIds.remove(base.id)
                            } else {
                                selectedKBIds.insert(base.id)
                            }
                            selectedQuestionBankIDs.formIntersection(Set(availableQuestionBanks.map { $0.entry.id }))
                        }
                    }
                }
            }

            preparationSection(title: L.t("Question Source"), subtitle: L.t("Choose how this interview should build its questions."), icon: "square.stack.3d.up.fill") {
                HStack(spacing: 12) {
                    sourceCard(.ai, title: L.t("AI Generated"), detail: L.t("Create new questions from the role and knowledge."), icon: "sparkles")
                    sourceCard(.questionBank, title: L.t("Q&A Banks"), detail: L.t("Practice the structured questions you prepared."), icon: "books.vertical.fill")
                    sourceCard(.mixed, title: L.t("Mixed"), detail: L.t("Combine prepared questions with fresh AI questions."), icon: "square.stack.3d.up.fill")
                }

                if questionSource != .ai {
                    Divider().overlay(Color.appBorder)
                    HStack {
                        Text(L.t("Select Interview Q&A Banks")).font(.appBodyMedium)
                        Spacer()
                        Text(String(format: L.t("%d selected"), selectedQuestionBankIDs.count))
                            .font(.appCaption)
                            .foregroundStyle(Color.appPrimary)
                    }
                    if availableQuestionBanks.isEmpty {
                        Text(L.t("No enabled structured Q&A banks were found in the linked knowledge bases."))
                            .font(.appBody)
                            .foregroundStyle(Color.appMuted)
                            .padding(.vertical, 12)
                    } else {
                        VStack(spacing: 9) {
                            ForEach(availableQuestionBanks, id: \.entry.id) { item in
                                selectionRow(
                                    title: item.entry.title,
                                    subtitle: "\(item.base.name) · \(item.document.questions.count) \(L.t("main questions"))",
                                    selected: selectedQuestionBankIDs.contains(item.entry.id)
                                ) {
                                    if selectedQuestionBankIDs.contains(item.entry.id) {
                                        selectedQuestionBankIDs.remove(item.entry.id)
                                    } else {
                                        selectedQuestionBankIDs.insert(item.entry.id)
                                    }
                                }
                            }
                        }
                    }

                    HStack {
                        Text(L.t("Question Order")).font(.appBodyMedium)
                        Spacer()
                        Picker("", selection: $randomOrder) {
                            Text(L.t("Random")).tag(true)
                            Text(L.t("Bank Order")).tag(false)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 260)
                    }

                    if questionSource == .mixed {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("\(L.t("Q&A Bank")) \(Int(knowledgeBankRatio * 100))%")
                                    .foregroundStyle(Color.appPrimary)
                                Spacer()
                                Text("\(L.t("AI Generated")) \(100 - Int(knowledgeBankRatio * 100))%")
                                    .foregroundStyle(Color.appMuted)
                            }
                            Slider(value: $knowledgeBankRatio, in: 0.2...0.8, step: 0.1)
                                .tint(Color.appPrimary)
                        }
                    }
                }
            }

            preparationSection(title: L.t("Interview Length"), subtitle: L.t("Choose the number of main questions for this session."), icon: "checklist") {
                HStack(spacing: 12) {
                    ForEach([3, 6, 10, 15], id: \.self) { count in
                        Button {
                            questionCount = count
                        } label: {
                            VStack(spacing: 6) {
                                Text("\(count)").font(.system(size: 30, weight: .bold, design: .rounded))
                                Text(L.t("questions")).font(.appCaption)
                            }
                            .foregroundStyle(questionCount == count ? Color.appPrimary : Color.appText)
                            .frame(maxWidth: .infinity, minHeight: 100)
                            .background(questionCount == count ? Color.appPrimary.opacity(0.1) : Color.appField)
                            .overlay(RoundedRectangle(cornerRadius: 18).stroke(questionCount == count ? Color.appPrimary : Color.appBorder))
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Toggle(isOn: $dynamicFollowUps) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L.t("AI Dynamic Follow-ups")).font(.appBodyMedium)
                        Text(L.t("Ask deeper questions from your answer without using the main-question quota."))
                            .font(.appCaption).foregroundStyle(Color.appMuted)
                    }
                }
                .tint(Color.appPrimary)
                .padding(.top, 8)
            }

            HStack {
                Spacer()
                Button {
                    Task { await startMockInterview() }
                } label: {
                    Label(L.t("Start Mock Interview"), systemImage: "play.fill")
                        .frame(minWidth: 180)
                }
                .buttonStyle(AppButtonStyle(prominent: true))
                .disabled(questionSource != .ai && selectedQuestionBankIDs.isEmpty)
            }
        }
    }

    private func preparationSection<Content: View>(title: String, subtitle: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.appPrimary)
                    .frame(width: 44, height: 44)
                    .background(Color.appPrimary.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.appSection)
                    Text(subtitle).font(.appBody).foregroundStyle(Color.appMuted)
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .premiumCard()
    }

    private func sourceCard(_ source: MockQuestionSource, title: String, detail: String, icon: String) -> some View {
        Button { questionSource = source } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: icon).foregroundStyle(Color.appPrimary)
                    Spacer()
                    Image(systemName: questionSource == source ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(questionSource == source ? Color.appPrimary : Color.appMuted)
                }
                Text(title).font(.appBodyMedium)
                Text(detail).font(.appCaption).foregroundStyle(Color.appMuted).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Color.appText)
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: 142, alignment: .topLeading)
            .background(questionSource == source ? Color.appPrimary.opacity(0.09) : Color.appField)
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(questionSource == source ? Color.appPrimary : Color.appBorder))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func selectionRow(title: String, subtitle: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "questionmark.bubble.fill")
                    .foregroundStyle(Color.appPrimary)
                    .frame(width: 38, height: 38)
                    .background(Color.appPrimary.opacity(0.09))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.appBodyMedium)
                    Text(subtitle).font(.appCaption).foregroundStyle(Color.appMuted)
                }
                Spacer()
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(selected ? Color.appPrimary : Color.appMuted)
            }
            .foregroundStyle(Color.appText)
            .padding(14)
            .background(selected ? Color.appPrimary.opacity(0.07) : Color.appField)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var errorPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(L.t("Mock Interview Failed"), systemImage: "exclamationmark.triangle.fill")
                .font(.appSection)
                .foregroundStyle(Color.appDanger)
            Text(errorMessage)
                .font(.appBody)
                .foregroundStyle(Color.appText)
                .textSelection(.enabled)
            HStack {
                Button {
                    Task { await startMockInterview() }
                } label: {
                    Label(L.t("Retry"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(AppButtonStyle(prominent: true))
                Button(L.t("End Interview")) {
                    endInterview()
                }
                .buttonStyle(AppButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .premiumCard()
    }

    private var evaluationLoadingPanel: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .stroke(Color.appPrimary.opacity(0.16), lineWidth: 12)
                    .frame(width: 118, height: 118)
                Circle()
                    .trim(from: 0, to: evaluationRingProgress)
                    .stroke(
                        Color.appPrimary,
                        style: StrokeStyle(lineWidth: 12, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .frame(width: 118, height: 118)
                Image(systemName: "brain.head.profile")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Color.appPrimary)
            }
            Text(L.t("Generating Interview Evaluation"))
                .font(.appSection)
            Text(L.t("AI is reviewing your answers, scoring each question, and preparing improvement suggestions."))
                .font(.appBody)
                .foregroundStyle(Color.appMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 620)
        }
        .frame(maxWidth: .infinity, minHeight: 360)
        .premiumCard()
        .onAppear {
            evaluationRingProgress = 0
            withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) {
                evaluationRingProgress = 1
            }
        }
        .onDisappear {
            evaluationRingProgress = 0
        }
    }

    @ViewBuilder
    private var interviewPanel: some View {
        if isCompact {
            VStack(alignment: .leading, spacing: 16) {
                progressCard
                questionCard
                answerComposer
                liveTranscriptPanel
                    .frame(minHeight: 320)
            }
        } else {
            HStack(alignment: .top, spacing: 18) {
                interviewProgressRail
                    .frame(width: 220)
                VStack(alignment: .leading, spacing: 18) {
                    questionCard
                    answerComposer
                }
                .frame(maxWidth: .infinity)
                liveTranscriptPanel
                    .frame(width: 270)
            }
            .frame(maxWidth: .infinity, alignment: .top)
        }
    }

    private var interviewProgressRail: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L.t("Interview Progress")).font(.appBodyMedium)
            Text("\(currentIndex + 1) / \(questions.count)")
                .font(.system(size: 28, weight: .bold, design: .rounded))
            ProgressView(value: Double(currentIndex + 1), total: Double(max(questions.count, 1)))
                .tint(Color.appPrimary)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(questions.enumerated()), id: \.element.id) { index, item in
                    HStack(spacing: 9) {
                        Image(systemName: index < currentIndex ? "checkmark.circle.fill" : index == currentIndex ? "circle.inset.filled" : "circle.fill")
                            .foregroundStyle(index < currentIndex ? Color.appGreen : index == currentIndex ? Color.appPrimary : Color.appMuted.opacity(0.4))
                        Text(item.category.isEmpty ? "\(L.t("Question")) \(index + 1)" : item.category)
                            .font(.appCaptionMedium)
                            .foregroundStyle(index == currentIndex ? Color.appPrimary : Color.appMuted)
                            .lineLimit(2)
                    }
                    .padding(.vertical, 7)
                    .padding(.horizontal, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(index == currentIndex ? Color.appPrimary.opacity(0.09) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
            Spacer(minLength: 16)
            Label(L.t("Microphone connected"), systemImage: "mic.fill")
                .font(.appCaption)
                .foregroundStyle(Color.appGreen)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .premiumCard(padding: 18)
    }

    private var liveTranscriptPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(L.t("Live Transcript"), systemImage: "text.page")
                .font(.appSection)
            Divider().overlay(Color.appBorder)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let session {
                        ForEach(session.turns.sorted { $0.createdAt < $1.createdAt }) { turn in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(L.t("AI Interviewer")).font(.appCaptionMedium).foregroundStyle(Color.appPrimary)
                                Text(turn.question).font(.appCaption)
                                Text(L.t("My Answer")).font(.appCaptionMedium).padding(.top, 4)
                                Text(turn.answer).font(.appCaption).foregroundStyle(Color.appMuted)
                            }
                        }
                    }
                    if !answerDraft.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(L.t("My Answer")).font(.appCaptionMedium)
                            Text(answerDraft).font(.appCaption).foregroundStyle(Color.appMuted)
                            if speech.isListening {
                                Label(L.t("Transcribing..."), systemImage: "waveform")
                                    .font(.appCaption).foregroundStyle(Color.appPrimary)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 0)
            Text(L.t("This interview record is saved automatically."))
                .font(.appSmall)
                .foregroundStyle(Color.appMuted)
        }
        .frame(minHeight: 620, maxHeight: .infinity, alignment: .top)
        .premiumCard(padding: 18)
    }

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(L.t("Question")) \(currentIndex + 1) / \(questions.count)")
                    .font(.appBodyMedium)
                Spacer()
                Text("\(Int((Double(currentIndex + 1) / Double(max(questions.count, 1))) * 100))%")
                    .font(.appCaptionMedium)
                    .foregroundStyle(Color.appMuted)
            }
            ProgressView(value: min(1, progress + (questions.isEmpty ? 0 : 1 / Double(questions.count))))
                .tint(Color.appPrimary)
        }
        .premiumCard(padding: 18)
    }

    private var questionCard: some View {
        let question = questions[currentIndex]
        return HStack(alignment: .top, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 28))
                    .foregroundStyle(Color.appPrimary)
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text(L.t("Interviewer"))
                        .font(.appBodyMedium)
                    if !question.category.isEmpty {
                        StatusPill(text: question.category, tint: .appPrimary)
                    }
                }
                Text(question.question)
                    .font(.system(size: isCompact ? 22 : 24, weight: .semibold))
                    .lineSpacing(5)
                    .foregroundStyle(Color.appText)
                    .textSelection(.enabled)
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(hex: "#EEF3FA"))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .premiumCard()
    }

    private var answerComposer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button {
                    answerMode = .voice
                } label: {
                    Label(L.t("Voice Answer"), systemImage: "mic.fill")
                        .padding(.horizontal, 14).frame(height: 38)
                        .background(answerMode == .voice ? Color.appPrimary.opacity(0.12) : Color.clear)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                Button {
                    speech.stop()
                    answerMode = .text
                } label: {
                    Label(L.t("Text Answer"), systemImage: "keyboard")
                        .padding(.horizontal, 14).frame(height: 38)
                        .background(answerMode == .text ? Color.appPrimary.opacity(0.12) : Color.clear)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                Spacer()
                Text(L.t("You can switch answer modes at any time."))
                    .font(.appSmall).foregroundStyle(Color.appMuted)
            }

            if answerMode == .voice {
                VStack(spacing: 16) {
                    Button {
                        Task { await toggleRecording() }
                    } label: {
                        Label(speech.isListening ? L.t("Stop Recording") : L.t("Start Recording"), systemImage: speech.isListening ? "stop.fill" : "mic.fill")
                    }
                    .buttonStyle(AppButtonStyle(prominent: true))
                    Text(speech.isListening ? L.t("Recording and transcribing your answer...") : L.t("Press the microphone when you are ready."))
                        .font(.appCaption).foregroundStyle(Color.appMuted)
                }
                .frame(maxWidth: .infinity, minHeight: 180)
                .background(Color.appPrimary.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 18))
            } else {
                TextEditor(text: $answerDraft)
                    .scrollContentBackground(.hidden)
                    .focused($answerFocused)
                    .frame(minHeight: 180)
                    .darkField()
            }

            HStack {
                Button(L.t("Repeat Question")) { repeatCurrentQuestion() }
                    .buttonStyle(AppButtonStyle())
                Spacer()
                Button {
                    Task { await submitCurrentAnswer() }
                } label: {
                    Label(isPreparingNextQuestion ? L.t("Preparing Next Question...") : (currentIndex == questions.count - 1 ? L.t("Submit Interview") : L.t("Complete Answer")), systemImage: "checkmark")
                }
                .buttonStyle(AppButtonStyle(prominent: true))
                .disabled(answerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isEvaluating || isPreparingNextQuestion)
            }
        }
        .premiumCard()
    }

    private func completionPanel(_ session: InterviewSession) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            evaluationHero(session)
            feedbackBlock(title: L.t("Strengths"), text: session.strengthsText, tint: .appGreen, icon: "checkmark.circle")
            feedbackBlock(title: L.t("Improvement Suggestions"), text: session.improvementsText, tint: .appYellow, icon: "exclamationmark.circle")
            mockQuestionReview(session)
            Button {
                reset()
            } label: {
                Label(L.t("Start Another Mock Interview"), systemImage: "arrow.clockwise")
            }
            .buttonStyle(AppButtonStyle(prominent: true))
        }
        .premiumCard()
    }

    private func evaluationHero(_ session: InterviewSession) -> some View {
        VStack(spacing: 16) {
            scoreBadge(session.overallScore)
            Text(L.t("Interview Evaluation"))
                .font(.appSection)
                .foregroundStyle(Color.white)
            Text(session.summaryFeedback.isEmpty ? L.t("No feedback yet.") : session.summaryFeedback)
                .font(.appBody)
                .lineSpacing(5)
                .foregroundStyle(Color.white.opacity(0.92))
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: 720)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .padding(.horizontal, 28)
        .background(
            LinearGradient(
                colors: [Color(hex: "#9333EA"), Color(hex: "#4F46E5")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func feedbackBlock(title: String, text: String, tint: Color, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.appBodyMedium)
                .foregroundStyle(tint)
            Text(text.isEmpty ? L.t("No feedback yet.") : text)
                .font(.appBody)
                .lineSpacing(5)
                .foregroundStyle(Color.appText)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.appField)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func mockQuestionReview(_ session: InterviewSession) -> some View {
        let turns = session.turns.sorted { $0.createdAt < $1.createdAt }
        return VStack(alignment: .leading, spacing: 12) {
            Label(L.t("Question Review Details"), systemImage: "bubble.left.and.text.bubble.right")
                .font(.appBodyMedium)
                .foregroundStyle(Color.appPrimary)
            ForEach(Array(turns.enumerated()), id: \.element.id) { index, turn in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        StatusPill(text: "\(index + 1)", tint: .appPrimary)
                        if !turn.category.isEmpty {
                            StatusPill(text: turn.category, tint: .appPrimary)
                        }
                        if turn.score > 0 {
                            StatusPill(text: "\(turn.score) \(L.t("Score"))", tint: .appGreen)
                        }
                    }
                    Text(turn.question)
                        .font(.appBodyMedium)
                        .foregroundStyle(Color.appText)
                    reviewSubBlock(L.t("Your Answer"), text: turn.answer)
                    if !turn.feedback.isEmpty {
                        reviewSubBlock(L.t("AI Deep Feedback"), text: turn.feedback)
                    }
                    if !turn.suggestedAnswer.isEmpty {
                        reviewSubBlock(L.t("Suggested Answer"), text: turn.suggestedAnswer)
                    }
                }
                .padding(14)
                .background(Color.appField)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    private func reviewSubBlock(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.appCaptionMedium)
                .foregroundStyle(Color.appMuted)
            Text(text)
                .font(.appBody)
                .lineSpacing(4)
                .foregroundStyle(Color.appText)
                .textSelection(.enabled)
        }
    }

    private func scoreBadge(_ score: Int) -> some View {
        VStack(spacing: 2) {
            Text("\(score)")
                .font(.system(size: 34, weight: .bold))
            Text(L.t("Score"))
                .font(.appSmall)
                .foregroundStyle(Color.white.opacity(0.82))
        }
        .frame(width: 84, height: 84)
        .background(Color.white.opacity(0.16))
        .foregroundStyle(Color.white)
        .clipShape(Circle())
    }

    private func labeledField<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.appCaptionMedium)
                .foregroundStyle(Color.appMuted)
            content()
        }
    }

    @MainActor
    private func startMockInterview() async {
        guard !isGeneratingQuestions else { return }
        isGeneratingQuestions = true
        errorMessage = ""
        defer { isGeneratingQuestions = false }

        let cleanRole = role.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanJD = jobDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let context = await buildContext(role: cleanRole, jobDescription: cleanJD)
        let newSession = InterviewSession(
            title: cleanRole.isEmpty ? L.t("Mock Interview") : "\(L.t("Mock Interview")) - \(cleanRole)",
            role: cleanRole,
            context: context,
            activeKBIds: Array(selectedKBIds),
            kind: .mock,
            scheduledInterviewId: config?.scheduledInterviewId
        )
        modelContext.insert(newSession)
        do {
            let generated = try await generateQuestions(role: cleanRole, jobDescription: cleanJD, context: context)
            questions = generated.isEmpty ? fallbackQuestions(role: cleanRole) : generated
            session = newSession
            currentIndex = 0
            answerDraft = ""
            modelContext.setSetting("last_role", value: role)
            modelContext.setSetting("last_job_description", value: jobDescription)
            try modelContext.save()
        } catch {
            modelContext.delete(newSession)
            try? modelContext.save()
            session = nil
            questions = []
            currentIndex = 0
            errorMessage = error.localizedDescription
        }
    }

    private func toggleRecording() async {
        if speech.isListening {
            speech.forceTrigger()
            speech.stop()
        } else {
            speech.languageCode = interviewLanguage.speechCode(appLanguage: currentLanguage)
            speech.audioSource = .microphone
            _ = await speech.start()
        }
    }

    private func repeatCurrentQuestion() {
        guard questions.indices.contains(currentIndex) else { return }
        let utterance = AVSpeechUtterance(string: questions[currentIndex].question)
        utterance.voice = AVSpeechSynthesisVoice(language: interviewLanguage.speechCode(appLanguage: currentLanguage))
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        questionSpeaker.stopSpeaking(at: .immediate)
        questionSpeaker.speak(utterance)
    }

    @MainActor
    private func submitCurrentAnswer() async {
        guard let session else { return }
        answerFocused = false
        speech.forceTrigger()
        speech.stop()
        let clean = answerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let current = questions[currentIndex]
        let turn = ConversationTurn(question: current.question, answer: clean, category: current.category, session: session)
        session.turns.append(turn)
        session.updatedAt = .now
        try? modelContext.save()
        isPreparingNextQuestion = true
        defer { isPreparingNextQuestion = false }
        if let assessment = try? await assessAnswer(after: current, answer: clean, session: session) {
            turn.score = min(10, max(0, assessment.score))
            try? modelContext.save()
            if shouldTerminateEarly(session) {
                isEvaluating = true
                await finishInterview()
                return
            }
            if dynamicFollowUps,
               assessment.shouldFollowUp,
               questions.count < 16,
               current.followUpDepth < 2,
               !assessment.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                questions.insert(
                    MockQuestionDraft(
                        category: assessment.category.isEmpty ? L.t("Follow-up") : assessment.category,
                        question: assessment.question,
                        followUpDepth: current.followUpDepth + 1
                    ),
                    at: currentIndex + 1
                )
            }
        }
        if currentIndex < questions.count - 1 {
            currentIndex += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                answerDraft = ""
            }
        } else {
            isEvaluating = true
            Task { await finishInterview() }
        }
    }

    private func assessAnswer(after question: MockQuestionDraft, answer: String, session: InterviewSession) async throws -> MockFollowUpDecision {
        let outputLanguage = interviewLanguage.instruction(appLanguage: currentLanguage)
        let recent = session.turns.sorted { $0.createdAt < $1.createdAt }.suffix(4).map {
            "Q: \($0.question)\nA: \($0.answer)"
        }.joined(separator: "\n\n")
        let prompt = """
        Silently score the latest answer from 0 to 10, then decide whether a realistic interviewer should ask a follow-up.
        A score of 6 is passing. Judge authenticity, technical correctness, logic, personal contribution, detail, and evidence. Ignore likely speech-recognition errors. Do not reveal the score in the question.
        Ask a follow-up only when it can verify authenticity, clarify the candidate's personal contribution, explore implementation/trade-offs/failure handling, or test a technical claim from the answer.
        - For a simple or already complete answer, allow at most one follow-up.
        - For a complex answer with meaningful implementation details, a second-level follow-up is allowed.
        - Do not repeat the original question, reveal a score, coach the candidate, or ask obscure trivia.
        - Ignore likely speech-recognition homophones and judge the intended technical meaning.
        - Write the follow-up in \(outputLanguage).

        Latest question: \(question.question)
        Latest answer: \(answer)
        Current follow-up depth: \(question.followUpDepth)
        Dynamic follow-ups enabled: \(dynamicFollowUps)

        Recent interview:
        \(recent)

        Return strict JSON only:
        {"score":8,"shouldFollowUp":true,"category":"Follow-up","question":"..."}
        or {"score":6,"shouldFollowUp":false,"category":"","question":""}
        """
        let raw = try await AIService.callAIModel(
            config: AIService.config(from: modelContext),
            systemPrompt: "You are a rigorous but fair interviewer. Return valid JSON only.",
            question: prompt,
            maxTokens: 500
        )
        let data = Data(extractJSON(raw).utf8)
        guard let decision = try? JSONDecoder().decode(MockFollowUpDecision.self, from: data) else {
            throw NSError(domain: "MockInterview", code: 2, userInfo: [NSLocalizedDescriptionKey: L.t("Unable to assess this answer.")])
        }
        return decision
    }

    private func shouldTerminateEarly(_ session: InterviewSession) -> Bool {
        let scores = session.turns.sorted { $0.createdAt < $1.createdAt }.map(\.score).filter { $0 > 0 }
        let threeConsecutiveFailures = scores.suffix(3).count == 3 && scores.suffix(3).allSatisfy { $0 < 6 }
        let fiveTotalFailures = scores.filter { $0 < 6 }.count >= 5
        return threeConsecutiveFailures || fiveTotalFailures
    }

    @MainActor
    private func finishInterview() async {
        guard let session else { return }
        defer { isEvaluating = false }
        do {
            try await evaluate(session)
            session.endedAt = .now
            session.updatedAt = .now
            try modelContext.save()
        } catch {
            session.summaryFeedback = error.localizedDescription
            session.endedAt = .now
            session.updatedAt = .now
            try? modelContext.save()
        }
        currentIndex = questions.count
    }

    private func reset() {
        session = nil
        questions = []
        currentIndex = 0
        answerDraft = ""
        errorMessage = ""
    }

    private func endInterview() {
        speech.stop()
        onEnd()
    }

    private var mockPageBackground: some View {
        ZStack {
            Color(hex: "#F3F6FC").ignoresSafeArea()
            RadialGradient(
                colors: [Color.appPrimary.opacity(0.08), Color.clear],
                center: .top,
                startRadius: 20,
                endRadius: 520
            )
            .ignoresSafeArea()
        }
    }

    /// Mock-interview context: role, JD, skills, the compact core profile and passages retrieved locally for the role
    /// and job description (one per document, for breadth) — not the whole knowledge base.
    private func buildContext(role: String, jobDescription: String) async -> String {
        let ids = Array(selectedKBIds)
        let skills = KnowledgeFormatter.skills(knowledgeBases, activeIDs: ids)
        var budget = PromptBudget.default
        budget.coreProfile = 600
        var options = RetrievalOptions.default
        options.topK = 8
        options.maxChunksPerEntry = 1
        let focus = role + "\n" + PromptTokenBudget.fit(jobDescription, maxTokens: 300)
        let knowledge = await LocalRAGService.shared.knowledgeContext(question: focus, knowledgeBases: knowledgeBases, activeIDs: ids,
                                                                      recentTurns: [], role: role, budget: budget, options: options)
        let skillsLine = skills.isEmpty ? "" : "Candidate skills (ask about these where relevant): \(skills.joined(separator: ", "))\n\n"
        let retrieved = knowledge.retrievedKnowledge.isEmpty ? "" : "\n\n" + knowledge.retrievedKnowledge
        return """
        Target role: \(role)

        Job description:
        \(PromptTokenBudget.fit(jobDescription, maxTokens: PromptBudget.default.jobContext))

        \(skillsLine)Candidate profile:
        \(knowledge.coreProfile)\(retrieved)
        """
    }

    private func generateQuestions(role: String, jobDescription: String, context: String) async throws -> [MockQuestionDraft] {
        let prepared = preparedQuestionDrafts()
        switch questionSource {
        case .questionBank:
            return Array(prepared.prefix(questionCount))
        case .ai:
            return try await generateAIQuestions(count: questionCount, role: role, jobDescription: jobDescription, context: context)
        case .mixed:
            let preparedCount = min(prepared.count, max(1, Int((Double(questionCount) * knowledgeBankRatio).rounded())))
            let aiCount = max(0, questionCount - preparedCount)
            let generated = aiCount > 0
                ? try await generateAIQuestions(count: aiCount, role: role, jobDescription: jobDescription, context: context)
                : []
            return Array(prepared.prefix(preparedCount)) + generated
        }
    }

    private func preparedQuestionDrafts() -> [MockQuestionDraft] {
        var result = availableQuestionBanks
            .filter { selectedQuestionBankIDs.contains($0.entry.id) }
            .flatMap { item in
                item.document.questions.map {
                    MockQuestionDraft(category: item.entry.title, question: $0.question)
                }
            }
            .filter { !$0.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if randomOrder { result.shuffle() }
        return result
    }

    private func generateAIQuestions(count: Int, role: String, jobDescription: String, context: String) async throws -> [MockQuestionDraft] {
        let outputLanguage = interviewLanguage.instruction(appLanguage: currentLanguage)
        let prompt = """
        Generate \(count) realistic MAIN interview questions for a mock interview. Skip self-introduction.
        Role: \(role)
        Job description: \(jobDescription)
        Interviewer language: \(outputLanguage)

        Use the candidate knowledge base to ask personal, project-specific questions. Prioritize the candidate's own responsibilities, decisions, implementation details, trade-offs, failure handling, fallbacks, and measurable outcomes. Include behavioral, project deep-dive, role-specific fundamentals, and realistic scenarios. Keep the difficulty appropriate for the stated role and experience; avoid obscure trivia.
        All category and question values must be written in \(outputLanguage).
        Return strict JSON only:
        {"questions":[{"category":"Project Deep Dive","question":"..."}]}

        Context:
        \(context)
        """
        let text = try await AIService.callAIModel(
            config: AIService.config(from: modelContext),
            systemPrompt: "You are a realistic interviewer. Return valid JSON only. Write all content in \(outputLanguage).",
            question: prompt,
            maxTokens: 1600
        )
        return decodeQuestions(text)
    }

    private func evaluate(_ session: InterviewSession) async throws {
        let outputLanguage = interviewLanguage.instruction(appLanguage: currentLanguage)
        let qa = session.turns.sorted { $0.createdAt < $1.createdAt }.enumerated().map { index, turn in
            """
            Q\(index + 1) [\(turn.category)] \(turn.question)
            Answer: \(turn.answer)
            """
        }.joined(separator: "\n\n")
        let prompt = """
        Evaluate this mock interview for role "\(session.role)".
        Evaluation language: \(outputLanguage)
        Give polished, professional, specific coaching like a senior interviewer. Ignore likely speech-recognition homophones, typos, and transcription mistakes; judge the intended technical content and logic. Do not be vague. Every strength and improvement must cite evidence from the candidate's answers or explain what was missing.
        Scoring and decision rules:
        - Score every answered question from 0 to 10. A score of 6 is passing.
        - Treat generic "how I used X" or "where X applies" questions as lower-weight authenticity checks.
        - A reasonable answer normally scores 6-8. If a claimed feature or technical usage is clearly fabricated or seriously implausible, score 5 or below. If details are doubtful or logically incomplete, deduct 0.5-1 point in your reasoning.
        - Strong answers (7.5+) may establish new valid technical context; evaluate later follow-ups consistently against it.
        - Mark the result FAILED if 3 consecutive answers score below 6, or if 5 answers in total score below 6. Otherwise mark it PASSED when the planned interview is complete.
        - Give exactly 2-3 core improvement suggestions.
        For each question:
        - feedback must evaluate the user's actual answer: what was strong, what was missing, why it matters, and one concrete next action.
        - suggestedAnswer must be a rewritten model answer in first person, customized to the user's answer, role, JD, and context.
        - feedback and suggestedAnswer must NOT be the same text.
        - If the user's answer is short, explicitly say which details are missing and produce a stronger sample answer with plausible structure, not a generic template.
        Return strict JSON only:
        {
          "overallScore": 76,
          "summary": "Start with PASSED or FAILED and its reason, then give a concise overall evaluation with role fit, authenticity, answer structure, evidence quality, and readiness.",
          "strengths": ["Specific observed strength with evidence", "Specific observed strength with evidence", "Specific observed strength with evidence"],
          "improvements": ["Concrete improvement with next action", "Concrete improvement with next action", "Concrete improvement with next action"],
          "questions": [
            {"index":1,"score":8,"feedback":"Specific critique of this answer only. Mention evidence and missing details.","suggestedAnswer":"First-person polished answer that the candidate could say."}
          ]
        }
        Include one questions item for every interview question.

        Interview:
        \(qa)

        Context:
        \(session.context)
        """
        let text = try await AIService.callAIModel(
            config: AIService.config(from: modelContext),
            systemPrompt: "You are a senior interview coach. Return valid JSON only. Write all feedback and suggested answers in \(outputLanguage).",
            question: prompt,
            maxTokens: 3600
        )
        applyEvaluation(text, to: session)
    }

    private func decodeQuestions(_ raw: String) -> [MockQuestionDraft] {
        let data = Data(extractJSON(raw).utf8)
        if let wrapped = try? JSONDecoder().decode(MockQuestionList.self, from: data) {
            return wrapped.questions
        }
        if let decoded = try? JSONDecoder().decode([MockQuestionDraft].self, from: data) {
            return decoded
        }
        return []
    }

    private func applyEvaluation(_ raw: String, to session: InterviewSession) {
        let data = Data(extractJSON(raw).utf8)
        guard let decoded = try? JSONDecoder().decode(MockEvaluation.self, from: data) else {
            applyLooseEvaluation(raw, to: session)
            return
        }
        session.overallScore = decoded.overallScore
        session.summaryFeedback = decoded.summary
        session.strengthsText = decoded.strengths.map { "• \($0)" }.joined(separator: "\n")
        session.improvementsText = decoded.improvements.map { "• \($0)" }.joined(separator: "\n")
        let turns = session.turns.sorted { $0.createdAt < $1.createdAt }
        for item in decoded.questions {
            let index = item.index - 1
            guard turns.indices.contains(index) else { continue }
            turns[index].score = item.score
            turns[index].feedback = item.feedback
            turns[index].suggestedAnswer = item.suggestedAnswer
        }
        fillMissingEvaluationDetails(for: session)
    }

    private func applyLooseEvaluation(_ raw: String, to session: InterviewSession) {
        let clean = extractJSON(raw)
        guard let data = clean.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            applyTextEvaluation(raw, to: session)
            return
        }
        session.overallScore = intValue(json["overallScore"]) ?? intValue(json["score"]) ?? 70
        session.summaryFeedback = stringValue(json["summary"]) ?? stringValue(json["overall"]) ?? L.t("Evaluation complete.")
        if let strengths = stringArray(json["strengths"]) {
            session.strengthsText = strengths.map { "• \($0)" }.joined(separator: "\n")
        }
        if let improvements = stringArray(json["improvements"]) {
            session.improvementsText = improvements.map { "• \($0)" }.joined(separator: "\n")
        }
        let turns = session.turns.sorted { $0.createdAt < $1.createdAt }
        if let questionItems = json["questions"] as? [[String: Any]] {
            for item in questionItems {
                let index = (intValue(item["index"]) ?? 0) - 1
                guard turns.indices.contains(index) else { continue }
                turns[index].score = intValue(item["score"]) ?? turns[index].score
                turns[index].feedback = stringValue(item["feedback"]) ?? turns[index].feedback
                turns[index].suggestedAnswer = stringValue(item["suggestedAnswer"]) ?? stringValue(item["suggestion"]) ?? turns[index].suggestedAnswer
            }
        }
        fillMissingEvaluationDetails(for: session)
    }

    private func applyTextEvaluation(_ raw: String, to session: InterviewSession) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        session.overallScore = regexInt(in: text, key: "overallScore") ?? regexInt(in: text, key: "score") ?? 70
        session.summaryFeedback = regexString(in: text, key: "summary")
            ?? text.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            ?? L.t("Evaluation complete.")
        let strengths = regexStringArray(in: text, key: "strengths")
        let improvements = regexStringArray(in: text, key: "improvements")
        session.strengthsText = strengths.isEmpty ? "" : strengths.map { "• \($0)" }.joined(separator: "\n")
        session.improvementsText = improvements.isEmpty ? "" : improvements.map { "• \($0)" }.joined(separator: "\n")
        fillMissingEvaluationDetails(for: session)
    }

    private func fillMissingEvaluationDetails(for session: InterviewSession) {
        let turns = session.turns.sorted { $0.createdAt < $1.createdAt }
        if session.summaryFeedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            session.summaryFeedback = L.t("Evaluation complete.")
        }
        if session.strengthsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let answered = turns.filter { !$0.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
            session.strengthsText = "• \(L.t("Completed the mock interview with recorded answers."))\n• \(L.t("The answers provide material for follow-up coaching and formal interview personalization."))"
            if answered > 1 {
                session.strengthsText += "\n• \(L.t("Maintained continuity across multiple interview questions."))"
            }
        }
        if session.improvementsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            session.improvementsText = "• \(L.t("Use the STAR structure to make each answer easier to evaluate."))\n• \(L.t("Add concrete metrics, trade-offs, and personal contribution for each project example."))\n• \(L.t("Prepare one concise closing sentence that connects your experience to the target role."))"
        }
        for (index, turn) in turns.enumerated() {
            if turn.score <= 0 {
                turn.score = fallbackScore(for: turn)
            }
            if turn.feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                turn.feedback = fallbackFeedback(index: index, turn: turn, role: session.role)
            }
            if turn.suggestedAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                turn.suggestedAnswer = suggestedFallbackAnswer(index: index, turn: turn, role: session.role)
            }
            if answersAreTooSimilar(turn.feedback, turn.suggestedAnswer) {
                turn.suggestedAnswer = suggestedFallbackAnswer(index: index, turn: turn, role: session.role)
            }
        }
    }

    private func fallbackScore(for turn: ConversationTurn) -> Int {
        let answer = turn.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if answer.count < 24 { return 4 }
        if answer.count < 80 { return 6 }
        let hasMetric = answer.range(of: #"\d|%|提升|降低|增长|减少|倍|分|秒|ms|users|students"#, options: .regularExpression) != nil
        return hasMetric ? 8 : 7
    }

    private func fallbackFeedback(index: Int, turn: ConversationTurn, role: String) -> String {
        let answer = turn.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        let roleText = role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? L.t("this role") : role
        let hasTool = answer.range(of: "AI|ai|Notability|notability|腾讯|会议|可视化|工具|software|tool", options: .regularExpression) != nil
        let hasMetric = answer.range(of: #"\d|%|提升|降低|增长|减少|倍|分|秒|ms"#, options: .regularExpression) != nil
        let hasAction = answer.range(of: "我会|我使用|我设计|我负责|我调整|I used|I designed|I led|I would", options: .regularExpression) != nil

        if currentLanguage == .chinese {
            var parts = ["这题的回答方向是对的，能看出你抓住了题目里的关键词，但目前表达还停留在“我用了什么”的层面。"]
            if !hasTool {
                parts.append("建议直接点名具体工具、材料或教学方法，否则面试官很难判断你的实践能力。")
            }
            if !hasAction {
                parts.append("需要补充你的个人动作，比如你如何拆解学生问题、如何设计互动、如何根据反馈调整节奏。")
            }
            if !hasMetric {
                parts.append("缺少结果证据，可以加入学生理解度、作业正确率、课堂参与度、续课反馈等可观察结果。")
            }
            parts.append("最后用一句话把这个例子连接到 \(roleText)，说明它证明了你的教学设计、沟通或现场调整能力。")
            return parts.joined(separator: " ")
        }

        var parts = ["The answer points in the right direction, but it is still too high-level for an interview."]
        if !hasTool {
            parts.append("Name the specific tool, material, or teaching method so the interviewer can assess your hands-on experience.")
        }
        if !hasAction {
            parts.append("Add your personal actions: how you diagnosed the learner's issue, structured the activity, and adjusted based on feedback.")
        }
        if !hasMetric {
            parts.append("Add evidence such as student understanding, accuracy, engagement, retention, or concrete feedback.")
        }
        parts.append("Close by connecting the example to \(roleText), especially the skill it proves.")
        return parts.joined(separator: " ")
    }

    private func suggestedFallbackAnswer(index: Int, turn: ConversationTurn, role: String) -> String {
        let targetRole = role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? L.t("this role") : role
        let answer = turn.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if currentLanguage == .chinese {
            let seed = answer.isEmpty ? "我会先明确学生当前卡住的知识点" : answer
            return "我会先说明学生的具体背景和学习困难，例如他在哪个概念上不理解、之前尝试过什么方法。然后我会结合 \(seed)，把知识点拆成可视化步骤或互动任务，让学生先观察、再解释、最后自己复述。过程中我会根据学生的反应实时调整节奏，比如如果他只会套公式，我会追问原因；如果他能说出思路，我会增加一道迁移题。最后我会用一个可观察结果收尾，例如学生能独立完成同类题、正确解释关键概念，或者课后反馈更有信心。这个例子能体现我在 \(targetRole) 中需要的教学设计、沟通和即时调整能力。"
        }
        let seed = answer.isEmpty ? "I would first identify the student's blocker" : answer
        return "I would start by clarifying the student's specific blocker and learning goal. Then, building on \(seed), I would break the concept into a visual or interactive sequence: first let the student observe the pattern, then ask them to explain it back, and finally give a transfer question to test whether they can apply it independently. During the session, I would adjust based on their response rather than just continue the plan. I would close with evidence, such as improved accuracy on a similar question or clearer self-explanation. That example shows the teaching design, communication, and real-time adjustment skills required for \(targetRole)."
    }

    private func answersAreTooSimilar(_ lhs: String, _ rhs: String) -> Bool {
        let left = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !left.isEmpty, !right.isEmpty else { return false }
        if left == right { return true }
        let shorter = min(left.count, right.count)
        let longer = max(left.count, right.count)
        guard longer > 0 else { return false }
        return shorter > 30 && Double(shorter) / Double(longer) > 0.82 && (left.contains(right.prefix(30)) || right.contains(left.prefix(30)))
    }

    private func intValue(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? Double { return Int(value) }
        if let value = value as? String { return Int(value.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private func stringValue(_ value: Any?) -> String? {
        if let value = value as? String {
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? nil : clean
        }
        return nil
    }

    private func stringArray(_ value: Any?) -> [String]? {
        if let values = value as? [String] {
            return values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        if let values = value as? [Any] {
            let strings = values.compactMap(stringValue)
            return strings.isEmpty ? nil : strings
        }
        return nil
    }

    private func regexInt(in text: String, key: String) -> Int? {
        if let value = regexString(in: text, key: key) {
            return Int(value)
        }
        return regexRawMatch(in: text, pattern: #""\#(key)"\s*:\s*(\d+)"#).flatMap(Int.init)
    }

    private func regexString(in text: String, key: String) -> String? {
        regexRawMatch(in: text, pattern: #""\#(key)"\s*:\s*"((?:\\.|[^"\\])*)""#)
            .map(unescapeJSONString)
    }

    private func regexStringArray(in text: String, key: String) -> [String] {
        guard let body = regexRawMatch(in: text, pattern: #""\#(key)"\s*:\s*\[(.*?)\]"#) else { return [] }
        guard let regex = try? NSRegularExpression(pattern: #""((?:\\.|[^"\\])*)""#, options: [.dotMatchesLineSeparators]) else { return [] }
        let range = NSRange(body.startIndex..<body.endIndex, in: body)
        return regex.matches(in: body, range: range).compactMap { match in
            guard let valueRange = Range(match.range(at: 1), in: body) else { return nil }
            return unescapeJSONString(String(body[valueRange]))
        }
    }

    private func regexRawMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let valueRange = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[valueRange]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func unescapeJSONString(_ value: String) -> String {
        let wrapped = "\"\(value)\""
        if let data = wrapped.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(String.self, from: data) {
            return decoded
        }
        return value.replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\\"", with: "\"")
    }

    private func extractJSON(_ text: String) -> String {
        var clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("```") {
            clean = clean.replacingOccurrences(of: "```json", with: "")
                .replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let start = clean.firstIndex(where: { $0 == "{" || $0 == "[" }),
           let end = clean.lastIndex(where: { $0 == "}" || $0 == "]" }) {
            return String(clean[start...end])
        }
        return clean
    }

    private func fallbackQuestions(role: String) -> [MockQuestionDraft] {
        [
            MockQuestionDraft(category: L.t("Behavioral"), question: L.t("Tell me about yourself and why this role fits your experience.")),
            MockQuestionDraft(category: L.t("Project Deep Dive"), question: L.t("Pick one project from your background. What problem did you solve and what was your personal contribution?")),
            MockQuestionDraft(category: L.t("Role Fit"), question: L.t("What strengths would you bring to this position, and what evidence supports them?"))
        ]
    }
}

private struct MockQuestionDraft: Codable, Identifiable {
    var id = UUID()
    var category: String
    var question: String
    var followUpDepth: Int = 0

    private enum CodingKeys: String, CodingKey {
        case category
        case question
        case followUpDepth
    }

    init(category: String, question: String, followUpDepth: Int = 0) {
        self.category = category
        self.question = question
        self.followUpDepth = followUpDepth
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        category = try values.decodeIfPresent(String.self, forKey: .category) ?? ""
        question = try values.decode(String.self, forKey: .question)
        followUpDepth = try values.decodeIfPresent(Int.self, forKey: .followUpDepth) ?? 0
    }
}

private struct MockFollowUpDecision: Codable {
    var score: Int
    var shouldFollowUp: Bool
    var category: String
    var question: String
}

private struct MockQuestionList: Codable {
    var questions: [MockQuestionDraft]
}

private struct MockEvaluation: Codable {
    var overallScore: Int
    var summary: String
    var strengths: [String]
    var improvements: [String]
    var questions: [MockQuestionEvaluation]
}

private struct MockQuestionEvaluation: Codable {
    var index: Int
    var score: Int
    var feedback: String
    var suggestedAnswer: String
}
