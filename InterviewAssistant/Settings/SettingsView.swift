import SwiftUI
import SwiftData
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Settings Hub

/// Settings pages Jomi can open directly.
enum JomiSettingsDestination: String, Hashable, Identifiable {
    case api, shortcuts
    var id: String { rawValue }
}

struct SettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage(AppPreferenceKey.themeMode) private var themeMode = AppThemeMode.dark.rawValue
    @AppStorage(AppPreferenceKey.language) private var language = AppLanguage.english.rawValue
    @AppStorage(AppPreferenceKey.interviewerLanguage) private var interviewerLanguageRaw = MockInterviewLanguage.followApp.rawValue
    @AppStorage(AppPreferenceKey.translateEnglishQuestions) private var translateEnglishQuestions = false
    @AppStorage(AppPreferenceKey.questionTranslationSource) private var questionTranslationSource = "en"
    @AppStorage(AppPreferenceKey.questionTranslationTarget) private var questionTranslationTarget = "zh-Hans"
    @AppStorage(AppPreferenceKey.codeLanguage) private var codeLanguage = "python"
    @AppStorage(AppPreferenceKey.resumeAIProcessing) private var resumeAIProcessingRaw = ResumeAIMode.ask.rawValue
    @AppStorage(AppPreferenceKey.speechTurnEndPauseSeconds) private var speechTurnEndPauseSeconds = SpeechTurnPolicy.defaultEndOfTurnPause
    @AppStorage(AppPreferenceKey.captureCandidateAnswerContext) private var captureCandidateAnswerContext = false
    @State private var speechTurnPauseText = ""
    @FocusState private var speechTurnPauseFieldFocused: Bool
    @State private var showingStoragePicker = false
    @State private var showingClearDataConfirmation = false
    @State private var showingStorageMessage = false
    @State private var storageMessage = ""
    @State private var storageRefreshID = UUID()
    @State private var jomiDestination: JomiSettingsDestination?
    #if os(macOS)
    @State private var showingFeedbackCenter = false
    @State private var feedbackRecords: [SupportFeedbackRecord] = []
    @AppStorage(AppPreferenceKey.screenshotHotkey) private var screenshotHotkey = HotkeyManager.screenshotDefaultHotkey
    @AppStorage("codeVerificationMode") private var verificationMode = 0
    @AppStorage(AppPreferenceKey.screenshotMode) private var screenshotModeRaw = ScreenshotMode.presetRegion.rawValue
    @AppStorage(AppPreferenceKey.hiddenFromScreenCapture) private var hiddenFromScreenCapture = true
    @AppStorage(AppPreferenceKey.hideDockIcon) private var hideDockIcon = false
    @StateObject private var screenshotCapture = ScreenshotCapture()
    @State private var regionSetConfirmed = false
    #endif

    var body: some View {
        NavigationStack {
            settingsRoot
        }
        .background(Color.appBG.ignoresSafeArea())
    }

    private var settingsRoot: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                settingsGroups
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 140)
            .frame(maxWidth: 1040, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity)
        .background(Color.appBG.ignoresSafeArea())
        .navigationTitle(L.t("Settings"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        #endif
        .animation(.easeInOut(duration: 0.48), value: themeMode)
        .id(language)
        .fileImporter(
            isPresented: $showingStoragePicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false,
            onCompletion: handleStorageFolderSelection
        )
        .alert(L.t("Clear Local Data"), isPresented: $showingClearDataConfirmation) {
            Button(L.t("Cancel"), role: .cancel) {}
            Button(L.t("Clear All Data"), role: .destructive) {
                clearAllUserData()
            }
        } message: {
            Text(L.t("This permanently deletes all interview history, knowledge bases, and saved screenshots. API keys and app preferences are not affected."))
        }
        .alert(L.t("Data Storage"), isPresented: $showingStorageMessage) {
            Button(L.t("OK"), role: .cancel) {}
        } message: {
            Text(storageMessage)
        }
        .navigationDestination(item: $jomiDestination) { destination in
            switch destination {
            case .api:
                APIConfigView()
            case .shortcuts:
                #if os(macOS)
                HotkeySettingsView()
                #else
                EmptyView()
                #endif
            }
        }
        .onAppear { consumeJomiRequest() }
        .onChange(of: JomiCenter.shared.pendingSettingsSection) { _, _ in consumeJomiRequest() }
        #if os(macOS)
        .sheet(isPresented: $showingFeedbackCenter) {
            FeedbackHistoryView(records: $feedbackRecords)
        }
        .task {
            feedbackRecords = SupportLogUploader.history()
        }
        #endif
    }

    /// Jomi asked to open a settings section ("api", "shortcuts", "feedback", "storage", "about").
    private func consumeJomiRequest() {
        guard let section = JomiCenter.shared.pendingSettingsSection else { return }
        JomiCenter.shared.pendingSettingsSection = nil
        switch section {
        case "api":
            jomiDestination = .api
        case "shortcuts":
            #if os(macOS)
            jomiDestination = .shortcuts
            #endif
        case "feedback":
            #if os(macOS)
            feedbackRecords = SupportLogUploader.history()
            showingFeedbackCenter = true
            #endif
        default:
            break
        }
    }

    private var settingsGroups: some View {
        VStack(alignment: .leading, spacing: 22) {
            settingsSection(L.t("Appearance")) {
                preferenceCard
            }

            settingsSection(L.t("Prompter Theme")) {
                SettingsCardLink(
                    title: L.t("Prompter Theme"),
                    subtitle: L.t("Customize the prompt board appearance and size"),
                    icon: "rectangle.on.rectangle.angled",
                    tint: Color.appPrimary
                ) {
                    PrompterThemeSettingsView()
                }
            }

            settingsSection(L.t("Data Storage")) {
                dataStorageCard
            }

            settingsSection(L.t("AI")) {
                VStack(alignment: .leading, spacing: 12) {
                    preferenceCardRow(title: L.t("Interviewer Language"), icon: "waveform.and.mic", tint: Color.appPrimary) {
                        PremiumMenuPicker(
                            selection: $interviewerLanguageRaw,
                            options: MockInterviewLanguage.allCases.map { ($0.rawValue, $0.title) },
                            minWidth: preferencePickerWidth
                        )
                    }

                    preferenceCardRow(title: L.t("Programming Language"), icon: "chevron.left.forwardslash.chevron.right", tint: Color.appPrimary) {
                        PremiumMenuPicker(
                            selection: $codeLanguage,
                            options: codeLanguageOptions,
                            minWidth: preferencePickerWidth
                        )
                        .onAppear { normalizeCodeLanguage() }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 14) {
                            Image("QuestionTranslation")
                                .resizable().scaledToFit().frame(width: 21, height: 21)
                                .foregroundStyle(Color.appPrimary)
                                .frame(width: 42, height: 42)
                                .background(Color.appPrimary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L.t("Question translation")).font(.system(size: 16, weight: .semibold))
                                Text(L.t("Uses your configured AI to translate completed questions."))
                                    .font(.system(size: 12)).foregroundStyle(Color.appMuted)
                            }
                            Spacer()
                            Toggle(L.t("Question translation"), isOn: $translateEnglishQuestions)
                                .labelsHidden().toggleStyle(.switch)
                        }
                        if translateEnglishQuestions {
                            HStack {
                                Picker(L.t("Source language"), selection: $questionTranslationSource) {
                                    ForEach(QuestionTranslationLanguage.sources.filter { $0.rawValue != questionTranslationTarget }, id: \.rawValue) {
                                        Text(L.t($0.name)).tag($0.rawValue)
                                    }
                                }
                                Picker(L.t("Target language"), selection: $questionTranslationTarget) {
                                    ForEach(QuestionTranslationLanguage.targets.filter { $0.rawValue != questionTranslationSource }, id: \.rawValue) {
                                        Text(L.t($0.name)).tag($0.rawValue)
                                    }
                                }
                            }
                            .pickerStyle(.menu)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(cardBackground(radius: 20))

                    speechTurnPauseCard

                    candidateAnswerContextCard

                    preferenceCardRow(title: L.t("Organize uploaded resumes with AI"), icon: "person.text.rectangle", tint: Color.appPrimary) {
                        PremiumMenuPicker(
                            selection: $resumeAIProcessingRaw,
                            options: ResumeAIMode.allCases.map { ($0.rawValue, $0.title) },
                            minWidth: preferencePickerWidth
                        )
                    }

                    SettingsCardLink(
                        title: L.t("API Configure"),
                        subtitle: L.t("AI provider, model, API key and connection test"),
                        icon: "key.horizontal",
                        tint: Color.appPrimary
                    ) {
                        APIConfigView()
                    }

                    #if os(macOS)
                    SettingsCardLink(
                        title: L.t("Keyboard Shortcuts"),
                        subtitle: L.t("Screenshot, scrolling, new question and screenshot submission shortcuts"),
                        icon: "keyboard",
                        tint: Color.appPrimary
                    ) {
                        HotkeySettingsView()
                    }
                    screenshotModeCard
                    preferenceCardRow(title: L.t("Hide Prompter During Screen Sharing"), icon: "eye.slash.fill", tint: Color.appYellow) {
                        Toggle("", isOn: $hiddenFromScreenCapture)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .help(L.t("When enabled, the prompter is hidden from screenshots and screen sharing."))
                    }
                    preferenceCardRow(title: L.t("Hide Dock During Interview"), icon: "dock.rectangle", tint: Color.appMuted) {
                        Toggle("", isOn: $hideDockIcon)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    #endif
                }
            }

            #if os(macOS)
            settingsSection(L.t("Support")) {
                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        feedbackRecords = SupportLogUploader.history()
                        showingFeedbackCenter = true
                    } label: {
                        HStack(spacing: 14) {
                            iconTile("exclamationmark.bubble.fill", tint: Color.appPrimary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L.t("Report a Problem"))
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Color.appText)
                                Text(L.t("Describe the issue, optionally attach diagnostic logs, and track its progress."))
                                    .font(.system(size: 13))
                                    .foregroundStyle(Color.appMuted)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.appMuted)
                        }
                        .frame(minHeight: 72)
                        .padding(.horizontal, 16)
                        .background(cardBackground(radius: 20))
                    }
                    .buttonStyle(.plain)
                }
            }
            #endif

            settingsSection(L.t("About")) {
                SettingsCardLink(
                    title: L.t("About"),
                    subtitle: L.t("Version, support, and app information"),
                    icon: "info.circle.fill",
                    tint: Color(hex: "#64748B")
                ) {
                    AboutView()
                }
            }
        }
    }

    private func normalizeCodeLanguage() {
        let normalized = codeLanguage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized == "cpp" { codeLanguage = "c++" }
        else if normalized == "csharp" { codeLanguage = "c#" }
        else if codeLanguageOptions.contains(where: { $0.value == normalized }) { codeLanguage = normalized }
        else { codeLanguage = "python" }
    }

    private var codeLanguageOptions: [(value: String, label: String)] {
        [
            ("c++", "C++"), ("java", "Java"), ("python3", "Python3"), ("python", "Python"),
            ("javascript", "JavaScript"), ("typescript", "TypeScript"), ("c#", "C#"), ("c", "C"),
            ("go", "Go"), ("kotlin", "Kotlin"), ("swift", "Swift"), ("rust", "Rust"),
            ("ruby", "Ruby"), ("php", "PHP"), ("dart", "Dart"), ("scala", "Scala"),
            ("elixir", "Elixir"), ("erlang", "Erlang"), ("racket", "Racket")
        ]
    }

    private var dataStorageCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                iconTile("externaldrive.fill", tint: Color.appPrimary)
                VStack(alignment: .leading, spacing: 5) {
                    Text(L.t("Storage Location"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.appText)
                    Text(L.t("Interview history, knowledge bases, and screenshots are stored together in this folder."))
                        .font(.system(size: 13))
                        .foregroundStyle(Color.appMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(DataStorageManager.currentLocationDescription)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Color.appText)
                        .textSelection(.enabled)
                        .padding(.top, 3)
                        .id(storageRefreshID)
                }
                Spacer(minLength: 8)
            }

            HStack(spacing: 10) {
                Button(L.t("Choose Folder")) {
                    showingStoragePicker = true
                }
                .buttonStyle(AppButtonStyle(prominent: true))

                #if os(macOS)
                Button(L.t("Open Folder")) {
                    NSWorkspace.shared.open(DataStorageManager.currentStoreURL.deletingLastPathComponent())
                }
                .buttonStyle(AppButtonStyle())
                #endif

                Spacer()

                Button(L.t("Clear All Data"), role: .destructive) {
                    showingClearDataConfirmation = true
                }
                .buttonStyle(AppButtonStyle())
            }

            Text(L.t("The selected folder is used directly. Existing Jomi data is loaded; otherwise, your current data is copied there. Restart the app after changing folders."))
                .font(.system(size: 11))
                .foregroundStyle(Color.appMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .background(cardBackground(radius: 20))
    }

    private func handleStorageFolderSelection(_ result: Result<[URL], Error>) {
        do {
            guard let folder = try result.get().first else { return }
            let selectionResult = try DataStorageManager.migrateData(from: modelContext, to: folder)
            storageRefreshID = UUID()
            switch selectionResult {
            case .copiedCurrentData:
                storageMessage = L.t("Your data was copied successfully. Quit and reopen Jomi to use the new storage location.")
            case .usingExistingData:
                storageMessage = L.t("Existing Jomi data was found. Quit and reopen Jomi to load it.")
            }
        } catch {
            storageMessage = String(format: L.t("Could not change the storage location: %@"), error.localizedDescription)
        }
        showingStorageMessage = true
    }

    private func clearAllUserData() {
        do {
            try DataStorageManager.deleteUserContent(in: modelContext)
            storageMessage = L.t("Interview history, knowledge bases, and screenshots were deleted.")
        } catch {
            storageMessage = String(format: L.t("Could not clear local data: %@"), error.localizedDescription)
        }
        showingStorageMessage = true
    }

    private var preferenceCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            preferenceRow(title: L.t("Language"), icon: "globe", tint: Color.appPrimary) {
                PremiumMenuPicker(
                    selection: $language,
                    options: AppLanguage.allCases.map { ($0.rawValue, $0.title) },
                    minWidth: preferencePickerWidth
                )
            }

            Divider().overlay(Color.appBorder)

            preferenceRow(title: L.t("Mode"), icon: "circle.lefthalf.filled", tint: Color.appYellow) {
                Button {
                    withAnimation(.easeInOut(duration: 0.48)) {
                        themeMode = themeMode == AppThemeMode.dark.rawValue
                            ? AppThemeMode.light.rawValue
                            : AppThemeMode.dark.rawValue
                    }
                } label: {
                    ZStack {
                        Image("NightModeToggle")
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .opacity(themeMode == AppThemeMode.dark.rawValue ? 1 : 0)
                        Image("LightModeToggle")
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .opacity(themeMode == AppThemeMode.light.rawValue ? 1 : 0)
                    }
                    .frame(width: 94, height: 39)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L.t("Mode"))
                .accessibilityValue(themeMode == AppThemeMode.dark.rawValue ? L.t("Dark") : L.t("Light"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(cardBackground(radius: 20))
    }

    private var speechTurnPauseCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            preferenceRow(title: L.t("Pause Before Answering"), icon: "timer", tint: Color.appPrimary) {
                HStack(spacing: 8) {
                    TextField("3.5", text: $speechTurnPauseText)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .focused($speechTurnPauseFieldFocused)
                        .onSubmit { commitSpeechTurnPause() }
                    Text("s")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.appMuted)
                }
                .frame(width: preferencePickerWidth)
            }
            Text(L.t("The interviewer's speech is treated as one question until they stay quiet this long. Use the manual trigger to answer right away."))
                .font(.system(size: 12))
                .foregroundStyle(Color.appMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(cardBackground(radius: 20))
        .onAppear { syncSpeechTurnPauseText() }
        .onChange(of: speechTurnPauseFieldFocused) { _, focused in
            if !focused {
                commitSpeechTurnPause()
            }
        }
    }

    private func commitSpeechTurnPause() {
        let normalizedInput = speechTurnPauseText.replacingOccurrences(of: ",", with: ".")
        guard let parsed = Double(normalizedInput), parsed.isFinite else {
            syncSpeechTurnPauseText()
            return
        }
        let clamped = min(max(parsed, 0.5), 30.0)
        speechTurnEndPauseSeconds = (clamped * 10).rounded() / 10
        syncSpeechTurnPauseText()
    }

    private func syncSpeechTurnPauseText() {
        let value = min(max(speechTurnEndPauseSeconds, 0.5), 30.0)
        speechTurnPauseText = value == value.rounded()
            ? String(Int(value))
            : String(format: "%.1f", value)
    }

    private var candidateAnswerContextCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            preferenceRow(title: L.t("Capture My Answers as Context"), icon: "waveform.and.mic", tint: Color.appPrimary) {
                Toggle("", isOn: $captureCandidateAnswerContext)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            Text(L.t("The prompter still answers only system audio. Microphone speech is kept in a limited session cache so AI can understand follow-up questions."))
                .font(.system(size: 12))
                .foregroundStyle(Color.appMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(cardBackground(radius: 20))
    }

    private func preferenceCardRow<Control: View>(
        title: String,
        icon: String,
        tint: Color,
        @ViewBuilder control: () -> Control
    ) -> some View {
        preferenceRow(title: title, icon: icon, tint: tint, control: control)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(cardBackground(radius: 20))
    }

    #if os(macOS)
    private var screenshotMode: ScreenshotMode {
        get { ScreenshotMode(rawValue: screenshotModeRaw) ?? .presetRegion }
        nonmutating set { screenshotModeRaw = newValue.rawValue }
    }

    private var screenshotModeCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                iconTile("viewfinder", tint: Color.appYellow)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.t("Screenshot Mode"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.appText)
                    Text(L.t("Choose whether screenshots use a preset region for silent capture during interviews."))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.appMuted)
                }
                Spacer()
            }

            Picker(AppLanguage.current == .chinese ? "代码题验证" : "Code verification", selection: $verificationMode) {
                Text(AppLanguage.current == .chinese ? "极速模式" : "Instant").tag(0)
                Text(AppLanguage.current == .chinese ? "标准验证" : "Standard").tag(1)
                Text(AppLanguage.current == .chinese ? "深度验证" : "Deep").tag(2)
            }
            .pickerStyle(.segmented)
            Text(AppLanguage.current == .chinese
                 ? "极速直接输出。标准运行样例和边界用例，深度增加随机对拍。支持 Python、JavaScript、C 和 C++，验证失败最多修复五次。"
                 : "Instant streams directly. Standard runs examples and edge cases. Deep adds randomized comparisons. Python, JavaScript, C and C++ only, with up to five repairs.")
                .font(.system(size: 12)).foregroundStyle(Color.appMuted)

            HStack(spacing: 10) {
                Label(
                    screenshotCapture.hasScreenCapturePermission ? L.t("Screen Recording Permission Granted") : L.t("Screen Recording Permission Not Granted"),
                    systemImage: screenshotCapture.hasScreenCapturePermission ? "checkmark.shield.fill" : "exclamationmark.shield.fill"
                )
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(screenshotCapture.hasScreenCapturePermission ? Color.appGreen : Color.appYellow)
                Spacer()
                if !screenshotCapture.hasScreenCapturePermission {
                    Button(L.t("Request Permission")) {
                        Task {
                            if !(await screenshotCapture.requestScreenCapturePermissionIfNeeded()) {
                                screenshotCapture.openScreenRecordingSettings()
                            }
                        }
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .buttonStyle(.borderedProminent)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                ForEach(ScreenshotMode.allCases) { mode in
                    Button {
                        screenshotMode = mode
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: screenshotMode == mode ? "largecircle.fill.circle" : "circle")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(screenshotMode == mode ? Color.appYellow : Color.appMuted)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(mode.displayName)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Color.appText)
                                Text(mode.description)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.appMuted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if screenshotMode == .presetRegion {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Label(
                            screenshotCapture.hasPresetRegion ? L.t("Screenshot region set") : L.t("Screenshot region not set"),
                            systemImage: screenshotCapture.hasPresetRegion ? "checkmark.circle.fill" : "exclamationmark.circle"
                        )
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(screenshotCapture.hasPresetRegion ? Color.appGreen : Color.appYellow)
                        Spacer()
                        Button(screenshotCapture.hasPresetRegion ? L.t("Reset") : L.t("Set Region")) {
                            screenshotCapture.setupPresetRegion { _ in
                                regionSetConfirmed = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                                    regionSetConfirmed = false
                                }
                            }
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .buttonStyle(.bordered)
                        if screenshotCapture.hasPresetRegion {
                            Button(L.t("Clear")) {
                                screenshotCapture.clearPresetRegion()
                                regionSetConfirmed = false
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .buttonStyle(.bordered)
                        }
                    }
                    if regionSetConfirmed {
                        Label(L.t("Screenshot region saved. Use the hotkey or screenshot button during the interview to capture silently."), systemImage: "checkmark")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.appGreen)
                    }
                    Text(L.t("Set the region before the interview starts. During the interview, capture directly without affecting the interview window focus."))
                        .font(.system(size: 11))
                        .foregroundStyle(Color.appMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .background(Color.appBG.opacity(0.62))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.appBorder))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(cardBackground(radius: 20))
        .onAppear {
            screenshotCapture.refreshPresetRegion()
            screenshotCapture.refreshScreenCapturePermission()
        }
    }
    #endif

    private func preferenceRow<Control: View>(
        title: String,
        icon: String,
        tint: Color,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: 14) {
            iconTile(icon, tint: tint)
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.appText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 8)
            control()
        }
        .frame(maxWidth: .infinity, minHeight: 54)
    }

    private var preferencePickerWidth: CGFloat {
        horizontalSizeClass == .compact ? 160 : 180
    }

    private func settingsSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.appMuted)
                .textCase(.uppercase)
                .padding(.horizontal, 4)
            content()
        }
    }
}

