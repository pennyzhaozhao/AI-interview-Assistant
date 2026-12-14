import SwiftUI
import SwiftData
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

enum AppSection: String, CaseIterable, Identifiable {
    case interview
    case schedule
    case sender
    case knowledge
    case history
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .interview: return L.t("Interview")
        case .schedule: return L.t("Interview Schedule")
        case .sender: return L.t("Director Mode")
        case .knowledge: return L.t("Knowledge Base")
        case .history: return L.t("History")
        case .settings: return L.t("Settings")
        }
    }

    var mobileTitle: String {
        switch self {
        case .interview: return L.t("Home")
        case .schedule: return L.t("Schedule")
        case .knowledge: return L.t("Knowledge")
        case .history: return L.t("History")
        case .settings: return L.t("Settings")
        case .sender: return L.t("Director")
        }
    }

    var icon: String {
        switch self {
        case .interview: return "sparkles"
        case .schedule: return "calendar"
        case .sender: return "person.wave.2.fill"
        case .knowledge: return "LibraryIcon"
        case .history: return "clock.fill"
        case .settings: return "SettingsIcon"
        }
    }

    var usesAssetIcon: Bool {
        self == .knowledge || self == .settings
    }
}

struct ContentView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.modelContext) private var modelContext
    @AppStorage(AppPreferenceKey.themeMode) private var themeMode = AppThemeMode.dark.rawValue
    @AppStorage(AppPreferenceKey.language) private var language = AppLanguage.english.rawValue
    @State private var selection: AppSection = .interview
    @State private var activeKBIDs = Set<UUID>()
    @State private var isSidebarCollapsed = false
    @State private var isKeyboardVisible = false
    @State private var keyboardObserverTokens: [NSObjectProtocol] = []
    @State private var mockLaunchConfig: MockInterviewLaunchConfig?
    @State private var preparedInterviewID: UUID?
    @AppStorage(AppPreferenceKey.currentScheduledInterviewId) private var currentInterviewID = ""
    @Query(sort: \ScheduledInterview.startAt) private var scheduledInterviews: [ScheduledInterview]

    var body: some View {
        Group {
            if isCompact {
                mobileShell
            } else {
                desktopShell
            }
        }
        .foregroundStyle(Color.appText)
        .environment(\.locale, currentLanguage.locale)
        .preferredColorScheme(currentTheme.colorScheme)
        .onAppear {
            installKeyboardObservers()
            // Local RAG index: opens in the background and syncs with the knowledge bases (derived data).
            LocalRAGService.shared.attach(modelContext)
        }
        .onDisappear {
            removeKeyboardObservers()
        }
    }

    private var desktopShell: some View {
        HStack(spacing: 0) {
            if mockLaunchConfig == nil {
                sidebar
            }
            currentScreen
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(appBackground)
                .id(isSidebarCollapsed)
                .overlay { jomiLayer }
        }
        .frame(minWidth: 1180, minHeight: 760)
        .background(appBackground)
        .animation(.easeInOut(duration: 0.2), value: isSidebarCollapsed)
        .onChange(of: JomiCenter.shared.pendingAction) { _, action in
            guard let action else { return }
            JomiCenter.shared.pendingAction = nil
            performJomiAction(action)
        }
        .onChange(of: JomiCenter.shared.pendingPrepareID) { _, id in
            guard let id else { return }
            JomiCenter.shared.pendingPrepareID = nil
            preparedInterviewID = id
            selection = .interview
        }
        .onChange(of: mockLaunchConfig == nil) { _, closed in
            JomiCenter.shared.setMockInterviewActive(!closed)
        }
    }

    /// Jomi floats over the content area only (never the sidebar); hidden during interviews.
    @ViewBuilder
    private var jomiLayer: some View {
        #if os(macOS)
        JomiOverlay(interviews: scheduledInterviews, currentInterviewID: currentInterviewID)
        #else
        EmptyView()
        #endif
    }

    /// Runs a Jomi action id: open_page:…, open_settings:…, open_system:…, check_updates.
    private func performJomiAction(_ action: String) {
        let parts = action.split(separator: ":", maxSplits: 1).map(String.init)
        let target = parts.count > 1 ? parts[1] : ""
        switch parts.first ?? "" {
        case "open_page":
            switch target {
            case "knowledge": selection = .knowledge
            case "schedule": selection = .schedule
            case "history": selection = .history
            default: selection = .interview
            }
        case "open_kb":
            JomiCenter.shared.pendingKnowledgeBaseID = UUID(uuidString: target)
            selection = .knowledge
        case "open_interview":
            JomiCenter.shared.pendingInterviewID = UUID(uuidString: target)
            selection = .schedule
        case "open_settings":
            JomiCenter.shared.pendingSettingsSection = target
            selection = .settings
        case "open_system":
            #if os(macOS)
            let pane: String
            switch target {
            case "microphone": pane = "Privacy_Microphone"
            case "screen": pane = "Privacy_ScreenCapture"
            case "calendar": pane = "Privacy_Calendars"
            default: pane = "Privacy"
            }
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) {
                NSWorkspace.shared.open(url)
            }
            #endif
        case "check_updates":
            #if os(macOS)
            UpdateChecker.shared.checkForUpdates()
            #else
            JomiCenter.shared.pendingSettingsSection = "about"
            selection = .settings
            #endif
        default:
            break
        }
    }

    private var mobileShell: some View {
        ZStack {
            currentScreen
        }
        .safeAreaInset(edge: .bottom) {
            if !isKeyboardVisible && mockLaunchConfig == nil {
                mobileTabBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: isKeyboardVisible)
        .background(appBackground)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image("AppLogo")
                        .resizable()
                        .scaledToFit()
                    .frame(width: 38, height: 38)

                    if !isSidebarCollapsed {
                        Text("Jomi")
                            .font(.appBodyMedium)
                    }
                }
            }

            VStack(spacing: 6) {
                ForEach(visibleSections) { section in
                    sidebarButton(section)
                }
            }

            Spacer()

            if !isSidebarCollapsed, let nextInterview {
                Button {
                    selection = .schedule
                } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(L.t("Next Interview"))
                            .font(.appSmall.weight(.semibold))
                            .foregroundStyle(Color.appMuted)
                        Text("\(nextInterview.company) · \(nextInterview.role)")
                            .font(.appCaptionMedium)
                            .foregroundStyle(Color.appText)
                            .lineLimit(1)
                        HStack {
                            Text(nextInterview.startAt.formatted(date: .abbreviated, time: .shortened))
                            Spacer()
                            Text(sidebarCountdown(nextInterview))
                        }
                        .font(.appSmall)
                        .foregroundStyle(Color.appPrimary)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.appButton)
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.button, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Button {
                isSidebarCollapsed.toggle()
            } label: {
                Image(systemName: isSidebarCollapsed ? "sidebar.left" : "sidebar.leading")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.appMuted)
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(Color.appButton)
                    .clipShape(RoundedRectangle(cornerRadius: AppRadius.button, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(isSidebarCollapsed ? 12 : 18)
        .frame(width: isSidebarCollapsed ? 72 : 280)
        .background {
            ZStack {
                #if os(macOS)
                SidebarVisualEffectView()
                #else
                Rectangle()
                    .fill(.ultraThinMaterial)
                #endif

                Color.appBG
                    .opacity(currentTheme == .dark ? 0.42 : 0.56)

                LinearGradient(
                    colors: [
                        Color.white.opacity(currentTheme == .dark ? 0.035 : 0.12),
                        Color.appPrimary.opacity(currentTheme == .dark ? 0.02 : 0.014),
                        Color.clear
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
            .ignoresSafeArea(.container, edges: .top)
        }
    }

    private func sidebarButton(_ section: AppSection) -> some View {
        Button {
            selection = section
        } label: {
            HStack(spacing: 12) {
                sectionIcon(section, size: 15)
                    .frame(width: 20, height: 20)
                if !isSidebarCollapsed {
                    Text(section.title)
                        .font(.appCaptionMedium)
                    Spacer()
                    if section == .schedule, upcomingScheduleCount > 0 {
                        Text("\(upcomingScheduleCount)")
                            .font(.appSmall.weight(.bold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 7)
                            .frame(minHeight: 20)
                            .background(Color.appPrimary)
                            .clipShape(Capsule())
                    }
                }
            }
            .foregroundStyle(selection == section ? Color.appText : Color.appMuted)
            .padding(.horizontal, isSidebarCollapsed ? 0 : 14)
            .frame(height: 46)
            .frame(maxWidth: .infinity)
            .background(selection == section ? Color.appButton : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: AppRadius.button, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(section.title)
    }

    private var mobileTabBar: some View {
        HStack(spacing: 4) {
            ForEach(visibleSections) { section in
                Button {
                    selection = section
                } label: {
                    VStack(spacing: 5) {
                        sectionIcon(section, size: 16)
                            .frame(width: 20, height: 20)
                        Text(section.mobileTitle)
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(mobileSelection == section ? Color.appText : Color.appMuted)
                    .frame(maxWidth: .infinity)
                    .frame(height: 58)
                    .background(mobileSelection == section ? Color.appButton : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(.ultraThinMaterial)
        .background(Color.appSurface.opacity(0.86))
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Color.appBorder), alignment: .top)
    }

    @ViewBuilder
    private func sectionIcon(_ section: AppSection, size: CGFloat) -> some View {
        if section.usesAssetIcon {
            Image(section.icon)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: section.icon)
                .font(.system(size: size, weight: .semibold))
        }
    }

    @ViewBuilder
    private var currentScreen: some View {
        if let mockLaunchConfig {
            MockInterviewView(config: mockLaunchConfig) {
                self.mockLaunchConfig = nil
                self.selection = .interview
            }
        } else {
            screen(for: visibleSections.contains(selection) ? selection : .interview)
        }
    }

    @ViewBuilder
    private func screen(for section: AppSection) -> some View {
        switch section {
        case .interview:
            SetupView(
                activeIDs: $activeKBIDs,
                onOpenKnowledge: { selection = .knowledge },
                onOpenAPISettings: { selection = .settings },
                onOpenSchedule: { selection = .schedule },
                preparedInterviewID: preparedInterviewID,
                onPreparedInterviewConsumed: { preparedInterviewID = nil },
                onOpenMockInterview: { config in mockLaunchConfig = config }
            )
        case .schedule:
            ScheduleView { interview in
                preparedInterviewID = interview.id
                selection = .interview
            }
        case .sender:
            SenderView()
        case .knowledge:
            KnowledgeBaseManagerView(activeIDs: $activeKBIDs)
        case .history:
            HistoryView()
        case .settings:
            SettingsView()
        }
    }

    private var mobileSelection: AppSection {
        visibleSections.contains(selection) ? selection : .interview
    }

    private var visibleSections: [AppSection] {
        [.interview, .schedule, .sender, .knowledge, .history, .settings]
    }

    private var upcomingScheduleCount: Int {
        scheduledInterviews.filter { $0.startAt >= .now && $0.status == .pending }.count
    }

    private var nextInterview: ScheduledInterview? {
        scheduledInterviews.first { $0.startAt >= .now && $0.status == .pending }
    }

    private func sidebarCountdown(_ interview: ScheduledInterview) -> String {
        switch ScheduleLogic.countdown(to: interview.startAt, durationMinutes: interview.durationMinutes) {
        case .inDays(let value): return String(format: L.t("in %d days"), value)
        case .inHours(let value): return String(format: L.t("in %d hours"), value)
        case .inMinutes(let value): return String(format: L.t("in %d minutes"), value)
        case .started: return L.t("In progress")
        case .elapsed: return L.t("Ended")
        }
    }

    private var isCompact: Bool {
        horizontalSizeClass == .compact
    }

    private var currentTheme: AppThemeMode {
        AppThemeMode(rawValue: themeMode) ?? .dark
    }

    private var currentLanguage: AppLanguage {
        AppLanguage(rawValue: language) ?? .english
    }

    private var appBackground: some View {
        ZStack {
            Color.appBG.ignoresSafeArea()
            RadialGradient(
                colors: [Color.appPrimary.opacity(currentTheme == .dark ? 0.22 : 0.09), Color.clear],
                center: .topTrailing,
                startRadius: 40,
                endRadius: 520
            )
            .ignoresSafeArea()
        }
    }

    private func installKeyboardObservers() {
        #if os(iOS)
        guard keyboardObserverTokens.isEmpty else { return }
        let center = NotificationCenter.default
        let willShow = center.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                isKeyboardVisible = true
            }
        }
        let willHide = center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                isKeyboardVisible = false
            }
        }
        keyboardObserverTokens = [willShow, willHide]
        #endif
    }

    private func removeKeyboardObservers() {
        #if os(iOS)
        for token in keyboardObserverTokens {
            NotificationCenter.default.removeObserver(token)
        }
        keyboardObserverTokens = []
        #endif
    }

}


#if os(macOS)
private struct SidebarVisualEffectView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let effectView = NSVisualEffectView()
        effectView.material = .sidebar
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        return effectView
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .sidebar
        nsView.blendingMode = .behindWindow
        nsView.state = .active
    }
}

struct TransparentWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        configureWindow(for: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        configureWindow(for: nsView)
    }

    private func configureWindow(for view: NSView) {
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            window.titlebarAppearsTransparent = true
        }
    }
}
#endif
