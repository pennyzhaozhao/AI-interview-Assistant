import SwiftUI
import SwiftData
import Combine
import CoreImage
import CoreImage.CIFilterBuiltins
#if os(macOS)
import AppKit
#else
import UIKit
#endif

private struct SetupLinkCopyButton: View {
    let url: String
    let displayText: String
    @State private var copyFeedbackID: UUID?

    var body: some View {
        Button {
            #if os(macOS)
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setString(url, forType: .string) else { return }
            #else
            UIPasteboard.general.string = url
            #endif
            copyFeedbackID = UUID()
        } label: {
            HStack(spacing: 5) {
                Text(displayText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: copyFeedbackID == nil ? "doc.on.doc" : "hand.thumbsup")
            }
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(Color.appPrimary)
        }
        .buttonStyle(.plain)
        .help(L.t("Click to copy"))
        .task(id: copyFeedbackID) { [feedbackID = copyFeedbackID] in
            guard let feedbackID else { return }
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            if copyFeedbackID == feedbackID { copyFeedbackID = nil }
        }
    }
}

struct SetupView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Query(sort: \KnowledgeBase.updatedAt, order: .reverse) private var knowledgeBases: [KnowledgeBase]
    @Query(sort: \ScheduledInterview.startAt) private var scheduledInterviews: [ScheduledInterview]
    @AppStorage(AppPreferenceKey.currentScheduledInterviewId) private var currentInterviewID = ""

    @Binding var activeIDs: Set<UUID>
    var onOpenKnowledge: () -> Void = {}
    var onOpenAPISettings: () -> Void = {}
    var onOpenSchedule: () -> Void = {}
    var preparedInterviewID: UUID?
    var onPreparedInterviewConsumed: () -> Void = {}
    var onOpenMockInterview: (MockInterviewLaunchConfig) -> Void = { _ in }

    @State private var host = ""
    @State private var role = ""
    @State private var jobDescription = ""
    @State private var companyName = ""
    @State private var companyWebsite = ""
    @State private var companyNotes = ""
    @State private var companyNotesEditorController = MarkdownEditorController()
    @State private var isParsingCompanyWebsite = false
    @State private var companyParseStatus = ""
    @State private var workspaceHighlight = false
    @State private var prepareToast = ""
    @State private var usedDefaultKB = false
    @State private var showReceiver = false
    @State private var session: InterviewSession?
    @State private var isStartingInterview = false
    @State private var selectedProvider: AIProvider = AIProvider.productionDefault
    @State private var selectedModel = AIProvider.productionDefault.defaultModel
    @State private var showMockOptions = false
    @State private var showFormalOptions = false
    @State private var showActiveInterviewAlert = false
    @State private var formalUsesDualDevice = true
    @State private var dualMethod = 0
    @State private var dualAnswerOnly = false
    @State private var dualTextOpacity = 0.34
    @AppStorage(AppPreferenceKey.floatingTextHideSeconds) private var floatingHideSeconds = 5.0
    @AppStorage(AppPreferenceKey.floatingTextFontSize) private var floatingTextFontSize = 22.0
    @State private var dualPreviewOffset: CGSize = .zero
    @State private var dualPreviewDragStart: CGSize = .zero
    #if os(macOS)
    @State private var dualPreviewScreenPosition: CGPoint?
    @State private var formalDirectorServer: TCPLineServer?
    #endif
    @State private var receiverAudioPolicy: PrompterAudioPolicy = .standard
    @AppStorage(AppPreferenceKey.interviewerLanguage) private var interviewerLanguageRaw = MockInterviewLanguage.followApp.rawValue
    #if os(macOS)
    @AppStorage(AppPreferenceKey.hideDockIcon) private var hideDockIcon = false
    @AppStorage(AppPreferenceKey.showShortcutHintDuringInterview) private var showShortcutHint = true
    @State private var floatingReceiver: NSWindowController?
    @State private var shortcutHintController: NSWindowController?
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: isCompact ? 18 : 24) {
                currentInterviewBar
                hero

                if isCompact {
                    VStack(spacing: 16) {
                        roleCard
                    }
                } else {
                    desktopWorkflow
                }
            }
            .padding(isCompact ? 16 : 32)
            .padding(.bottom, isCompact ? 120 : 40)
            .frame(maxWidth: 1180, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color.clear)
        .onAppear {
            loadWorkspaceForSelection(highlight: preparedInterviewID != nil, prepared: preparedInterviewID != nil)
            if preparedInterviewID != nil { onPreparedInterviewConsumed() }
            loadAISelection()
            applyDefaultKBSelection()
        }
        .onChange(of: role) { _, newValue in
            if let currentInterview { currentInterview.role = newValue; touchCurrentInterview() }
            else { modelContext.setSetting("last_role", value: newValue) }
        }
        .onChange(of: jobDescription) { _, newValue in
            if let currentInterview { currentInterview.jobDescription = newValue; touchCurrentInterview() }
            else { modelContext.setSetting("last_job_description", value: newValue) }
        }
        .onChange(of: companyName) { _, newValue in
            if let currentInterview { currentInterview.company = newValue; touchCurrentInterview() }
            else { modelContext.setSetting("last_company_name", value: newValue) }
        }
        .onChange(of: companyWebsite) { _, newValue in
            modelContext.setSetting("last_company_website", value: newValue)
        }
        .onChange(of: companyNotes) { _, newValue in
            if let currentInterview { currentInterview.companyInfo = newValue; touchCurrentInterview() }
            else { modelContext.setSetting("last_company_notes", value: newValue) }
        }
        .onChange(of: activeIDs) { _, newValue in
            if let currentInterview { currentInterview.knowledgeBaseIds = Array(newValue); touchCurrentInterview() }
            else if let data = try? JSONEncoder().encode(Array(newValue)), let value = String(data: data, encoding: .utf8) {
                modelContext.setSetting("last_active_knowledge_base_ids", value: value)
            }
        }
        .onChange(of: currentInterviewID) { _, _ in loadWorkspaceForSelection(highlight: true) }
        .onChange(of: knowledgeBases.count) { _, _ in applyDefaultKBSelection() }
        .receiverPresentation(isPresented: $showReceiver) {
            if let session {
                ReceiverContainerView(session: session, host: "", audioPolicy: receiverAudioPolicy)
            }
        }
        .sheet(isPresented: $showFormalOptions) { formalOptionsSheet }
        #if os(macOS)
        .alert(L.t("Interview in progress"), isPresented: $showActiveInterviewAlert) {
            Button(L.t("End Interview"), role: .destructive) {
                NotificationCenter.default.post(name: PrompterHotkey.exitDualDeviceMode.notification, object: nil)
            }
            Button(L.t("Cancel"), role: .cancel) {}
        } message: {
            Text(String(format: L.t("The user is already interviewing (%@). End the current interview before starting another one."), InterviewWindowPresence.activeMode))
        }
        #endif
        .overlay(alignment: .top) {
            if !prepareToast.isEmpty {
                Label(prepareToast, systemImage: "checkmark.circle.fill")
                    .font(.appCaptionMedium).foregroundStyle(Color.white).padding(.horizontal, 18).frame(height: 44)
                    .background(Color.appGreen).clipShape(Capsule()).padding(.top, 18).transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    private var currentInterviewBar: some View {
        HStack(spacing: 14) {
            Text(L.t("Current Interview")).font(.appCaptionMedium).foregroundStyle(Color.appMuted)
            Menu {
                Button(L.t("No Interview (Free Draft)")) { currentInterviewID = "" }
                if !upcomingInterviews.isEmpty { Divider() }
                ForEach(upcomingInterviews) { interview in
                    Button("\(interview.company) · \(interview.role) · \(interview.round)") { currentInterviewID = interview.id.uuidString }
                }
                Divider()
                Button(L.t("New Interview")) { onOpenSchedule() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: currentInterview == nil ? "doc.text" : "calendar.badge.checkmark")
                    Text(currentInterview.map { "\($0.company) · \($0.role) · \($0.round)" } ?? L.t("No Interview (Free Draft)"))
                        .lineLimit(1)
                    Image(systemName: "chevron.down").font(.appSmall)
                }
                .font(.appCaptionMedium).foregroundStyle(Color.appText).padding(.horizontal, 14).frame(height: 40)
                .background(Color.appButton).clipShape(RoundedRectangle(cornerRadius: 13))
            }
            .menuStyle(.borderlessButton)
            if let currentInterview {
                Spacer()
                Text(currentInterview.startAt.formatted(date: .abbreviated, time: .shortened)).font(.appCaption).foregroundStyle(Color.appMuted)
                Button(L.t("View in Schedule"), action: onOpenSchedule).buttonStyle(.plain).font(.appCaptionMedium).foregroundStyle(Color.appPrimary)
            } else { Spacer() }
        }
        .padding(.horizontal, 18).frame(minHeight: 58).background(Color.appSurface.opacity(0.75))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.appBorder)).clipShape(RoundedRectangle(cornerRadius: 18))
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Jomi")
                        .font(isCompact ? .appTitleCompact : .appTitle)
                }
                Spacer(minLength: 12)
                if !isCompact {
                    StatusPill(text: knowledgeCountText, tint: .appPrimary)
                }
            }

            if isCompact {
                StatusPill(text: knowledgeCountText, tint: .appPrimary)
            }

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: 16) {
                    startButton
                    mockInterviewButton
                    Spacer()
                    heroKnowledgePicker
                    .frame(width: 360)
                }
                VStack(alignment: .leading, spacing: 14) {
                    startButton
                    mockInterviewButton
                    heroKnowledgePicker
                }
            }
        }
        .premiumCard(padding: isCompact ? 20 : 28)
        .sheet(isPresented: $showMockOptions) {
            mockOptionsSheet
        }
    }

    private var desktopWorkflow: some View {
        VStack(spacing: 24) {
            roleCard
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var startButton: some View {
        Button {
            #if os(macOS)
            guard !InterviewWindowPresence.hasOpenBoards else {
                showActiveInterviewAlert = true
                return
            }
            #endif
            prepareFormalOptions()
        } label: {
            HStack(spacing: 8) {
                Image("StartInterviewIcon")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 17, height: 17)
                Text(isStartingInterview ? L.t("Starting...") : L.t("Formal Interview"))
            }
                .frame(maxWidth: isCompact ? .infinity : nil)
        }
        .buttonStyle(AppButtonStyle(prominent: true))
        .disabled(isStartingInterview)
    }

    private func prepareFormalOptions() {
        #if os(macOS)
        formalDirectorServer?.stop()
        let server = TCPLineServer()
        server.start()
        _ = server.prepareRemoteControl()
        formalDirectorServer = server
        #endif
        showFormalOptions = true
    }

    private func cancelFormalOptions() {
        #if os(macOS)
        formalDirectorServer?.stop()
        formalDirectorServer = nil
        #endif
        showFormalOptions = false
    }

    #if os(macOS)
    private var formalRemoteURL: String {
        formalDirectorServer?.remoteControlURL ?? "http://\(LocalNetworkInfo.preferredIPAddress()):9999"
    }
    #endif

    private var formalOptionsSheet: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L.t("Choose Interview Mode")).font(.appSection)
                    Text(L.t("Choose the devices and interaction method for this interview.")).font(.appBody).foregroundStyle(Color.appMuted)
                }
                Spacer()
                Button { cancelFormalOptions() } label: { Image(systemName: "xmark").frame(width: 32, height: 32).background(Color.appButton).clipShape(Circle()) }.buttonStyle(.plain)
            }
            HStack(spacing: 14) {
                formalModeCard(title: L.t("Dual-device Mode"), subtitle: L.t("Connect a second device for discreet assistance."), icon: "macbook.and.iphone", selected: formalUsesDualDevice) { formalUsesDualDevice = true }
                formalModeCard(title: L.t("Computer Mode"), subtitle: L.t("Use the existing prompt board on this computer."), icon: "laptopcomputer", selected: !formalUsesDualDevice) { formalUsesDualDevice = false }
            }
            if formalUsesDualDevice {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L.t("Interaction Method")).font(.appBodyMedium)
                    MethodSegmentedTabs(
                        selection: $dualMethod,
                        titles: [L.t("Scan to Connect"), L.t("Floating Text"), L.t("Remote Control")]
                    )
                    if dualMethod == 0 { scanConnectionPanel }
                    else if dualMethod == 1 { floatingTextPanel }
                    else { remoteControlPanel }
                }
                .padding(18)
                .background(Color.appSurface)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.appBorder))
                .overlay(alignment: .topTrailing) {
                    if dualMethod == 1 {
                        Text("—")
                            .font(.system(size: floatingTextFontSize, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(dualTextOpacity))
                            .blendMode(.difference)
                            #if os(macOS)
                            .background(FloatingPreviewPositionReader(screenPosition: $dualPreviewScreenPosition))
                            #endif
                            .padding(14)
                            .offset(dualPreviewOffset)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture()
                                    .onChanged { value in
                                        dualPreviewOffset = CGSize(
                                            width: dualPreviewDragStart.width + value.translation.width,
                                            height: dualPreviewDragStart.height + value.translation.height
                                        )
                                    }
                                    .onEnded { _ in dualPreviewDragStart = dualPreviewOffset }
                            )
                    }
                }
            }
            HStack {
                Text(L.t("Dual-device modes start muted. Use shortcuts or the companion device to switch audio modes.")).font(.appCaption).foregroundStyle(Color.appMuted)
                Spacer()
                Button(L.t("Cancel")) { cancelFormalOptions() }.buttonStyle(AppButtonStyle())
                Button(L.t("Continue")) {
                    #if os(macOS)
                    let usesDirectorServer = formalUsesDualDevice && (dualMethod == 0 || dualMethod == 2)
                    let directorServer = usesDirectorServer ? formalDirectorServer : nil
                    if formalUsesDualDevice && dualMethod == 2 {
                        directorServer?.enableRemoteControl(shareAudio: false)
                    } else if !usesDirectorServer {
                        formalDirectorServer?.stop()
                    }
                    formalDirectorServer = nil
                    #endif
                    showFormalOptions = false
                    let style: PrompterDisplayStyle = !formalUsesDualDevice ? .standard : dualMethod == 1 ? .floatingAnswer : .hiddenCompanion
                    let concise = formalUsesDualDevice && dualMethod != 2 && dualAnswerOnly
                    #if os(macOS)
                    let previewPosition = style == .floatingAnswer ? dualPreviewScreenPosition : nil
                    Task { await startInterview(displayStyle: style, concise: concise, textOpacity: dualTextOpacity, floatingHideSeconds: floatingHideSeconds, floatingTextFontSize: floatingTextFontSize, floatingPreviewPosition: previewPosition, directorServer: directorServer) }
                    #else
                    Task { await startInterview(displayStyle: style, concise: concise, textOpacity: dualTextOpacity, floatingHideSeconds: floatingHideSeconds, floatingTextFontSize: floatingTextFontSize) }
                    #endif
                }.buttonStyle(AppButtonStyle(prominent: true))
            }
        }.padding(28).frame(width: 780).background(Color.appBG)
        #if os(macOS)
        .onDisappear {
            formalDirectorServer?.stop()
            formalDirectorServer = nil
        }
        #endif
    }

    private func formalModeCard(title: String, subtitle: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { VStack(alignment: .leading, spacing: 12) { Image(systemName: icon).font(.system(size: 25)).foregroundStyle(selected ? Color.appPrimary : Color.appMuted); Text(title).font(.appBodyMedium); Text(subtitle).font(.appCaption).foregroundStyle(Color.appMuted) }.frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading).padding(18).background(selected ? Color.appPrimary.opacity(0.08) : Color.appField).clipShape(RoundedRectangle(cornerRadius: 16)).overlay(RoundedRectangle(cornerRadius: 16).stroke(selected ? Color.appPrimary : Color.appBorder, lineWidth: selected ? 2 : 1)) }.buttonStyle(.plain)
    }

    private var scanConnectionPanel: some View {
        let address = "http://\(LocalNetworkInfo.preferredIPAddress()):9999"
        let url = "\(address)/?companion=1"
        return HStack(spacing: 22) {
            SetupQRCodeView(text: url).frame(width: 150, height: 150).padding(8).background(Color.white).clipShape(RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 10) {
                Text(L.t("Scan with a phone or another device")).font(.appBodyMedium)
                SetupLinkCopyButton(url: url, displayText: address)
                Toggle(L.t("Answer only (no explanation)"), isOn: $dualAnswerOnly)
                Text(L.t("After continuing, the computer prompt board stays hidden. Answers and audio controls appear on the companion device.")).font(.appCaption).foregroundStyle(Color.appMuted)
            }
        }
    }

    @ViewBuilder
    private var remoteControlPanel: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 22) {
                SetupQRCodeView(text: formalRemoteURL)
                    .frame(width: 150, height: 150)
                    .padding(8)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 9) {
                    Text(L.t("Control this Mac from another device"))
                        .font(.appBodyMedium)
                    SetupLinkCopyButton(url: formalRemoteURL, displayText: formalRemoteURL)
                    Label(L.t("Share without audio"), systemImage: "speaker.slash")
                        .font(.appCaption)
                        .foregroundStyle(Color.appMuted)
                    Text(L.t("Audio sharing is coming next. The current version shares the screen and accepts mouse, keyboard, scroll, and clipboard (Ctrl/⌘+C, Ctrl/⌘+V) input."))
                        .font(.appCaption)
                        .foregroundStyle(Color.appMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L.t("Keep both devices on the same trusted local network. The link contains a private session token."))
                        .font(.appCaption)
                        .foregroundStyle(Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            RemoteControlPermissionsView()
        }
        #else
        EmptyView()
        #endif
    }

    private var floatingTextPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(L.t("Answer only (no explanation)"), isOn: $dualAnswerOnly)
            HStack { Text(L.t("Text visibility")); Slider(value: $dualTextOpacity, in: 0...1); Text("\(Int((dualTextOpacity * 100).rounded()))%").monospacedDigit().frame(width: 46) }
            HStack { Text(L.t("Text size")); Slider(value: $floatingTextFontSize, in: 12...48, step: 1); Text("\(Int(floatingTextFontSize.rounded()))").monospacedDigit().frame(width: 46) }
            HStack(spacing: 8) {
                Text(L.t("Auto-hide after"))
                TextField("", value: $floatingHideSeconds, format: .number.precision(.fractionLength(0...1)))
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 72)
                    .onChange(of: floatingHideSeconds) { _, value in
                        let clamped = min(3600, max(0, value.isFinite ? value : 5))
                        if clamped != value { floatingHideSeconds = clamped }
                    }
                Text("s").foregroundStyle(Color.appMuted)
                Text(L.t("0 s keeps the text visible.")).font(.appCaption).foregroundStyle(Color.appMuted)
            }
            Text(L.t("The draggable text uses adaptive difference blending so it remains faintly readable across changing backgrounds.")).font(.appCaption).foregroundStyle(Color.appMuted)
        }
        .onAppear {
            floatingTextFontSize = min(48, max(12, floatingTextFontSize))
            dualPreviewOffset = .zero
            dualPreviewDragStart = .zero
            #if os(macOS)
            dualPreviewScreenPosition = nil
            #endif
        }
    }

    private var mockInterviewButton: some View {
        Button {
            showMockOptions = true
        } label: {
            HStack(spacing: 8) {
                Image("MockInterviewIcon")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 18, height: 18)
                Text(L.t("Mock Interview"))
            }
                .frame(maxWidth: isCompact ? .infinity : nil)
        }
        .buttonStyle(AppButtonStyle())
    }

    private var mockOptionsSheet: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L.t("Choose Interview Mode"))
                        .font(.appSection)
                    Text(L.t("Choose the role you want to play in this mock interview."))
                        .font(.appBody)
                        .foregroundStyle(Color.appMuted)
                }
                Spacer()
                Button {
                    showMockOptions = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color.appMuted)
                        .frame(width: 32, height: 32)
                        .background(Color.appButton)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 16) {
                mockPerspectiveCard(
                    title: L.t("Interviewer Perspective"),
                    subtitle: L.t("Ask interview questions and evaluate the candidate's answers."),
                    icon: "person.crop.rectangle"
                ) {
                    showMockOptions = false
                    Task { await startInterviewerPerspective() }
                }
                mockPerspectiveCard(
                    title: L.t("Candidate Perspective"),
                    subtitle: L.t("Answer realistic interview questions and practice your communication."),
                    icon: "person.bubble"
                ) {
                    showMockOptions = false
                    openMockInterview(questionCount: 6)
                }
            }
        }
        .padding(32)
        .frame(width: 760)
        .background(Color.appBG)
    }

    private func mockPerspectiveCard(title: String, subtitle: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: icon)
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(Color.appPrimary)
                    .frame(width: 54, height: 54)
                    .background(Color.appPrimary.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                HStack {
                    Text(title).font(.appSection)
                    Spacer()
                    Image(systemName: "arrow.right")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.appPrimary)
                }
                Text(subtitle)
                    .font(.appBody)
                    .foregroundStyle(Color.appMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Color.appText)
            .padding(24)
            .frame(maxWidth: .infinity, minHeight: 220, alignment: .topLeading)
            .background(Color.appSurface)
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.appBorder, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var interviewerLanguage: MockInterviewLanguage {
        MockInterviewLanguage(rawValue: interviewerLanguageRaw) ?? .followApp
    }

    private func openMockInterview(questionCount: Int) {
        let model = validModel(selectedModel, for: selectedProvider)
        if currentInterview == nil {
            modelContext.setSetting("last_role", value: role)
            modelContext.setSetting("last_job_description", value: jobDescription)
        }
        modelContext.setSetting("api_provider", value: selectedProvider.rawValue)
        modelContext.setSetting("api_model", value: model)
        modelContext.setSetting("api_model_\(selectedProvider.rawValue)", value: model)
        try? modelContext.save()
        onOpenMockInterview(
            MockInterviewLaunchConfig(
                role: role,
                jobDescription: jobDescription,
                activeKBIds: activeIDs,
                scheduledInterviewId: currentInterview?.id,
                language: interviewerLanguage,
                questionCount: questionCount
            )
        )
    }

    private var roleCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                cardHeader(L.t("Role"), subtitle: L.t("Shape the interview around the exact opportunity."), icon: "PositionIcon")
                Spacer()
                if currentInterview != nil {
                    Label(L.t("Changes save automatically to this interview"), systemImage: "checkmark.circle.fill")
                        .font(.appSmall).foregroundStyle(Color.appGreen)
                }
            }
            labeledField(L.t("Target role")) {
                TextField("Product Designer at Linear", text: $role)
                    .textFieldStyle(.plain)
                    .darkField()
            }
            labeledField(L.t("Job description")) {
                jobDescriptionEditor
            }
            Divider()
                .overlay(Color.appBorder)
            companyResearchSection
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .premiumCard()
        .overlay {
            RoundedRectangle(cornerRadius: AppRadius.card).stroke(Color.appPrimary.opacity(workspaceHighlight ? 0.9 : 0), lineWidth: 3)
        }
    }

    private var companyResearchSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardHeader(
                L.t("Company Introduction"),
                subtitle: L.t("Record the website, business, compensation structure, and company understanding you may be asked about in interviews."),
                icon: "BuildingOfficeIcon"
            )
            labeledField(L.t("Company Name")) {
                TextField(L.t("For example: Linear / DeepSeek / ByteDance"), text: $companyName)
                    .textFieldStyle(.plain)
                    .darkField()
            }
            labeledField(L.t("Company Website")) {
                HStack(spacing: 10) {
                    TextField("https://company.com", text: $companyWebsite)
                        .textFieldStyle(.plain)
                        .hostInputTraits()

                    Button {
                        Task { await parseCompanyWebsite() }
                    } label: {
                        Label(isParsingCompanyWebsite ? L.t("Parsing") : L.t("Parse Website"), systemImage: "sparkle.magnifyingglass")
                    }
                    .buttonStyle(AppButtonStyle())
                    .disabled(companyWebsite.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isParsingCompanyWebsite)
                }
            }
            labeledField(L.t("Company Notes")) {
                companyNotesEditor
            }
            if !companyParseStatus.isEmpty {
                Text(companyParseStatus)
                    .font(.appSmall)
                    .foregroundStyle(companyParseStatus.contains("失败") ? Color.appDanger : Color.appMuted)
            }
        }
    }

    private var jobDescriptionEditor: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $jobDescription)
                .scrollContentBackground(.hidden)
                .frame(minHeight: isCompact ? 120 : 140)

            if jobDescription.isEmpty {
                Text(L.t("Paste the job description, responsibilities, or requirements here."))
                    .font(.appBody)
                    .foregroundStyle(Color.appMuted)
                    .padding(.top, 8)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
            }
        }
        .darkField()
    }

    private var companyNotesEditor: some View {
        VStack(spacing: 0) {
            MarkdownFormatToolbar(controller: companyNotesEditorController)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            Divider()
            MarkdownTextEditor(text: $companyNotes, controller: companyNotesEditorController)
                .frame(minHeight: isCompact ? 190 : 240)
        }
        .darkField()
    }

    private var heroKnowledgePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                onOpenKnowledge()
            } label: {
                HStack(spacing: 12) {
                    Image("LibraryIcon")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 18, height: 18)
                        .foregroundStyle(Color.appPrimary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(knowledgePickerTitle)
                            .font(.appCaptionMedium)
                            .foregroundStyle(Color.appText)
                            .lineLimit(1)
                        Text(knowledgePickerSubtitle)
                            .font(.appSmall)
                            .foregroundStyle(Color.appMuted)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.appMuted)
                }
                .padding(.horizontal, 14)
                .frame(height: 56)
                .background(Color.appField)
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.input, style: .continuous))
            }
            .buttonStyle(.plain)

            HStack(spacing: 8) {
                Text(knowledgeCountText)
                    .font(.appCaption)
                    .foregroundStyle(Color.appMuted)
                Spacer()
                Button(enabledKnowledgeBases.isEmpty ? L.t("Choose Knowledge") : L.t("Manage Knowledge")) {
                    onOpenKnowledge()
                }
                .font(.appCaptionMedium)
                .buttonStyle(.plain)
                .foregroundStyle(Color.appPrimary)
            }
            if !knowledgeBases.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(knowledgeBases) { base in
                            Button {
                                if activeIDs.contains(base.id) { activeIDs.remove(base.id) }
                                else { activeIDs.insert(base.id) }
                            } label: {
                                Label(base.name, systemImage: activeIDs.contains(base.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.appSmall).foregroundStyle(activeIDs.contains(base.id) ? Color.appPrimary : Color.appMuted)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var knowledgeCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            cardHeader(L.t("Knowledge"), subtitle: enabledKnowledgeBases.isEmpty ? L.t("No knowledge selected") : L.t("Enabled for this interview"), icon: "LibraryIcon")

            if enabledKnowledgeBases.isEmpty {
                Text(L.t("No knowledge base is enabled for this interview."))
                    .font(.appBody)
                    .foregroundStyle(Color.appMuted)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(enabledKnowledgeBases) { kb in
                        enabledKnowledgeRow(kb)
                    }
                }
            }

            Button {
                onOpenKnowledge()
            } label: {
                Label(enabledKnowledgeBases.isEmpty ? L.t("Choose Knowledge") : L.t("Manage Knowledge"), systemImage: "folder")
                    .frame(maxWidth: isCompact ? .infinity : nil)
            }
            .buttonStyle(AppButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .premiumCard()
    }

    private func enabledKnowledgeRow(_ kb: KnowledgeBase) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.appGreen)
            VStack(alignment: .leading, spacing: 3) {
                Text(kb.name)
                    .font(.appCaptionMedium)
                    .foregroundStyle(Color.appText)
                let enabledSourceCount = kb.entries.filter(\.isEnabled).count
                Text(sourceCountText(enabledSourceCount))
                    .font(.appSmall)
                    .foregroundStyle(Color.appMuted)
            }
            Spacer()
        }
        .padding(12)
        .background(Color.appField)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func cardHeader(_ title: String, subtitle: String, icon: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(icon)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 20, height: 20)
                .foregroundStyle(Color.appPrimary)
                .frame(width: 36, height: 36)
                .background(Color.appPrimary.opacity(0.13))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.appSection)
                Text(subtitle)
                    .font(.appCaption)
                    .foregroundStyle(Color.appMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func labeledField<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.appCaptionMedium)
                .foregroundStyle(Color.appMuted)
            content()
        }
    }

    private var enabledKnowledgeBases: [KnowledgeBase] {
        knowledgeBases.filter { activeIDs.contains($0.id) }
    }

    private var homeModelOptions: [HomeModelOption] {
        let options = AIProvider.productionOptions.map { provider in
            HomeModelOption(provider: provider, model: storedModel(for: provider))
        }
        return options.reduce(into: [HomeModelOption]()) { result, option in
            if !result.contains(where: { $0.model == option.model }) {
                result.append(option)
            }
        }
    }

    private var knowledgeCountText: String {
        let count = enabledKnowledgeBases.count
        if AppLanguage.current == .chinese {
            return "\(count) 个知识库"
        }
        return "\(count) \(count == 1 ? "knowledge base" : "knowledge bases")"
    }

    private var knowledgePickerTitle: String {
        if enabledKnowledgeBases.isEmpty {
            return L.t("Choose Knowledge")
        }
        if enabledKnowledgeBases.count == 1 {
            return enabledKnowledgeBases[0].name
        }
        return knowledgeCountText
    }

    private var knowledgePickerSubtitle: String {
        if enabledKnowledgeBases.isEmpty {
            return L.t("No knowledge selected")
        }
        let sourceCount = enabledKnowledgeBases.reduce(0) { total, kb in
            total + kb.entries.filter(\.isEnabled).count
        }
        return sourceCountText(sourceCount)
    }

    private func sourceCountText(_ count: Int) -> String {
        if AppLanguage.current == .chinese {
            return "\(count) 个来源"
        }
        return "\(count) \(count == 1 ? "source" : "sources")"
    }

    private var isCompact: Bool {
        horizontalSizeClass == .compact
    }

    private var currentInterview: ScheduledInterview? {
        guard let id = UUID(uuidString: currentInterviewID) else { return nil }
        return scheduledInterviews.first { $0.id == id }
    }

    private var upcomingInterviews: [ScheduledInterview] {
        scheduledInterviews.filter { $0.startAt >= .now && $0.status == .pending }
    }

    private func loadWorkspaceForSelection(highlight: Bool = false, prepared: Bool = false) {
        companyWebsite = modelContext.setting("last_company_website")
        host = modelContext.setting("last_host")
        if let currentInterview {
            role = currentInterview.role
            jobDescription = currentInterview.jobDescription
            companyName = currentInterview.company
            companyNotes = currentInterview.companyInfo
            activeIDs = Set(currentInterview.knowledgeBaseIds)
        } else {
            if !currentInterviewID.isEmpty { currentInterviewID = "" }
            role = modelContext.setting("last_role")
            jobDescription = modelContext.setting("last_job_description")
            companyName = modelContext.setting("last_company_name")
            companyNotes = modelContext.setting("last_company_notes")
            if let data = modelContext.setting("last_active_knowledge_base_ids").data(using: .utf8),
               let ids = try? JSONDecoder().decode([UUID].self, from: data) {
                activeIDs = Set(ids)
            } else { activeIDs = [] }
        }
        guard highlight else { return }
        withAnimation(.easeOut(duration: 0.15)) { workspaceHighlight = true }
        if prepared, let currentInterview {
            prepareToast = String(format: L.t("Loaded “%@ · %@”. Good luck!"), currentInterview.company, currentInterview.round)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(.easeInOut(duration: 0.3)) { workspaceHighlight = false; prepareToast = "" }
        }
    }

    private func touchCurrentInterview() {
        currentInterview?.updatedAt = .now
        try? modelContext.save()
    }

    private func clearWorkspaceDrafts() {
        role = ""
        jobDescription = ""
        companyName = ""
        companyWebsite = ""
        companyNotes = ""
        companyParseStatus = ""
        activeIDs.removeAll()
        usedDefaultKB = true
    }

    private func applyDefaultKBSelection() {
        guard !usedDefaultKB else { return }
        if currentInterview != nil { usedDefaultKB = true; return }
        if activeIDs.isEmpty {
            activeIDs = Set(knowledgeBases.filter { $0.name == "UI/UX 经历" }.map(\.id))
        }
        usedDefaultKB = true
    }

    private func loadAISelection() {
        let storedProvider = AIProvider(rawValue: modelContext.setting("api_provider", default: AIProvider.productionDefault.rawValue)) ?? AIProvider.productionDefault
        selectedProvider = AIProvider.productionOptions.contains(storedProvider) ? storedProvider : AIProvider.productionDefault
        selectedModel = AIService.storedModel(for: selectedProvider, in: modelContext)
    }

    /// Any stored model is kept: built-in, fetched from the provider, or typed in by the user.
    private func validModel(_ storedValue: String, for provider: AIProvider) -> String {
        let value = storedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? provider.defaultModel : value
    }

    private func storedModel(for provider: AIProvider) -> String {
        AIService.storedModel(for: provider, in: modelContext)
    }

    private func clearHost() {
        host = ""
        modelContext.setSetting("last_host", value: "")
    }

    @MainActor
    private func parseCompanyWebsite() async {
        guard !isParsingCompanyWebsite else { return }
        let url = companyWebsite.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        isParsingCompanyWebsite = true
        companyParseStatus = L.t("Parsing the company website and generating a research summary...")
        defer { isParsingCompanyWebsite = false }
        do {
            let summary = try await WebsiteResearchService.researchCompany(
                from: url,
                config: AIService.config(from: modelContext),
                answerLanguage: companyResearchLanguage
            )
            let block = """

            \(L.t("Website research summary (please review manually):"))
            \(summary)
            """
            companyNotes = companyNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? block.trimmingCharacters(in: .whitespacesAndNewlines)
                : "\(companyNotes.trimmingCharacters(in: .whitespacesAndNewlines))\n\(block)"
            companyParseStatus = L.t("Company research summary generated. Please review it quickly before the interview.")
        } catch {
            companyParseStatus = String(format: L.t("Parsing failed: %@. You can fill in the company notes manually."), error.localizedDescription)
        }
    }

    private var companyResearchLanguage: MockInterviewLanguage {
        MockInterviewLanguage(rawValue: interviewerLanguageRaw) ?? .followApp
    }

    private func interviewContext(role: String, jobDescription: String) -> String {
        var parts: [String] = []
        if !role.isEmpty {
            parts.append("Role applying for: \(role)")
        }
        let cleanJobDescription = jobDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanJobDescription.isEmpty {
            parts.append("""
            Job description / company needs:
            \(cleanJobDescription)

            Tailor answers to this job description. Emphasize relevant skills, examples, language, responsibilities, and business priorities from the posting when they fit the question.
            """)
        }
        let cleanCompanyName = companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCompanyWebsite = companyWebsite.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCompanyNotes = companyNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanCompanyName.isEmpty || !cleanCompanyWebsite.isEmpty || !cleanCompanyNotes.isEmpty {
            parts.append("""
            Company research:
            Company name: \(cleanCompanyName.isEmpty ? "Not provided" : cleanCompanyName)
            Website: \(cleanCompanyWebsite.isEmpty ? "Not provided" : cleanCompanyWebsite)

            Notes:
            \(cleanCompanyNotes)

            Use this when the interviewer asks about company understanding, motivation, compensation structure, product, users, market, or why this company. Do not overstate facts that are not in these notes.
            """)
        }
        return parts.joined(separator: "\n\n")
    }

    @MainActor
    private func startInterview(
        displayStyle: PrompterDisplayStyle = .standard,
        concise: Bool = false,
        textOpacity: Double = 0.34,
        floatingHideSeconds: Double = 5,
        floatingTextFontSize: Double = 22,
        floatingPreviewPosition: CGPoint? = nil,
        directorServer: TCPLineServer? = nil
    ) async {
        guard !isStartingInterview else { return }
        isStartingInterview = true
        defer { isStartingInterview = false }

        await Task.yield()
        let cleanRole = role.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleRole = cleanRole.isEmpty ? "Local Interview" : cleanRole
        var context = interviewContext(role: cleanRole, jobDescription: jobDescription)
        if concise { context += "\n\n" + KnowledgeContextBuilder.answerOnlyMarker }
        let newSession = InterviewSession(
            title: titleRole,
            role: cleanRole,
            context: context,
            activeKBIds: Array(activeIDs),
            scheduledInterviewId: currentInterview?.id
        )
        modelContext.insert(newSession)
        if currentInterview == nil {
            modelContext.setSetting("last_role", value: role)
            modelContext.setSetting("last_job_description", value: jobDescription)
            modelContext.setSetting("last_company_name", value: companyName)
            modelContext.setSetting("last_company_notes", value: companyNotes)
        }
        modelContext.setSetting("last_company_website", value: companyWebsite)
        modelContext.setSetting("last_host", value: "")
        let model = validModel(selectedModel, for: selectedProvider)
        modelContext.setSetting("api_model", value: model)
        modelContext.setSetting("api_model_\(selectedProvider.rawValue)", value: model)
        try? modelContext.save()
        session = newSession
        receiverAudioPolicy = displayStyle == .standard ? .standard : .allModesMutedDefault
        #if os(macOS)
        NSApp.windows.compactMap { $0 as? PrompterPanel }.forEach { $0.close() }
        shortcutHintController?.close()
        shortcutHintController = nil
        floatingReceiver = nil
        var controller: NSWindowController!
        var hintController: ShortcutHintWindowController?
        var didClose = false
        let isDualDevice = displayStyle != .standard
        InterviewWindowPresence.activeMode = displayStyle == .hiddenCompanion
            ? (directorServer?.isRemoteControlEnabled == true
                ? L.t("Dual-device mode — Remote Control")
                : L.t("Dual-device mode — Scan to Connect"))
            : displayStyle == .floatingAnswer
                ? L.t("Dual-device mode — Floating Text")
                : L.t("Formal Interview")
        let root = ReceiverContainerView(session: newSession, host: "", audioPolicy: receiverAudioPolicy, displayStyle: displayStyle, floatingTextOpacity: textOpacity, floatingHideSeconds: floatingHideSeconds, floatingTextFontSize: floatingTextFontSize, directorServer: directorServer, closeWindow: {
            // Can be reached twice (hotkey, companion page, close button); clean up only once.
            guard !didClose else { return }
            didClose = true
            // Stops remote control first (releases held mouse buttons, rejects further input),
            // then the HTTP listener, its connections and the session token.
            directorServer?.disableRemoteControl()
            directorServer?.stop()
            if isDualDevice {
                PrompterHotkeyRegistry.setScreenshotSession(false)
                PrompterHotkeyRegistry.setDualDeviceSession(false)
            }
            hintController?.close()
            shortcutHintController = nil
            controller?.close()
            if floatingReceiver === controller {
                floatingReceiver = nil
            }
            // InterviewWindowPresence brings the main window back when the board closes.
        })
            .modelContext(modelContext)
        controller = FloatingWindowController(rootView: root)
        floatingReceiver = controller
        controller.window?.orderFrontRegardless()
        if isDualDevice {
            // Hold the exit shortcut for the whole dual-device session (the board itself is hidden).
            PrompterHotkeyRegistry.setDualDeviceSession(true)
        }
        if displayStyle == .floatingAnswer,
           let previewPosition = floatingPreviewPosition,
           let panel = controller.window as? PrompterPanel {
            panel.moveFloating(to: NSPoint(
                x: previewPosition.x - 18,
                y: previewPosition.y - panel.frame.height + 18
            ))
        }
        if showShortcutHint {
            let hint = ShortcutHintWindowController()
            hintController = hint
            shortcutHintController = hint
            hint.show()
        }
        if displayStyle == .hiddenCompanion {
            controller.window?.alphaValue = 0.001
            controller.window?.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        }
        #else
        showReceiver = true
        #endif
    }

    @MainActor
    private func startInterviewerPerspective() async {
        guard !isStartingInterview else { return }
        isStartingInterview = true
        defer { isStartingInterview = false }

        let cleanRole = role.trimmingCharacters(in: .whitespacesAndNewlines)
        let newSession = InterviewSession(
            title: cleanRole.isEmpty ? L.t("Mock Interview · Interviewer") : "\(L.t("Mock Interview · Interviewer")) - \(cleanRole)",
            role: cleanRole,
            context: interviewContext(role: cleanRole, jobDescription: jobDescription),
            activeKBIds: Array(activeIDs),
            kind: .formal,
            scheduledInterviewId: currentInterview?.id
        )
        modelContext.insert(newSession)
        try? modelContext.save()
        session = newSession
        receiverAudioPolicy = .microphoneAndMuted

        #if os(macOS)
        NSApp.windows.compactMap { $0 as? PrompterPanel }.forEach { $0.close() }
        shortcutHintController?.close()
        shortcutHintController = nil
        floatingReceiver = nil
        var controller: NSWindowController!
        var hintController: ShortcutHintWindowController?
        let root = ReceiverContainerView(
            session: newSession,
            host: "",
            audioPolicy: .microphoneAndMuted,
            closeWindow: {
                hintController?.close()
                shortcutHintController = nil
                controller?.close()
                if floatingReceiver === controller { floatingReceiver = nil }
            }
        )
        .modelContext(modelContext)
        controller = FloatingWindowController(rootView: root)
        floatingReceiver = controller
        controller.window?.orderFrontRegardless()
        if showShortcutHint {
            let hint = ShortcutHintWindowController()
            hintController = hint
            shortcutHintController = hint
            hint.show()
        }
        #else
        showReceiver = true
        #endif
    }
}

