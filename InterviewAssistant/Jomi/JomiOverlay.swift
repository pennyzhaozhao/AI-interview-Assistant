#if os(macOS)
import SwiftUI
import SwiftData

/// The floating Jomi sprite and its chat panel, laid over the content area (never over the sidebar).
/// Drag the sprite to move it; it snaps to the nearest left/right edge and keeps its height ratio.
struct JomiOverlay: View {
    let interviews: [ScheduledInterview]
    let currentInterviewID: String

    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("jomi_side") private var side = "right"
    @AppStorage("jomi_ratio") private var ratio = 1.0
    @State private var dragOrigin: CGPoint?
    @State private var hovering = false
    @State private var bobbing = false

    private var center: JomiCenter { JomiCenter.shared }

    var body: some View {
        GeometryReader { proxy in
            let area = proxy.size
            let resting = JomiLayout.sprite(right: side != "left", ratio: ratio, in: area)
            let sprite = dragOrigin.map { CGRect(origin: $0, size: resting.size) } ?? resting
            if !center.isHidden {
                ZStack(alignment: .topLeading) {
                    if center.isOpen {
                        let panel = JomiLayout.panel(sprite: resting, expanded: center.isExpanded, in: area)
                        JomiChatPanel(interviews: interviews, context: context)
                            .frame(width: panel.width, height: panel.height)
                            .position(x: panel.midX, y: panel.midY)
                            .transition(.scale(scale: 0.92, anchor: resting.midX > panel.midX ? .bottomTrailing : .bottomLeading).combined(with: .opacity))
                    }
                    if hovering, !center.isOpen, dragOrigin == nil {
                        tipBubble
                            .fixedSize()
                            .position(x: tipX(sprite: sprite, area: area), y: max(16, sprite.minY - 20))
                            .transition(.opacity)
                    }
                    spriteView
                        .frame(width: sprite.width, height: sprite.height)
                        .position(x: sprite.midX, y: sprite.midY)
                        .gesture(dragGesture(resting: resting, area: area))
                }
                .animation(.spring(response: 0.32, dampingFraction: 0.82), value: center.isOpen)
                .animation(.spring(response: 0.32, dampingFraction: 0.82), value: center.isExpanded)
                .animation(.easeOut(duration: 0.15), value: hovering)
            }
        }
        .onAppear {
            center.initializeLink(currentInterviewID)
            refreshMode()
        }
        .onChange(of: currentInterviewID) { _, value in center.followCurrentInterview(value) }
        .task {
            // Newer help from the server, a little after start-up (also checked each time the chat opens).
            try? await Task.sleep(for: .seconds(8))
            center.checkContentUpdate()
        }
    }

    private func context() -> JomiContext {
        JomiContextBuilder.make(interviews: interviews, center: center)
    }

    private func refreshMode() {
        center.hasAI = KnowledgeAssistant.isAIConfigured(AIService.config(from: modelContext))
    }

    // MARK: - Sprite