#if os(macOS)
private struct FeedbackHistoryView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var records: [SupportFeedbackRecord]
    @State private var showingComposer = false
    @State private var isRefreshing = false
    @State private var resultMessage = ""
    @State private var showingResult = false
    @State private var selectedRecord: SupportFeedbackRecord?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .help(L.t("Close"))

                VStack(alignment: .leading, spacing: 3) {
                    Text(L.t("Feedback History"))
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(Color.appText)
                    Text(L.t("Track the progress of problems you have reported."))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.appMuted)
                }
                Spacer()
                Button {
                    Task { await refresh() }
                } label: {
                    if isRefreshing { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.clockwise") }
                }
                .buttonStyle(AppButtonStyle())
                .disabled(isRefreshing)
                .help(L.t("Refresh Status"))

                Button {
                    showingComposer = true
                } label: {
                    Label(L.t("New Feedback"), systemImage: "plus")
                }
                .buttonStyle(AppButtonStyle(prominent: true))
            }
            .padding(22)

            Divider().overlay(Color.appBorder)

            if records.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "bubble.left.and.exclamationmark.bubble.right")
                        .font(.system(size: 38))
                        .foregroundStyle(Color.appMuted)
                    Text(L.t("No feedback yet."))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.appText)
                    Text(L.t("New reports and their review status will appear here."))
                        .font(.system(size: 13))
                        .foregroundStyle(Color.appMuted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(records) { record in
                            HStack(alignment: .top, spacing: 14) {
                                Image(systemName: record.hasImage == true ? "photo.fill" : "text.bubble.fill")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Color.appPrimary)
                                    .frame(width: 38, height: 38)
                                    .background(Color.appPrimary.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(record.issue)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Color.appText)
                                        .lineLimit(3)
                                    HStack(spacing: 7) {
                                        Text(record.code)
                                        Text("·")
                                        Text(record.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        if record.hasImage == true {
                                            Text("·")
                                            Label(L.t("Image attached"), systemImage: "photo")
                                        }
                                    }
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Color.appMuted)
                                    .textSelection(.enabled)
                                }
                                Spacer(minLength: 10)
                                Text(record.status.title)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(statusColor(record.status))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(statusColor(record.status).opacity(0.13), in: Capsule())
                            }
                            .padding(15)
                            .background(cardBackground(radius: 16))
                            .contentShape(Rectangle())
                            .onTapGesture { selectedRecord = record }
                        }
                    }
                    .padding(20)
                }
            }
        }
        .frame(width: 720, height: 540)
        .background(Color.appBG)
        .sheet(isPresented: $showingComposer) {
            FeedbackComposerView { record in
                records = SupportLogUploader.history()
                resultMessage = String(format: L.t("Feedback submitted. Your tracking code is %@."), record.code)
                showingResult = true
            }
        }
        .sheet(item: $selectedRecord) { record in
            FeedbackThreadView(record: record) { updated in
                if let index = records.firstIndex(where: { $0.code == updated.code }) {
                    records[index] = updated
                }
                selectedRecord = updated
            }
        }
        .alert(L.t("Feedback"), isPresented: $showingResult) {
            Button(L.t("OK"), role: .cancel) {}
        } message: {
            Text(resultMessage)
        }
        .task {
            records = SupportLogUploader.history()
            await refresh()
        }
    }

    private func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        records = await SupportLogUploader.refreshHistory()
        isRefreshing = false
    }

    private func statusColor(_ status: SupportFeedbackStatus) -> Color {
        switch status {
        case .new: return Color.appPrimary
        case .review: return Color.appYellow
        case .resolved: return Color.appGreen
        }
    }
}