#if os(macOS)
/// Segmented tabs styled like the Windows app: equal-width segments in a light rounded track,
/// the selected one filled with the accent color.
private struct MethodSegmentedTabs: View {
    @Binding var selection: Int
    let titles: [String]
    @State private var hovered: Int?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(titles.indices, id: \.self) { index in
                let selected = selection == index
                Button {
                    selection = index
                } label: {
                    Text(titles[index])
                        .font(.system(size: 14, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.white : Color.appText)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(selected ? Color.appPrimary : (hovered == index ? Color.appText.opacity(0.06) : Color.clear))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in hovered = inside ? index : (hovered == index ? nil : hovered) }
            }
        }
        .padding(2)
        .frame(width: 460, height: 38)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.appField))
        .animation(.easeOut(duration: 0.12), value: selection)
    }
}

/// Reports the preview glyph's exact AppKit screen point so the real floating answer
/// can open where the user placed the marker instead of jumping to a default location.
private struct FloatingPreviewPositionReader: NSViewRepresentable {
    @Binding var screenPosition: CGPoint?

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let window = nsView.window else { return }
            let windowRect = nsView.convert(nsView.bounds, to: nil)
            let screenRect = window.convertToScreen(windowRect)
            let next = CGPoint(x: screenRect.minX, y: screenRect.maxY)
            if screenPosition == nil || hypot(screenPosition!.x - next.x, screenPosition!.y - next.y) > 0.5 {
                screenPosition = next
            }
        }
    }
}
#endif