    private var spriteView: some View {
        let dragging = dragOrigin != nil
        return Image("Jomi" + center.mood.rawValue.capitalized)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .shadow(color: .black.opacity(0.22), radius: dragging ? 14 : 8, y: dragging ? 8 : 4)
            .scaleEffect(dragging ? 1.08 : 1)
            .rotationEffect(.degrees(dragging ? -6 : 0))
            .offset(y: bobbing && !dragging && !reduceMotion ? -5 : 0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 1.4).repeatForever(autoreverses: true), value: bobbing)
            .overlay(alignment: .topTrailing) {
                if center.hasBadge {
                    Circle()
                        .fill(Color.appDanger)
                        .frame(width: 14, height: 14)
                        .overlay(Circle().stroke(Color.appBG, lineWidth: 2))
                        .offset(x: -6, y: 6)
                }
            }
            .contentShape(Circle())
            .onHover { hovering = $0 }
            .onTapGesture {
                refreshMode()
                center.toggle(context())
            }
            .help(L.t("Jomi"))
            .accessibilityLabel(Text("Jomi"))
            .accessibilityAddTraits(.isButton)
            .onAppear { if !reduceMotion { bobbing = true } }
    }

    private var tipBubble: some View {
        Text(center.hasBadge ? center.t("tip.error") : center.t("tip.idle"))
            .font(.appSmall.weight(.medium))
            .foregroundStyle(Color.appText)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.appSurface)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Color.appBorder))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            .allowsHitTesting(false)
    }

    private func tipX(sprite: CGRect, area: CGSize) -> CGFloat {
        // Keep the bubble inside the area: hang it towards the middle.
        sprite.midX > area.width / 2 ? max(90, sprite.maxX - 90) : min(area.width - 90, sprite.minX + 90)
    }

    private func dragGesture(resting: CGRect, area: CGSize) -> some Gesture {
        DragGesture(minimumDistance: JomiLayout.dragThreshold, coordinateSpace: .local)
            .onChanged { value in
                let x = min(max(0, resting.minX + value.translation.width), max(0, area.width - resting.width))
                let y = min(max(0, resting.minY + value.translation.height), max(0, area.height - resting.height))
                dragOrigin = CGPoint(x: x, y: y)
            }
            .onEnded { _ in
                guard let origin = dragOrigin else { return }
                let snapped = JomiLayout.snap(origin: origin, in: area)
                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.42, dampingFraction: 0.62)) {
                    side = snapped.right ? "right" : "left"
                    ratio = (snapped.ratio * 10_000).rounded() / 10_000
                    dragOrigin = nil
                }
            }
    }
}

// MARK: - Chat panel

private struct JomiChatPanel: View {
    let interviews: [ScheduledInterview]
    let context: @MainActor () -> JomiContext