private struct FeedbackThreadView: View {
    @Environment(\.dismiss) private var dismiss
    @State var record: SupportFeedbackRecord
    @State private var reply = ""
    @State private var isSending = false
    @State private var errorMessage = ""
    let onUpdated: (SupportFeedbackRecord) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.t("Feedback Conversation"))
                        .font(.system(size: 22, weight: .bold))
                    Text(record.code)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.appMuted)
                }
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
            }
            .padding(20)
            Divider().overlay(Color.appBorder)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        messageBubble(author: "user", body: record.issue, createdAt: record.createdAt)
                        ForEach(record.messages ?? []) { message in
                            messageBubble(
                                author: message.author,
                                body: message.body,
                                createdAt: ISO8601DateFormatter().date(from: message.createdAt) ?? record.updatedAt
                            )
                            .id(message.id)
                        }
                    }
                    .padding(20)
                }
                .onChange(of: record.messages?.count ?? 0) { _, _ in
                    if let id = record.messages?.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }

            Divider().overlay(Color.appBorder)
            VStack(alignment: .leading, spacing: 8) {
                TextEditor(text: $reply)
                    .font(.system(size: 13))
                    .frame(height: 72)
                    .padding(8)
                    .background(Color.appField, in: RoundedRectangle(cornerRadius: 10))
                if !errorMessage.isEmpty {
                    Text(errorMessage).font(.system(size: 11)).foregroundStyle(Color.appDanger)
                }
                HStack {
                    Text(L.t("Developer replies will appear here after refreshing."))
                        .font(.system(size: 11)).foregroundStyle(Color.appMuted)
                    Spacer()
                    Button {
                        Task { await send() }
                    } label: {
                        if isSending { ProgressView().controlSize(.small) }
                        else { Label(L.t("Send Reply"), systemImage: "paperplane.fill") }
                    }
                    .buttonStyle(AppButtonStyle(prominent: true))
                    .disabled(isSending || reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(16)
        }
        .frame(width: 620, height: 600)
        .background(Color.appBG)
    }

    @ViewBuilder
    private func messageBubble(author: String, body: String, createdAt: Date) -> some View {
        HStack {
            if author == "developer" { Spacer(minLength: 80) }
            VStack(alignment: .leading, spacing: 5) {
                Text(body).font(.system(size: 13)).textSelection(.enabled)
                Text("\(author == "developer" ? L.t("Developer") : L.t("You")) · \(createdAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: 10)).foregroundStyle(Color.appMuted)
            }
            .padding(12)
            .background(author == "developer" ? Color.appPrimary.opacity(0.16) : Color.appField, in: RoundedRectangle(cornerRadius: 12))
            if author != "developer" { Spacer(minLength: 80) }
        }
    }

    private func send() async {
        guard !isSending else { return }
        isSending = true
        errorMessage = ""
        do {
            record = try await SupportLogUploader.sendMessage(code: record.code, message: reply)
            reply = ""
            onUpdated(record)
        } catch {
            errorMessage = error.localizedDescription
        }
        isSending = false
    }
}

private struct FeedbackComposerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var issue = ""
    @State private var includeLogs = true
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var image: SupportFeedbackImage?
    @State private var imagePreview: NSImage?
    @State private var showingImageImporter = false
    let onSubmitted: (SupportFeedbackRecord) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L.t("Report a Problem"))
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(Color.appText)
                    Text(L.t("Tell us what happened. You can follow the review status from Settings."))
                        .font(.system(size: 13))
                        .foregroundStyle(Color.appMuted)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold))
                }
                .buttonStyle(.plain)
                .disabled(isSubmitting)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(L.t("What went wrong?"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.appText)
                TextEditor(text: $issue)
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(minHeight: 150)
                    .background(Color.appBG.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.appBorder))
                Text("\(issue.count)/2000")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.appMuted)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }

            Toggle(isOn: $includeLogs) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L.t("Attach Diagnostic Logs"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(L.t("Logs are redacted before upload. API keys, resumes, screenshots, and interview history are not included."))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.appMuted)
                }
            }
            .toggleStyle(.switch)

            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L.t("Attach an Image"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.appText)
                        Text(L.t("Optional. The image is compressed before upload."))
                            .font(.system(size: 12))
                            .foregroundStyle(Color.appMuted)
                    }
                    Spacer()
                    if image == nil {
                        Button(L.t("Choose Image")) { showingImageImporter = true }
                            .buttonStyle(AppButtonStyle())
                            .disabled(isSubmitting)
                    } else {
                        Button(L.t("Remove"), role: .destructive) {
                            image = nil
                            imagePreview = nil
                        }
                        .buttonStyle(AppButtonStyle())
                        .disabled(isSubmitting)
                    }
                }
                if let imagePreview {
                    Image(nsImage: imagePreview)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 150)
                        .background(Color.appBG.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.appBorder))
                }
            }

            HStack {
                Button(L.t("Cancel")) { dismiss() }
                    .buttonStyle(AppButtonStyle())
                    .disabled(isSubmitting)
                Spacer()
                Button {
                    submit()
                } label: {
                    HStack(spacing: 8) {
                        if isSubmitting { ProgressView().controlSize(.small) }
                        Text(isSubmitting ? L.t("Submitting...") : L.t("Submit Feedback"))
                    }
                }
                .buttonStyle(AppButtonStyle(prominent: true))
                .disabled(isSubmitting || issue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || issue.count > 2_000)
            }
        }
        .padding(26)
        .frame(width: 560)
        .background(Color.appSurface)
        .fileImporter(
            isPresented: $showingImageImporter,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            do {
                guard let url = try result.get().first else { return }
                image = try SupportLogUploader.prepareImage(from: url)
                imagePreview = NSImage(data: image?.data ?? Data())
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        .alert(L.t("Feedback Could Not Be Sent"), isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button(L.t("OK"), role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func submit() {
        guard !isSubmitting else { return }
        isSubmitting = true
        Task {
            do {
                let record = try await SupportLogUploader.submitFeedback(
                    issue: issue,
                    includeLogs: includeLogs,
                    image: image
                )
                onSubmitted(record)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSubmitting = false
            }
        }
    }
}
#endif

private struct PrompterThemeSettingsView: View {
    @AppStorage(AppPreferenceKey.prompterBackgroundColor) private var backgroundHex = "#000000"
    @AppStorage(AppPreferenceKey.prompterFontColor) private var fontHex = "#FFFFFF"
    @AppStorage(AppPreferenceKey.prompterBackgroundOpacity) private var opacity = 0.91
    @AppStorage(AppPreferenceKey.prompterFontSize) private var fontSize = 17.0
    @AppStorage(AppPreferenceKey.prompterWidth) private var boardWidth = 600.0
    @AppStorage(AppPreferenceKey.prompterHeight) private var boardHeight = 240.0
    @AppStorage(AppPreferenceKey.prompterRecentBackgroundColors) private var recentBackgrounds = ""
    @AppStorage(AppPreferenceKey.prompterRecentFontColors) private var recentFonts = ""
    #if os(macOS)
    @State private var previewPanel: NSPanel?
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                SettingsBackButton()
                HStack(spacing: 12) {
                    Image(systemName: "rectangle.on.rectangle.angled")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color.appPrimary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L.t("Live preview is displayed below the camera"))
                            .font(.system(size: 16, weight: .semibold))
                        Text(L.t("Changes are reflected in the floating prompt board immediately."))
                            .font(.system(size: 12))
                            .foregroundStyle(Color.appMuted)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(cardBackground(radius: 20))
                colorEditor(title: L.t("Background Color"), hex: $backgroundHex, recent: $recentBackgrounds)
                colorEditor(title: L.t("Font Color"), hex: $fontHex, recent: $recentFonts)
                VStack(spacing: 14) {
                    valueSlider(L.t("Opacity"), value: $opacity, range: 0.2...1, suffix: "%", multiplier: 100)
                    valueSlider(L.t("Font Size"), value: $fontSize, range: 12...30, suffix: " pt")
                    valueSlider(L.t("Width"), value: $boardWidth, range: 360...1000, suffix: " pt")
                    valueSlider(L.t("Height"), value: $boardHeight, range: 180...620, suffix: " pt")
                    HStack {
                        Button(L.t("Restore Default Style")) { restoreDefaults() }
                            .buttonStyle(.bordered)
                        Spacer()
                    }
                }
                .padding(18)
                .background(cardBackground(radius: 20))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .frame(maxWidth: 1040, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        .background(Color.appBG.ignoresSafeArea())
        .navigationTitle(L.t("Prompter Theme"))
        .navigationBarBackButtonHidden(true)
        .onAppear {
            #if os(macOS)
            showFloatingPreview()
            #endif
        }
        .onDisappear {
            #if os(macOS)
            previewPanel?.close()
            previewPanel = nil
            #endif
        }
        .onChange(of: boardWidth) { _, _ in resizeFloatingPreview() }
        .onChange(of: boardHeight) { _, _ in resizeFloatingPreview() }
    }

    private func colorEditor(title: String, hex: Binding<String>, recent: Binding<String>) -> some View {
        let color = Binding<Color>(
            get: { Color(hex: normalized(hex.wrappedValue)) },
            set: { hex.wrappedValue = colorHex($0) }
        )
        let colors = decoded(recent.wrappedValue)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text(title).font(.system(size: 16, weight: .semibold))
                Spacer()
                ColorPicker("", selection: color, supportsOpacity: false)
                    .labelsHidden()
                    .help(title)
                TextField("#000000", text: hex)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13, design: .monospaced))
                    .frame(width: 104)
                    .onSubmit { hex.wrappedValue = normalized(hex.wrappedValue) }
                Button(L.t("Add Color")) {
                    let value = normalized(hex.wrappedValue)
                    hex.wrappedValue = value
                    recent.wrappedValue = encoded(([value] + colors.filter { $0 != value }).prefix(12))
                }
                .buttonStyle(.bordered)
            }
            if !colors.isEmpty {
                HStack(spacing: 10) {
                    Text(L.t("Saved Colors"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.appMuted)
                    ForEach(colors, id: \.self) { saved in
                        Button { hex.wrappedValue = saved } label: {
                            Circle()
                                .fill(Color(hex: saved))
                                .frame(width: 28, height: 28)
                                .overlay(Circle().stroke(Color.appMuted.opacity(0.35), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .help(saved)
                        .contextMenu {
                            Button(role: .destructive) {
                                recent.wrappedValue = encoded(colors.filter { $0 != saved })
                            } label: {
                                Label(L.t("Delete Color"), systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .padding(18)
        .background(cardBackground(radius: 20))
    }

    private func valueSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, suffix: String, multiplier: Double = 1) -> some View {
        HStack(spacing: 12) {
            Text(title).frame(width: 90, alignment: .leading)
            Slider(value: value, in: range)
            Text("\(Int(value.wrappedValue * multiplier))\(suffix)")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Color.appMuted)
                .frame(width: 72, alignment: .trailing)
        }
    }

    private func decoded(_ value: String) -> [String] { value.split(separator: "|").map(String.init) }
    private func encoded<S: Sequence>(_ values: S) -> String where S.Element == String { values.joined(separator: "|") }
    private func normalized(_ value: String) -> String {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "").uppercased()
        guard raw.count == 6, raw.allSatisfy({ $0.isHexDigit }) else { return "#000000" }
        return "#\(raw)"
    }
    private func colorHex(_ color: Color) -> String {
        #if os(macOS)
        let converted = NSColor(color).usingColorSpace(.sRGB) ?? NSColor.black
        #else
        let converted = UIColor(color)
        #endif
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        converted.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return String(format: "#%02X%02X%02X", Int(red * 255), Int(green * 255), Int(blue * 255))
    }

    private func restoreDefaults() {
        backgroundHex = "#000000"
        fontHex = "#FFFFFF"
        opacity = 0.91
        fontSize = 17
        boardWidth = 600
        boardHeight = 240
    }

    private func resizeFloatingPreview() {
        #if os(macOS)
        guard let panel = previewPanel, let screen = panel.screen ?? NSScreen.main else { return }
        let width = min(boardWidth, screen.frame.width)
        let height = min(boardHeight, screen.frame.height)
        panel.setFrame(
            NSRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - height, width: width, height: height),
            display: true,
            animate: false
        )
        #endif
    }

    #if os(macOS)
    private func showFloatingPreview() {
        guard previewPanel == nil, let screen = NSScreen.main else { return }
        let width = min(boardWidth, screen.frame.width)
        let height = min(boardHeight, screen.frame.height)
        let panel = PrompterThemePreviewPanel(
            contentRect: NSRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - height, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .screenSaver
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: PrompterThemeFloatingPreview())
        previewPanel = panel
        panel.orderFrontRegardless()
        panel.setFrame(
            NSRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - height, width: width, height: height),
            display: true,
            animate: false
        )
    }
    #endif
}

#if os(macOS)
private final class PrompterThemePreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Preview panels must use the full screen frame, not `visibleFrame`, so the
    /// dynamic-island ears occupy the menu-bar/notch area exactly like the real prompter.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

private struct PrompterThemeFloatingPreview: View {
    @AppStorage(AppPreferenceKey.prompterBackgroundColor) private var backgroundHex = "#000000"
    @AppStorage(AppPreferenceKey.prompterFontColor) private var fontHex = "#FFFFFF"
    @AppStorage(AppPreferenceKey.prompterBackgroundOpacity) private var opacity = 0.91
    @AppStorage(AppPreferenceKey.prompterFontSize) private var fontSize = 17.0

    var body: some View {
        ZStack(alignment: .top) {
            TextreamDynamicIslandShape(topInset: 16, bottomRadius: 18, dockProgress: 1)
                .fill(Color(hex: backgroundHex).opacity(opacity))

            VStack(spacing: 0) {
                Color.clear.frame(height: 37)
                HStack(spacing: 10) {
                    previewHistoryArrow("chevron.left")
                    Text(L.t("Tell me about a project you are proud of."))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(hex: fontHex).opacity(0.67))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    WaveformView(level: 0.6, active: true, tint: Color(hex: "#F4EA2A"))
                        .frame(width: 120, height: 20)
                    previewHistoryArrow("chevron.right")
                }
                .padding(.horizontal, 14)
                .frame(height: 44)

                ScrollView(.vertical, showsIndicators: true) {
                    Text(L.t("I led the project from discovery through launch and improved the key metric by 28%."))
                        .font(.system(size: fontSize, weight: .semibold))
                        .foregroundStyle(Color(hex: fontHex))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                }
                .frame(maxHeight: .infinity, alignment: .top)

                HStack(spacing: 6) {
                    previewToolbarButton("camera.viewfinder", tint: Color(hex: "#F4EA2A"))
                    previewToolbarButton("chevron.left.forwardslash.chevron.right", tint: Color(hex: "#F4EA2A"))
                    previewToolbarButton("waveform", tint: Color(hex: "#F4EA2A"))
                    previewToolbarButton("folder.fill", tint: Color(hex: "#F4EA2A"))
                    previewToolbarButton("arrow.triangle.2.circlepath", tint: Color(hex: "#F4EA2A"))
                    Spacer(minLength: 6)
                    previewToolbarButton("minus", tint: Color(hex: fontHex).opacity(0.76))
                    previewToolbarButton("xmark", tint: Color(hex: fontHex).opacity(0.76))
                }
                .padding(.horizontal, 10)
                .frame(height: 48)

                Capsule().fill(Color.white.opacity(0.72)).frame(width: 56, height: 5).frame(height: 16)
            }
            .padding(.horizontal, 16)
        }
    }

    private func previewHistoryArrow(_ systemImage: String) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(Color(hex: "#F4EA2A").opacity(0.28))
            .frame(width: 26, height: 26)
            .overlay(Circle().stroke(Color(hex: "#F4EA2A").opacity(0.28), lineWidth: 1.5))
    }

    private func previewToolbarButton(_ systemImage: String, tint: Color) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(tint)
            .frame(width: 34, height: 28)
            .background(Color.white.opacity(0.14))
            .clipShape(Capsule())
    }
}
#endif

private struct SettingsCardLink<Destination: View>: View {
    let title: String
    let subtitle: String
    let icon: String
    let tint: Color
    @ViewBuilder var destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination()) {
            HStack(spacing: 14) {
                iconTile(icon, tint: tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.appText)
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.appMuted)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.appMuted.opacity(0.8))
            }
            .frame(minHeight: 72)
            .padding(.horizontal, 16)
            .background(cardBackground(radius: 20))
        }
        .buttonStyle(.plain)
    }
}