private struct HomeModelOption: Identifiable {
    let provider: AIProvider
    let model: String

    var id: String {
        model
    }
}

private extension View {
    @ViewBuilder
    func hostInputTraits() -> some View {
        #if os(iOS)
        self
            .keyboardType(.numbersAndPunctuation)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .submitLabel(.done)
        #else
        self
        #endif
    }

    @ViewBuilder
    func receiverPresentation<Content: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented, content: content)
        #else
        self
        #endif
    }
}

private extension Date {
    static var formattedNow: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: .now)
    }
}

#if os(macOS)
/// Shows whether this Mac can actually be controlled: Accessibility (posting mouse/keyboard events)
/// and Screen Recording (sharing the screen). Re-checks every second while visible, so a change in
/// System Settings shows up without guessing.
struct RemoteControlPermissionsView: View {
    @State private var accessibility = MacRemoteDesktopService.accessibilityGranted
    @State private var screenRecording = MacRemoteDesktopService.screenRecordingGranted
    @State private var requestedAccessibility = false
    @State private var requestedScreenRecording = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row(
                granted: accessibility,
                title: L.t("Accessibility (mouse & keyboard control)"),
                missing: L.t("Not allowed: the remote device can see the screen but cannot control the mouse or keyboard."),
                actionTitle: L.t("Open Accessibility Settings")
            ) {
                requestedAccessibility = true
                MacRemoteDesktopService.requestAccessibilityPrompt()
                MacRemoteDesktopService.openAccessibilitySettings()
            }
            row(
                granted: screenRecording,
                title: L.t("Screen Recording (screen sharing)"),
                missing: L.t("Not allowed: the remote device cannot see this screen."),
                actionTitle: L.t("Open Screen Recording Settings")
            ) {
                requestedScreenRecording = true
                CGRequestScreenCaptureAccess()
                MacRemoteDesktopService.openScreenRecordingSettings()
            }
            if !accessibility || !screenRecording {
                HStack(spacing: 10) {
                    Button(L.t("Re-check Permissions")) { recheck() }
                        .buttonStyle(AppButtonStyle())
                    Text(L.t("System Settings → Privacy & Security. If Jomi is already switched on but still shows as not allowed, remove it with “−”, add it again, then fully quit (⌘Q) and reopen the app. Screen Recording always needs a relaunch."))
                        .font(.appCaption)
                        .foregroundStyle(Color.appMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(String(format: L.t("Authorize this exact app: %@"), MacRemoteDesktopService.appPath))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.appMuted)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if MacRemoteDesktopService.isAdHocSigned {
                    Text(L.t("This build is signed to run locally (ad-hoc). macOS treats every rebuild as a new app, so the permission must be removed and added again after each Xcode build. Select a development team under Signing & Capabilities to keep it."))
                        .font(.appCaption)
                        .foregroundStyle(Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if (requestedAccessibility && !accessibility) || (requestedScreenRecording && !screenRecording) {
                    Button(L.t("Quit App to Apply Permissions")) { NSApp.terminate(nil) }
                        .buttonStyle(AppButtonStyle())
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.appField)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onReceive(timer) { _ in recheck() }
        .onAppear { recheck() }
    }

    private func recheck() {
        accessibility = MacRemoteDesktopService.accessibilityGranted
        screenRecording = MacRemoteDesktopService.screenRecordingGranted
    }

    private func row(granted: Bool, title: String, missing: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? Color.green : Color.orange)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.appBodyMedium)
                Text(granted ? L.t("Allowed") : missing)
                    .font(.appCaption)
                    .foregroundStyle(granted ? Color.appMuted : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !granted {
                Button(actionTitle, action: action).buttonStyle(AppButtonStyle(prominent: true))
            }
        }
    }
}
#endif