    @FocusState private var inputFocused: Bool
    @Environment(\.modelContext) private var modelContext
    @State private var selectingFiles = false
    @State private var showFilePrivacy = false
    @State private var pendingFiles: [URL] = []
    private var center: JomiCenter { JomiCenter.shared }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Color.appBorder)
            messageList
            Divider().overlay(Color.appBorder)
            inputArea
        }
        .background(Color.appSurface)
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous).stroke(Color.appBorder))
        .shadow(color: .black.opacity(0.28), radius: 24, y: 10)
        .onExitCommand { center.close() }
        .onAppear { inputFocused = true }
        .fileImporter(isPresented: $selectingFiles, allowedContentTypes: [.pdf, .plainText, .rtf, .html, .data], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            if UserDefaults.standard.bool(forKey: "jomi_ai_file_privacy_shown") { Task { await center.planKnowledgeImport(urls, modelContext: modelContext) } }
            else { pendingFiles = urls; showFilePrivacy = true }
        }
        .alert(center.t("mode.ai"), isPresented: $showFilePrivacy) {
            Button(center.t("privacy.continue")) {
                UserDefaults.standard.set(true, forKey: "jomi_ai_file_privacy_shown")
                let files = pendingFiles; pendingFiles = []
                Task { await center.planKnowledgeImport(files, modelContext: modelContext) }
            }
            Button(center.t("privacy.cancel"), role: .cancel) { pendingFiles = [] }
        } message: { Text(center.t("privacy.files")) }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image("JomiIdle")
                .resizable()
                .scaledToFit()
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(center.t("name"))
                    .font(.appCaptionMedium.weight(.semibold))
                // Online / offline switch: click to toggle.
                Button {
                    // The API may have been set up since the panel opened.
                    center.hasAI = KnowledgeAssistant.isAIConfigured(AIService.config(from: modelContext))
                    center.setMode(center.isOnline ? "offline" : "online")
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(center.isOnline ? Color.appGreen : Color.appYellow)
                            .frame(width: 6, height: 6)
                        Text(center.isOnline ? center.t("mode.ai") : center.t("mode.offline"))
                            .font(.system(size: 11))
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(Color.appMuted)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(center.t("mode.toggleTip"))
            }
            Spacer()
            headerButton("square.and.pencil", center.t("header.new")) { center.newChat(context()) }
            headerButton(center.isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                         center.isExpanded ? center.t("header.shrink") : center.t("header.expand")) { center.isExpanded.toggle() }
            headerButton("xmark", center.t("header.close")) { center.close() }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { center.isExpanded.toggle() }
    }

    private func headerButton(_ symbol: String, _ tip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.appMuted)
                .frame(width: 28, height: 28)
                .background(Color.appButton)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(tip)
    }

    private var messageList: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(center.messages) { message in
                        JomiMessageRow(message: message, interviews: interviews, context: context)
                            .id(message.id)
                    }
                    if center.isThinking {
                        // Live thinking: what Jomi is doing right now.
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text(center.t("think.working")).font(.appSmall.weight(.semibold)).foregroundStyle(Color.appMuted)
                            }
                            ForEach(Array(center.thinkingSteps.enumerated()), id: \.offset) { _, step in
                                Text("• " + step).font(.appSmall).foregroundStyle(Color.appMuted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color.appField)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .id("thinking")
                    }
                }
                .padding(14)
            }
            .onChange(of: center.scrollToken) { _, _ in
                if center.isThinking {
                    withAnimation(.easeOut(duration: 0.2)) { reader.scrollTo("thinking", anchor: .bottom) }
                } else if let last = center.messages.last {
                    withAnimation(.easeOut(duration: 0.2)) { reader.scrollTo(last.id, anchor: .bottom) }
                }
            }
            .onAppear {
                if let last = center.messages.last { reader.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private var inputArea: some View {
        let input = Binding<String>(get: { center.inputText }, set: { center.inputText = $0 })
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                if center.isOnline {
                    Button { selectingFiles = true } label: { Image(systemName: "paperclip").frame(width: 28, height: 34) }
                        .buttonStyle(.plain).help(center.t("kb.planTitle"))
                }
                TextField(center.t("input.placeholder"), text: input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.appCaption)
                    .lineLimit(1...5)
                    .focused($inputFocused)
                    .onSubmit { send() }
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.shift) else { return .ignored }
                        center.inputText += "\n"
                        return .handled
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.appField)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Color.appPrimary.opacity(canSend ? 1 : 0.4))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help(center.t("input.send"))
            }
            Text(center.t("footer.keys") + " · " + center.t("footer.offline"))
                .font(.system(size: 10))
                .foregroundStyle(Color.appMuted)
                .lineLimit(2)
        }
        .padding(12)
    }

    private var canSend: Bool {
        !center.isThinking && !center.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else { return }
        center.send(center.inputText, modelContext: modelContext, context())
    }
}

// MARK: - Messages

/// Jomi's steps behind a reply ("已思考 2.3 秒 · 4 步"), folded until clicked.
private struct JomiStepsView: View {
    let steps: [String]
    let seconds: Double?
    @State private var expanded = false
    private var center: JomiCenter { JomiCenter.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                    Text(center.t("think.title", String(format: "%.1f", seconds ?? 0), String(steps.count)))
                        .font(.system(size: 11))
                }
                .foregroundStyle(Color.appMuted)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                        Text(step).font(.system(size: 11)).foregroundStyle(Color.appMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.leading, 8)
                .overlay(alignment: .leading) { Rectangle().fill(Color.appBorder).frame(width: 2) }
                .padding(.leading, 4)
            }
        }
    }
}

private struct JomiMessageRow: View {
    let message: JomiMessage
    let interviews: [ScheduledInterview]
    let context: @MainActor () -> JomiContext