struct SettingsBackButton: View {
    @Environment(\.dismiss) private var dismiss
    var title = "Settings"
    var action: (() -> Void)? = nil

    var body: some View {
        Button {
            if let action {
                action()
            } else {
                dismiss()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                Text(L.t(title))
                    .font(.system(size: 16, weight: .semibold))
            }
            .foregroundStyle(Color.appText)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

func iconTile(_ icon: String, tint: Color) -> some View {
    ZStack {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(tint.opacity(0.16))
            .frame(width: 42, height: 42)
        Image(systemName: icon)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(tint)
    }
}

func cardBackground(radius: CGFloat) -> some View {
    RoundedRectangle(cornerRadius: radius, style: .continuous)
        .fill(Color.appSurface.opacity(0.86))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(Color.appBorder, lineWidth: 1)
        }
}

// MARK: - About View

struct AboutView: View {
    #if os(macOS)
    @ObservedObject private var updateChecker = UpdateChecker.shared
    #else
    @State private var updateChecker = UpdateChecker.shared
    #endif
    @State private var selectedPolicy: AboutPolicy?

    @ViewBuilder
    var body: some View {
        if let selectedPolicy {
            SimplePolicyView(title: selectedPolicy.rawValue) {
                self.selectedPolicy = nil
            }
        } else {
            aboutContent
        }
    }

    private var aboutContent: some View {
        ZStack {
            Color.appBG.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                SettingsBackButton()
                VStack(spacing: 12) {
                    infoRow(L.t("Version"), value: appVersion)
                    infoRow(L.t("Build"), value: buildNumber)
                    infoRow(L.t("Platform"), value: platformName)
                    infoRow(L.t("Storage"), value: L.t("Local only"))
                }
                .padding(18)
                .background(cardBackground(radius: 20))

                Button {
                    #if os(macOS)
                    updateChecker.checkForUpdates()
                    #else
                    Task { await updateChecker.check(manual: true) }
                    #endif
                } label: {
                    HStack(spacing: 12) {
                        iconTile("arrow.triangle.2.circlepath", tint: Color.appPrimary)
                        VStack(alignment: .leading, spacing: 3) {
                            #if os(macOS)
                            Text(L.t("Check for Updates..."))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.appText)
                            #else
                            Text(updateChecker.isChecking ? L.t("Checking for Updates...") : L.t("Check for Updates..."))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.appText)
                            #endif
                            #if !os(macOS)
                            if !updateChecker.statusText.isEmpty {
                                Text(updateChecker.statusText)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.appMuted)
                                    .lineLimit(2)
                            }
                            #endif
                        }
                        Spacer()
                        #if os(macOS)
                        if !updateChecker.canCheckForUpdates {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.appMuted)
                        }
                        #else
                        if updateChecker.isChecking {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.appMuted)
                        }
                        #endif
                    }
                    .frame(minHeight: 52)
                    .padding(18)
                    .background(cardBackground(radius: 20))
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .disabled(!updateChecker.canCheckForUpdates)
                #else
                .disabled(updateChecker.isChecking)
                #endif