    private var center: JomiCenter { JomiCenter.shared }
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        if message.isUser {
            HStack {
                Spacer(minLength: 40)
                Text(message.text)
                    .font(.appCaption)
                    .foregroundStyle(.white)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.appPrimary)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if let steps = message.steps, !steps.isEmpty {
                    JomiStepsView(steps: steps, seconds: message.thinkSeconds)
                }
                if !message.text.isEmpty {
                    Text(JomiMarkdown.render(message.text))
                        .font(.appCaption)
                        .foregroundStyle(Color.appText)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let source = message.source, !source.isEmpty {
                    Text(source)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.appMuted)
                }
                if let card = message.card {
                    JomiCardView(messageID: message.id, card: card, interviews: interviews, modelContext: modelContext)
                }
                if !message.actions.isEmpty {
                    JomiFlowLayout(spacing: 6) {
                        ForEach(message.actions, id: \.self) { action in
                            chip(center.agent?.actionLabel(action, chinese: center.chinese) ?? action, primary: true) {
                                center.run(action, from: message, context())
                            }
                        }
                    }
                }
                if !message.suggestions.isEmpty {
                    JomiFlowLayout(spacing: 6) {
                        ForEach(message.suggestions, id: \.self) { suggestion in
                            chip(suggestion.label, primary: false) { center.choose(suggestion, context()) }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.appButton)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func chip(_ label: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.appSmall.weight(.medium))
                .foregroundStyle(primary ? Color.appPrimary : Color.appText)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(primary ? Color.appPrimary.opacity(0.12) : Color.appSurface)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(primary ? Color.appPrimary.opacity(0.35) : Color.appBorder))
        }
        .buttonStyle(.plain)
    }
}

/// Feedback draft (edit → send after the user confirms) or "prepare this interview" confirmation.
private struct JomiCardView: View {
    let messageID: String
    let card: JomiCard
    let interviews: [ScheduledInterview]
    let modelContext: ModelContext

    private var center: JomiCenter { JomiCenter.shared }
    private var editable: Bool { card.state == .draft || card.state == .failed }
    @State private var hint: String?
    private var knowledgeBases: [KnowledgeBase] { (try? modelContext.fetch(FetchDescriptor<KnowledgeBase>())) ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.appSmall.weight(.semibold))
                .foregroundStyle(Color.appMuted)
            switch card.kind {
            case .feedback: feedback
            case .prepare: prepare
            case .interview: interview
            case .kbImport: knowledgeImport
            case .companyInfo: companyInfo
            case .kbText: knowledgeText
            case .kbCreate: knowledgeCreate
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appSurface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.appBorder))
    }

    private var title: String {
        switch card.kind {
        case .feedback: center.t("feedback.title")
        case .prepare: center.t("prepare.title")
        case .interview: center.t("interview.draftTitle")
        case .kbImport: center.t("kb.planTitle")
        case .companyInfo: center.t("company.confirm")
        case .kbText: center.t("kbText.title")
        case .kbCreate: center.t("kbCreate.title")
        }
    }

    /// New knowledge base: name and optional description, created on confirm.
    @ViewBuilder
    private var knowledgeCreate: some View {
        if card.state == .draft {
            Text(center.t("kbCreate.name")).font(.appSmall).foregroundStyle(Color.appMuted)
            TextField(center.t("kbCreate.name"), text: Binding(
                get: { card.kbNewName ?? "" }, set: { value in center.updateCard(messageID) { $0.kbNewName = value } }))
                .textFieldStyle(.roundedBorder)
            Text(center.t("kbCreate.description")).font(.appSmall).foregroundStyle(Color.appMuted)
            TextField(center.t("kbCreate.description"), text: Binding(
                get: { card.kbDescription ?? "" }, set: { value in center.updateCard(messageID) { $0.kbDescription = value } }))
                .textFieldStyle(.roundedBorder)
            if let hint { Text(hint).font(.appSmall).foregroundStyle(Color.appDanger) }
            HStack {
                Button(center.t("kbCreate.confirm")) { hint = center.confirmKnowledgeBase(messageID, modelContext: modelContext) }
                    .buttonStyle(.borderedProminent)
                Button(center.t("feedback.cancel")) { center.cancelCard(messageID) }.buttonStyle(.bordered)
            }.controlSize(.small)
        } else {
            Text(card.kbNewName ?? "").font(.appSmall)
            status
        }
    }

    /// Pasted text for a knowledge base: pick where it goes, edit, then confirm.
    @ViewBuilder
    private var knowledgeText: some View {
        if card.state == .draft {
            let bases = knowledgeBases
            let target = Binding<String>(
                get: { card.kbTargetId.flatMap { id in bases.first { $0.id.uuidString.caseInsensitiveCompare(id) == .orderedSame }?.id.uuidString } ?? "" },
                set: { value in center.updateCard(messageID) { $0.kbTargetId = value.isEmpty ? nil : value; $0.kbRecommended = false } })
            let text: (WritableKeyPath<JomiCard, String?>) -> Binding<String> = { keyPath in
                Binding(get: { card[keyPath: keyPath] ?? "" }, set: { value in center.updateCard(messageID) { $0[keyPath: keyPath] = value } })
            }
            Picker(center.t("kbText.target") + (card.kbRecommended ? center.t("kbText.recommended") : ""), selection: target) {
                ForEach(bases) { base in Text(base.name).tag(base.id.uuidString) }
                Text(center.t("kbText.newBase")).tag("")
            }
            .font(.appSmall)
            if target.wrappedValue.isEmpty {
                TextField(center.t("kbText.newName"), text: text(\.kbNewName)).textFieldStyle(.roundedBorder)
            }
            Text(center.t("kbText.entryTitle")).font(.appSmall).foregroundStyle(Color.appMuted)
            TextField(center.t("kbText.entryTitle"), text: text(\.kbEntryTitle)).textFieldStyle(.roundedBorder)
            Text(center.t("kbText.content")).font(.appSmall).foregroundStyle(Color.appMuted)
            TextEditor(text: text(\.kbEntryContent))
                .font(.appCaption)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 70, maxHeight: 160)
                .padding(4)
                .background(Color.appField)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            if let hint { Text(hint).font(.appSmall).foregroundStyle(Color.appDanger) }
            HStack {
                Button(center.t("kbText.confirm")) { hint = center.confirmKnowledgeText(messageID, modelContext: modelContext) }
                    .buttonStyle(.borderedProminent)
                Button(center.t("feedback.cancel")) { center.cancelCard(messageID) }.buttonStyle(.bordered)
            }.controlSize(.small)
        } else {
            Text(card.kbEntryTitle ?? "").font(.appSmall)
            status
        }
    }

    @ViewBuilder
    private var interview: some View {
        if let draft = card.interviewDraft {
            let field: (WritableKeyPath<JomiInterviewDraft, String>) -> Binding<String> = { keyPath in
                Binding(get: { draft[keyPath: keyPath] }, set: { value in
                    center.updateCard(messageID) { $0.interviewDraft?[keyPath: keyPath] = value }
                })
            }
            if editable {
                TextField(L.t("Company Name"), text: field(\.company)).textFieldStyle(.roundedBorder)
                TextField(L.t("Target Role"), text: field(\.role)).textFieldStyle(.roundedBorder)
                TextField(L.t("First Round"), text: field(\.round)).textFieldStyle(.roundedBorder)
                TextField("2027-01-15T09:30:00+01:00", text: field(\.startAt)).textFieldStyle(.roundedBorder)
                TextField(L.t("Meeting Link"), text: field(\.location)).textFieldStyle(.roundedBorder)
                if !knowledgeBases.isEmpty {
                    Text(center.t("kb.recommended")).font(.appSmall.weight(.semibold))
                    ForEach(knowledgeBases) { base in
                        Toggle(base.name, isOn: Binding(
                            get: { draft.recommendedKnowledgeBaseIDs.contains(base.id.uuidString) },
                            set: { selected in center.updateCard(messageID) { value in
                                guard var ids = value.interviewDraft?.recommendedKnowledgeBaseIDs else { return }
                                if selected, !ids.contains(base.id.uuidString) { ids.append(base.id.uuidString) }
                                if !selected { ids.removeAll { $0 == base.id.uuidString } }
                                value.interviewDraft?.recommendedKnowledgeBaseIDs = ids
                            }}))
                        .font(.appSmall).toggleStyle(.checkbox)
                    }
                }
                if card.hasConflict { Text("⚠️ " + center.t("interview.conflict")).font(.appSmall).foregroundStyle(Color.appYellow) }
                if !draft.canCreate { Text(center.t("interview.invalid")).font(.appSmall).foregroundStyle(Color.appDanger) }
                Toggle(L.t("Sync to System Calendar"), isOn: Binding(get: { card.calendarSync }, set: { value in center.updateCard(messageID) { $0.calendarSync = value } }))
                    .font(.appSmall)
                HStack {
                    Button(center.t("interview.confirm")) { center.confirmInterview(messageID, modelContext: modelContext) }
                        .buttonStyle(.borderedProminent).disabled(!draft.canCreate)
                    Button(center.t("feedback.cancel")) { center.cancelCard(messageID) }.buttonStyle(.bordered)
                }.controlSize(.small)
            } else { status }
        }
    }

    @ViewBuilder
    private var companyInfo: some View {
        if let markdown = card.companyInfoMarkdown {
            ScrollView { Text(JomiMarkdown.render(markdown)).font(.appSmall).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(maxHeight: 180)
            if let source = card.sourceURL { Text(center.t("company.source", source)).font(.system(size: 10)).foregroundStyle(Color.appMuted) }
            if card.state == .draft {
                HStack {
                    Button(center.t("company.confirm")) { center.confirmCompanyInfo(messageID, modelContext: modelContext) }.buttonStyle(.borderedProminent)
                    Button(center.t("feedback.cancel")) { center.cancelCard(messageID) }.buttonStyle(.bordered)
                }.controlSize(.small)
            } else { status }
        }
    }

    @ViewBuilder
    private var knowledgeImport: some View {
        if let plan = card.importPlan {
            let bases = knowledgeBases
            ForEach(plan.assignments, id: \.fileID) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.importFiles?.first(where: { $0.id == item.fileID })?.fileName ?? item.fileID).font(.appSmall.weight(.semibold))
                    let newName = (item.newKnowledgeBaseName ?? "").trimmingCharacters(in: .whitespaces)
                    if card.state == .draft {
                        Picker(center.t("kbImport.fileTarget"), selection: Binding<String>(
                            get: { item.targetKnowledgeBaseID.flatMap { id in bases.first { $0.id.uuidString.caseInsensitiveCompare(id) == .orderedSame }?.id.uuidString } ?? "" },
                            set: { value in
                                center.updateCard(messageID) { card in
                                    guard let index = card.importPlan?.assignments.firstIndex(where: { $0.fileID == item.fileID }) else { return }
                                    card.importPlan?.assignments[index].targetKnowledgeBaseID = value.isEmpty ? nil : value
                                }
                            })) {
                            ForEach(bases) { base in Text(base.name).tag(base.id.uuidString) }
                            if !newName.isEmpty { Text(center.t("kbImport.newBase", newName)).tag("") }
                        }
                        .font(.appSmall)
                    } else {
                        let name = item.targetKnowledgeBaseID.flatMap { id in bases.first { $0.id.uuidString == id }?.name } ?? newName
                        Text(name).font(.system(size: 10)).foregroundStyle(Color.appMuted)
                    }
                }
            }
            if card.state == .draft {
                HStack {
                    Button(center.t("kb.confirmImport")) { center.confirmKnowledgeImport(messageID, modelContext: modelContext) }.buttonStyle(.borderedProminent)
                    Button(center.t("feedback.cancel")) { center.cancelCard(messageID) }.buttonStyle(.bordered)
                }.controlSize(.small)
            } else { status }
        }
    }

    @ViewBuilder
    private var feedback: some View {
        let issue = Binding<String>(
            get: { card.issue },
            set: { value in center.updateCard(messageID) { $0.issue = String(value.prefix(2000)) } })
        let logs = Binding<Bool>(
            get: { card.includeLogs },
            set: { value in center.updateCard(messageID) { $0.includeLogs = value } })
        if editable {
            ZStack(alignment: .topLeading) {
                if card.issue.isEmpty {
                    Text(center.t("feedback.placeholder"))
                        .font(.appCaption)
                        .foregroundStyle(Color.appMuted)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
                TextEditor(text: issue)
                    .font(.appCaption)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 70, maxHeight: 140)
            }
            .padding(4)
            .background(Color.appField)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            Toggle(center.t("feedback.includeLogs"), isOn: logs)
                .toggleStyle(.checkbox)
                .font(.appSmall)
            Text(center.t("feedback.privacy"))
                .font(.system(size: 11))
                .foregroundStyle(Color.appMuted)
            HStack {
                Button(center.t("feedback.send")) { center.submitFeedback(messageID) }
                    .buttonStyle(.borderedProminent)
                Button(center.t("feedback.cancel")) { center.cancelCard(messageID) }
                    .buttonStyle(.bordered)
            }
            .controlSize(.small)
        } else {
            Text(card.issue)
                .font(.appCaption)
                .foregroundStyle(Color.appText)
                .lineLimit(4)
            status
        }
    }

    @ViewBuilder
    private var prepare: some View {
        Text(card.interviewTitle ?? "")
            .font(.appCaptionMedium)
            .foregroundStyle(Color.appText)
        if card.state == .draft {
            HStack {
                Button(center.t("prepare.ok")) {
                    center.confirmPrepare(messageID, validIDs: Set(interviews.map(\.id)))
                }
                .buttonStyle(.borderedProminent)
                Button(center.t("feedback.cancel")) { center.updateCard(messageID) { $0.state = .cancelled } }
                    .buttonStyle(.bordered)
            }
            .controlSize(.small)
        } else {
            status
        }
    }

    @ViewBuilder
    private var status: some View {
        switch card.state {
        case .sending:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(center.t("feedback.sending")).font(.appSmall).foregroundStyle(Color.appMuted)
            }
        case .sent:
            Text("✅ " + (card.resultCode ?? "")).font(.appSmall.monospaced())
        case .done:
            Text("✅").font(.appSmall)
        case .cancelled:
            Text("—").font(.appSmall).foregroundStyle(Color.appMuted)
        default:
            EmptyView()
        }
    }
}

// MARK: - Helpers

enum JomiMarkdown {
    /// Paragraphs, "- " / "1." lists, **bold**, `code` and [links](https://…) (the subset the help docs and spec strings use).
    static func render(_ text: String) -> AttributedString {
        let lines = text.components(separatedBy: "\n").map { line -> String in
            if line.hasPrefix("- ") { return "•  " + line.dropFirst(2) }
            if line.hasPrefix("## ") { return "**" + line.dropFirst(3) + "**" }
            return line
        }
        let source = lines.joined(separator: "\n")
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var rendered = try? AttributedString(markdown: source, options: options) else { return AttributedString(text) }
        // Help text can come from the server: only https links stay clickable.
        for run in rendered.runs where run.link != nil && run.link?.scheme?.lowercased() != "https" {
            rendered[run.range].link = nil
        }
        return rendered
    }
}

/// Wraps chips onto as many lines as needed.
struct JomiFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += row + spacing
                x = 0
                row = 0
            }
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += row + spacing
                x = bounds.minX
                row = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}
#endif