                VStack(spacing: 12) {
                    Button {
                        selectedPolicy = .privacy
                    } label: {
                        supportRow(L.t("Privacy Policy"), icon: "lock.shield.fill")
                    }
                    .buttonStyle(.plain)
                    Button {
                        selectedPolicy = .terms
                    } label: {
                        supportRow(L.t("Terms of Service"), icon: "doc.text.fill")
                    }
                    .buttonStyle(.plain)
                }
                .padding(18)
                .background(cardBackground(radius: 20))
            }
                .padding(20)
                .padding(.bottom, 120)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollContentBackground(.hidden)
        }
        .frame(maxWidth: .infinity)
        .background(Color.appBG.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .navigationTitle("")
    }

    private func infoRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Color.appMuted)
            Spacer()
            Text(value).foregroundStyle(Color.appText)
        }
        .font(.system(size: 15, weight: .medium))
    }

    private func supportRow(_ title: String, icon: String) -> some View {
        HStack(spacing: 12) {
            iconTile(icon, tint: Color.appPrimary)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.appText)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.appMuted)
        }
        .frame(minHeight: 52)
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    private var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    private var platformName: String {
        #if os(macOS)
        return "macOS"
        #else
        return "iOS"
        #endif
    }
}

struct SimplePolicyView: View {
    let title: String
    var onBack: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Color.appBG.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    SettingsBackButton(title: "About", action: onBack)
                    Text(L.t(title))
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color.appText)
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(sections, id: \.heading) { section in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(section.heading)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Color.appText)
                                Text(section.body)
                                    .font(.system(size: 14))
                                    .foregroundStyle(Color.appMuted)
                                    .lineSpacing(3)
                            }
                        }
                    }
                    .padding(20)
                    .background(cardBackground(radius: 22))
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollContentBackground(.hidden)
        }
        .frame(maxWidth: .infinity)
        .background(Color.appBG.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .navigationTitle("")
    }

    private var sections: [(heading: String, body: String)] {
        if title == "Privacy Policy" {
            return [
                (L.t("Local storage"), L.t("Jomi stores interview history, knowledge bases, API configuration, and preferences locally on your device.")),
                (L.t("Credentials"), L.t("API keys and speech-service credentials are stored in Apple Keychain. They are used only to connect directly to the provider you configure.")),
                (L.t("Third-party services"), L.t("When you use an external AI or speech provider, the question, relevant context, screenshot, or audio required for that request may be sent directly to that provider under its own privacy terms.")),
                (L.t("Your choices"), L.t("You can use Ollama and Apple on-device speech recognition for a more local workflow. You can delete locally stored interview and knowledge content from the app."))
            ]
        }
        return [
            (L.t("Using the app"), L.t("Jomi is a preparation and assistance tool. You are responsible for complying with interview rules, workplace or school policies, and local laws.")),
            (L.t("AI output"), L.t("Generated responses can be incomplete or inaccurate. Review suggestions before relying on them.")),
            (L.t("Your content"), L.t("Do not send confidential or restricted content to an external model or speech provider unless you have permission.")),
            (L.t("Availability"), L.t("External model and speech features depend on the providers you configure. Fully local availability depends on your installed local models and Apple speech resources."))
        ]
    }
}

private enum AboutPolicy: String {
    case privacy = "Privacy Policy"
    case terms = "Terms of Service"
}
