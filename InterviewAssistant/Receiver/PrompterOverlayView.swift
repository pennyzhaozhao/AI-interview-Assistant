import SwiftUI
import Combine
import AVFoundation
import NaturalLanguage
#if os(macOS)
import AppKit
#else
import UIKit
#endif

private enum DensityMode: String, CaseIterable, Identifiable {
    case compact = "Compact"
    case balanced = "Balanced"
    case large = "Large"

    var id: String { rawValue }
    var questionSize: CGFloat {
        switch self {
        case .compact: return 18
        case .balanced: return 20
        case .large: return 24
        }
    }
    var answerSize: CGFloat {
        switch self {
        case .compact: return 22
        case .balanced: return 26
        case .large: return 36
        }
    }
}

private enum OverlayAudioMode: String, CaseIterable {
    case microphone, system, muted
}

private enum ScreenshotSubmissionState: Equatable {
    case idle, loading, success
}

struct PrompterOverlayView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage(AppPreferenceKey.language) private var language = AppLanguage.english.rawValue
    @Bindable var coordinator: ReceiverCoordinator
    var audioPolicy: PrompterAudioPolicy = .standard
    var onClose: () -> Void
    var onKB: () -> Void
    var onHistory: () -> Void

    @State private var pulse = false
    @State private var now = Date()
    @State private var density: DensityMode = .balanced
    @State private var showCodeLanguageEditor = false
    @State private var showJumpToLatest = false
    @State private var audioMode: OverlayAudioMode = .system
    @AppStorage(AppPreferenceKey.prompterAudioMode) private var storedAudioMode = OverlayAudioMode.system.rawValue
    @AppStorage(AppPreferenceKey.prompterBackgroundColor) private var prompterBackgroundColor = "#000000"
    @AppStorage(AppPreferenceKey.prompterFontColor) private var prompterFontColor = "#FFFFFF"
    @AppStorage(AppPreferenceKey.prompterBackgroundOpacity) private var prompterBackgroundOpacity = 0.91
    @AppStorage(AppPreferenceKey.prompterFontSize) private var prompterFontSize = 17.0
    @AppStorage(AppPreferenceKey.prompterWidth) private var savedPrompterWidth = 600.0
    @AppStorage(AppPreferenceKey.prompterHeight) private var savedPrompterHeight = 240.0
    @State private var progressExpanded = false
    @State private var screenshotSubmissionState: ScreenshotSubmissionState = .idle
    @State private var islandExpansion: CGFloat = 0
    @State private var islandContentVisible = false
    @State private var isIslandMinimized = false
    @State private var expandedIslandHeight: CGFloat = 240
    @State private var resizeStartHeight: CGFloat?
    @State private var resizeStartMouseY: CGFloat?
    @State private var resizeStartWidth: CGFloat?
    @State private var resizeStartMouseX: CGFloat?
    @State private var browsedTurnIndex: Int?
    @State private var modeToast: String?
    @AppStorage(AppPreferenceKey.translateEnglishQuestions) private var translationEnabled = false
    @AppStorage(AppPreferenceKey.questionTranslationSource) private var translationSourceLanguage = "en"
    @AppStorage(AppPreferenceKey.questionTranslationTarget) private var translationTargetLanguage = "zh-Hans"
    @State private var answerReader = AnswerReadAloud()
    #if os(macOS)
    @AppStorage(AppPreferenceKey.hiddenFromScreenCapture) private var isHiddenFromCapture = true
    @AppStorage(AppPreferenceKey.screenshotHotkey) private var screenshotHotkey = HotkeyManager.screenshotDefaultHotkey
    @AppStorage(AppPreferenceKey.screenshotMode) private var screenshotModeRaw = ScreenshotMode.presetRegion.rawValue
    @StateObject private var screenshotCapture = ScreenshotCapture()
    @State private var showSetupRegionAlert = false
    @Environment(PrompterDockState.self) private var dockState: PrompterDockState?
    #endif
    private let updateTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if isCompact {
                mobileBody
            } else {
                desktopBody
            }
        }
        .onChange(of: translationEnabled) { _, _ in coordinator.refreshQuestionTranslation() }
        .onChange(of: "\(translationSourceLanguage):\(translationTargetLanguage)") { _, _ in coordinator.refreshQuestionTranslation() }
    }

    private var desktopBody: some View {
        GeometryReader { geometry in
            if isIslandMinimized {
                minimizedIsland
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            } else {
                let collapsedWidth: CGFloat = 200
                let collapsedHeight: CGFloat = 37
                let currentWidth = collapsedWidth + (geometry.size.width - collapsedWidth) * islandExpansion
                let currentHeight = collapsedHeight + (geometry.size.height - collapsedHeight) * islandExpansion
                let currentTopInset = 8 + (16 - 8) * islandExpansion
                let currentBottomRadius = 8 + (18 - 8) * islandExpansion
                let islandShape = TextreamDynamicIslandShape(
                    topInset: currentTopInset,
                    bottomRadius: currentBottomRadius,
                    dockProgress: showsIslandShape ? 1 : 0
                )

                ZStack(alignment: .top) {
                    islandShape
                        .fill(Color(hex: prompterBackgroundColor).opacity(prompterBackgroundOpacity))
                        .overlay {
                            // Floating cards get a hairline so they read against any background.
                            islandShape
                                .stroke(Color.white.opacity(showsIslandShape ? 0 : 0.14), lineWidth: 1)
                        }

                    VStack(spacing: 0) {
                        Color.clear.frame(height: islandTopSpacing)
                        notchHeader
                        compactAnswerArea
                        islandToolbar
                    }
                    .padding(.horizontal, 16)
                    .frame(width: currentWidth, height: geometry.size.height, alignment: .top)
                    .clipped()
                    .opacity(islandContentVisible ? 1 : 0)
                    .allowsHitTesting(islandContentVisible)
                    .accessibilityHidden(!islandContentVisible)
                }
                #if os(macOS)
                .overlay {
                    if islandContentVisible {
                        ZStack {
                            islandEdgeDragRegions(sideInset: currentTopInset)
                            HStack(spacing: 0) {
                                horizontalResizeHandle(fromLeft: true)
                                Spacer(minLength: 0)
                                horizontalResizeHandle(fromLeft: false)
                            }
                        }
                    }
                }
                #endif
                .overlay(alignment: .bottom) {
                    islandResizeHandle
                        .opacity(islandContentVisible ? 1 : 0)
                }
                .frame(width: currentWidth, height: currentHeight, alignment: .top)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.all)
        .foregroundStyle(overlayTextPrimary)
        .onReceive(updateTimer) { now = $0 }
        .hotkeyReceivers(coordinator, screenshotHandler: handleScreenshot)
        #if os(macOS)
        .prompterShortcutReceivers(
            onPreviousQuestion: { moveHistory(-1) },
            onNextQuestion: { moveHistory(1) },
            onAnswerNewQuestion: { if coordinator.pendingInterruptQuestion != nil { coordinator.answerPendingInterrupt() } },
            onDeleteScreenshot: { if !screenshotCapture.capturedImages.isEmpty { removeLastScreenshot() } },
            onSubmitScreenshots: {
                guard !screenshotCapture.capturedImages.isEmpty, screenshotSubmissionState != .loading else { return }
                Task { @MainActor in await finishScreenshotAnalysis() }
            }
        )
        .onReceive(NotificationCenter.default.publisher(for: PrompterHotkey.cycleAudioMode.notification)) { _ in Task { await cycleAudioMode() } }
        .onReceive(NotificationCenter.default.publisher(for: PrompterHotkey.exitDualDeviceMode.notification)) { _ in
            guard audioPolicy == .allModesMutedDefault else { return }
            // Leave no screenshot selection or pending capture behind for the next session.
            screenshotCapture.cancelCapture()
            onClose()
        }
        .onChange(of: coordinator.pendingInterruptQuestion) { _, question in
            PrompterHotkeyRegistry.setPendingQuestion(question != nil)
        }
        .onChange(of: screenshotCapture.capturedImages.count) { _, count in
            PrompterHotkeyRegistry.setScreenshotSession(count > 0)
        }
        #endif
        .onAppear {
            applyDensity(.balanced)
            coordinator.fontSize = prompterFontSize
            syncPinnedState()
            let restoredAudioMode: OverlayAudioMode = audioPolicy == .microphoneAndMuted ? .microphone : audioPolicy == .allModesMutedDefault ? .muted : .system
            storedAudioMode = restoredAudioMode.rawValue
            audioMode = restoredAudioMode
            if restoredAudioMode == .system {
                coordinator.setAudioSource(.system)
            } else {
                coordinator.setAudioSource(.microphone)
            }
            #if os(macOS)
            updateScreenShareVisibility()
            registerScreenshotHotkey()
            if restoredAudioMode == .muted {
                coordinator.disableAI()
            } else if !coordinator.aiEnabled {
                Task { @MainActor in await coordinator.toggleAI() }
            }
            #endif
            logPrompterGeometry("onAppear before expansion")
            withAnimation(.easeOut(duration: 0.4)) {
                islandExpansion = 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                withAnimation(.easeOut(duration: 0.25)) {
                    islandContentVisible = true
                }
            }
        }
        .onChange(of: islandContentVisible) { _, visible in
            logPrompterGeometry("islandContentVisible=\(visible)")
            DispatchQueue.main.async {
                logPrompterGeometry("islandContentVisible=\(visible) next run loop")
            }
        }
        #if os(macOS)
        .onChange(of: screenshotCapture.captureMode) { _, mode in
            handleCaptureModeChange(mode)
        }
        .onChange(of: screenshotHotkey) { oldValue, newValue in
            NSLog("[ScreenshotHotkey] desktop AppStorage changed old=%@ new=%@", oldValue, newValue)
            registerScreenshotHotkey()
        }
        .onChange(of: isHiddenFromCapture) { _, _ in
            updateScreenShareVisibility()
        }
        .onChange(of: coordinator.mode) { _, newMode in
            showModeToast(newMode)
        }
        .alert(L.t("Set screenshot region first"), isPresented: $showSetupRegionAlert) {
            Button(L.t("OK"), role: .cancel) {}
        } message: {
            Text(L.t("Please set a screenshot region in Settings before using preset region capture."))
        }
        .alert(L.t("Screenshot Incomplete"), isPresented: captureErrorAlertBinding) {
            if screenshotCapture.captureError?.contains("权限") == true {
                Button(L.t("Open System Settings")) {
                    screenshotCapture.openScreenRecordingSettings()
                    screenshotCapture.captureError = nil
                }
            }
            Button(L.t("Cancel"), role: .cancel) {
                screenshotCapture.captureError = nil
            }
        } message: {
            Text(screenshotCapture.captureError ?? "")
        }
        #endif
    }

    #if os(macOS)
    /// Docked: fused into the notch/menu bar. Floating: an all-round rounded card.
    private var isDocked: Bool { dockState?.isDocked ?? true }
    private var showsIslandShape: Bool { dockState?.showsIslandShape ?? true }

    /// Docked content clears the menu bar/notch; a floating card only needs a small margin.
    private var islandTopSpacing: CGFloat { isDocked ? notchMenuBarHeight : 4 }

    /// Transparent drag handles along the top, left, right and bottom edges of the
    /// expanded island. The middle stays free for content; the bottom centre is left
    /// to the height-resize handle.
    private func islandEdgeDragRegions(sideInset: CGFloat) -> some View {
        let edgeThickness: CGFloat = 10
        // Keep clear of the answer area's scroller on the right edge.
        let sideWidth = sideInset + 8
        return VStack(spacing: 0) {
            PrompterTitleBarDragRegion()
                .frame(height: max(islandTopSpacing, edgeThickness))
            HStack(spacing: 0) {
                PrompterTitleBarDragRegion().frame(width: sideWidth)
                Color.clear.allowsHitTesting(false)
                PrompterTitleBarDragRegion().frame(width: sideWidth)
            }
            HStack(spacing: 0) {
                PrompterTitleBarDragRegion()
                Color.clear.frame(width: 88).allowsHitTesting(false)
                PrompterTitleBarDragRegion()
            }
            .frame(height: edgeThickness)
        }
    }

    private var notchMenuBarHeight: CGFloat {
        guard let screen = currentPrompterWindow()?.screen ?? NSScreen.main else { return 37 }
        return max(0, screen.frame.maxY - screen.visibleFrame.maxY)
    }

    private func logPrompterGeometry(_ event: String) {
        #if DEBUG
        PrompterPanel.latestPanel?.logNotchGeometry(event)
        #endif
    }

    private var captureErrorAlertBinding: Binding<Bool> {
        Binding(
            get: { screenshotCapture.captureError != nil },
            set: { if !$0 { screenshotCapture.captureError = nil } }
        )
    }
    #else
    private var isDocked: Bool { true }
    private var showsIslandShape: Bool { true }
    private var islandTopSpacing: CGFloat { notchMenuBarHeight }
    private var notchMenuBarHeight: CGFloat { 37 }
    private func logPrompterGeometry(_ event: String) {}
    #endif

    private var notchHeader: some View {
        HStack(spacing: 10) {
            historyArrow(direction: -1)
            VStack(alignment: .leading, spacing: 3) {
                Text(currentQuestion.isEmpty ? L.t("Waiting for interview question...") : currentQuestion)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(hex: prompterFontColor).opacity(0.67))
                    .lineLimit(1)
                    .truncationMode(.tail)
                questionTranslationText
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            questionTranslationMenu
            WaveformView(level: coordinator.audioLevel, active: coordinator.isVoiceDetected, tint: islandYellow)
                .frame(width: 120, height: 20)
            historyArrow(direction: 1)
        }
        .padding(.horizontal, 14)
        .frame(height: coordinator.questionTranslation(for: currentQuestion) == nil ? 44 : 62)
        #if os(macOS)
        .background(PrompterTitleBarDragRegion())
        #endif
    }

    private var thinkingProgress: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { progressExpanded.toggle() }
            } label: {
                HStack(spacing: 9) {
                    ProgressView().controlSize(.small).tint(islandYellow)
                    Text(AppLanguage.current == .chinese ? "正在思考" : "Thinking")
                        .font(.system(size: 15, weight: .semibold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(progressExpanded ? 180 : 0))
                }
                .foregroundStyle(Color(hex: prompterFontColor))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if progressExpanded {
                Text(coordinator.verificationProgress)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color(hex: prompterFontColor).opacity(0.64))
                    .lineSpacing(5)
                    .padding(.leading, 26)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var compactAnswerArea: some View {
        ZStack {
        ScrollView(.vertical, showsIndicators: true) {
            Group {
                if isPreparingAnswer && !coordinator.verificationProgress.isEmpty {
                    thinkingProgress
                } else if isPreparingAnswer || coordinator.isCodeGenerationRunning {
                    HStack(spacing: 10) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(islandYellow)
                            .controlSize(.small)
                        Text(L.t("Preparing answer suggestion..."))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color(hex: "#AAAAAA"))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if hasVisibleAnswer {
                    AnswerRenderer(
                        text: cleanAnswer,
                        fontSize: prompterFontSize,
                        primary: Color(hex: prompterFontColor),
                        secondary: Color(hex: prompterFontColor).opacity(0.67),
                        isPreparing: false,
                        reader: answerReader
                    )
                } else {
                    Text(coordinator.mode == .director ? L.t("Waiting for answer") : L.t("Waiting for AI answer..."))
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color(hex: prompterFontColor).opacity(0.46))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            ReadAloudToolbar(reader: answerReader, color: Color(hex: prompterFontColor))
        }
        .frame(maxHeight: .infinity, alignment: .top)
        if let modeToast {
            Text(modeToast)
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(.ultraThinMaterial).clipShape(Capsule())
                .transition(.opacity.combined(with: .scale))
        }
        VStack {
            Spacer()
            pendingInterruptBanner
                .padding(.bottom, 8)
        }
        }
    }

    private var islandToolbar: some View {
        HStack(spacing: 6) {
            islandButton(systemImage: "camera.viewfinder", tint: islandYellow) {
                screenshotSubmissionState = .idle
                Task { await handleScreenshot() }
            }
            if coordinator.mode == .ai { codeLanguageMenu }
            audioControl
            if coordinator.mode == .ai { islandButton(
                systemImage: "folder.fill",
                tint: islandYellow,
                badge: "\(coordinator.session?.activeKBIds.count ?? 0)"
            ) { onKB() } }
            modeSwitchButton
            captureStatusControls
            Spacer(minLength: 6)
            islandAssetButton(imageName: "OverlayMinimize", accessibilityLabel: L.t("Minimize")) {
                minimizeIsland()
            }
            islandButton(systemImage: "xmark", tint: .white.opacity(0.76)) { onClose() }
        }
        .padding(.horizontal, 10)
        .frame(height: 48)
    }

    private var minimizedIsland: some View {
        Button {
            restoreIsland()
        } label: {
            Image("OverlayRestore")
                .resizable()
                .interpolation(.high)
                .frame(width: 20, height: 20)
                .frame(width: 42, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L.t("Restore"))
        .background {
            if !isDocked {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.black.opacity(0.78))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.white.opacity(0.14), lineWidth: 1)
                    )
            }
        }
        .padding(.top, isDocked ? notchMenuBarHeight + 2 : 6)
        .frame(width: 80)
        .frame(maxHeight: .infinity, alignment: .top)
        .transition(.opacity)
    }

    private var islandResizeHandle: some View {
        ZStack {
            Capsule()
                .fill(Color.white.opacity(0.72))
                .frame(width: 56, height: 5)
            #if os(macOS)
            ResizeCursorTrackingView(horizontal: false)
            #endif
        }
        .frame(width: 64, height: 16)
        .contentShape(Rectangle())
        .gesture(islandHeightDragGesture)
        .accessibilityLabel(L.t("Resize prompt height"))
    }

    #if os(macOS)
    private func horizontalResizeHandle(fromLeft: Bool) -> some View {
        ZStack { Color.clear; ResizeCursorTrackingView(horizontal: true) }
            .frame(width: 18)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1).onChanged { _ in
                    let width = resizeStartWidth ?? (currentPrompterWindow()?.frame.width ?? CGFloat(savedPrompterWidth))
                    if resizeStartWidth == nil {
                        resizeStartWidth = width
                        resizeStartMouseX = NSEvent.mouseLocation.x
                    }
                    let delta = NSEvent.mouseLocation.x - (resizeStartMouseX ?? NSEvent.mouseLocation.x)
                    let newWidth = min(max(width + (fromLeft ? -delta : delta), 360), 1000)
                    (currentPrompterWindow() as? PrompterPanel)?.resizeIsland(
                        to: NSSize(width: newWidth, height: currentPrompterWindow()?.frame.height ?? CGFloat(savedPrompterHeight))
                    )
                }.onEnded { _ in
                    if let width = currentPrompterWindow()?.frame.width { savedPrompterWidth = width }
                    resizeStartWidth = nil
                    resizeStartMouseX = nil
                }
            )
            .accessibilityLabel(L.t("Resize prompt width"))
    }
    #endif

    private var islandHeightDragGesture: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { _ in
                #if os(macOS)
                let startHeight: CGFloat
                if let resizeStartHeight {
                    startHeight = resizeStartHeight
                } else {
                    startHeight = currentPrompterWindow()?.frame.height ?? expandedIslandHeight
                    resizeStartHeight = startHeight
                    resizeStartMouseY = NSEvent.mouseLocation.y
                }
                let startMouseY = resizeStartMouseY ?? NSEvent.mouseLocation.y
                let screenHeight = currentPrompterWindow()?.screen?.frame.height ?? 900
                let newHeight = min(max(startHeight + startMouseY - NSEvent.mouseLocation.y, 180), screenHeight)
                (currentPrompterWindow() as? PrompterPanel)?.resizeIsland(
                    to: NSSize(width: currentPrompterWindow()?.frame.width ?? CGFloat(savedPrompterWidth), height: newHeight)
                )
                #endif
            }
            .onEnded { _ in
                #if os(macOS)
                if let height = currentPrompterWindow()?.frame.height {
                    expandedIslandHeight = height
                    savedPrompterHeight = height
                }
                #endif
                resizeStartHeight = nil
                resizeStartMouseY = nil
            }
    }

    private func minimizeIsland() {
        #if os(macOS)
        if let height = currentPrompterWindow()?.frame.height {
            expandedIslandHeight = max(180, height)
        }
        #endif
        withAnimation(.easeInOut(duration: 0.22)) {
            isIslandMinimized = true
        }
        #if os(macOS)
        let menuBarHeight: CGFloat
        if let screen = currentPrompterWindow()?.screen {
            menuBarHeight = max(0, screen.frame.maxY - screen.visibleFrame.maxY)
        } else {
            menuBarHeight = 37
        }
        let minimizedHeight: CGFloat = isDocked ? max(54, menuBarHeight + 26) : 48
        (currentPrompterWindow() as? PrompterPanel)?.resizeIsland(
            to: NSSize(width: 80, height: minimizedHeight),
            animated: true
        )
        #endif
    }

    private func restoreIsland() {
        withAnimation(.easeInOut(duration: 0.22)) {
            isIslandMinimized = false
        }
        #if os(macOS)
        (currentPrompterWindow() as? PrompterPanel)?.resizeIsland(
            to: NSSize(width: savedPrompterWidth, height: max(180, savedPrompterHeight)),
            animated: true
        )
        #endif
    }

    private var islandYellow: Color { Color(hex: "#F4EA2A") }

    @ViewBuilder
    private var pendingInterruptBanner: some View {
        if let question = coordinator.pendingInterruptQuestion {
            Button {
                coordinator.answerPendingInterrupt()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "questionmark.bubble.fill")
                    Text(L.t("New question detected · Tap to answer"))
                    Text(question)
                        .lineLimit(1)
                        .foregroundStyle(Color.appMuted)
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.appSurface.opacity(0.96))
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Color.appYellow.opacity(0.65), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityHint(question)
        }
    }

    private var modeSwitchButton: some View {
        Button {
            Task { await coordinator.switchMode() }
        } label: {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(islandYellow)
                .frame(width: 34, height: 28)
                .background(Color.white.opacity(0.14))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(coordinator.mode == .ai ? "Switch to Director mode" : "Switch to AI mode")
    }

    private func historyArrow(direction: Int) -> some View {
        Button {
            moveHistory(direction)
        } label: {
            Image(systemName: direction < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(islandYellow)
                .frame(width: 26, height: 26)
                .background(Circle().fill(islandYellow.opacity(0.001)))
                .overlay(Circle().stroke(islandYellow, lineWidth: 1.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!canMoveHistory(direction))
        .opacity(canMoveHistory(direction) ? 1 : 0.28)
    }

    private func moveHistory(_ direction: Int) {
        let count = navigationItems.count
        guard count > 0 else { return }
        if direction < 0 {
            if let index = browsedTurnIndex {
                browsedTurnIndex = max(0, index - 1)
            } else {
                browsedTurnIndex = max(0, count - 2)
            }
        } else if let index = browsedTurnIndex {
            browsedTurnIndex = index >= count - 2 ? nil : index + 1
        }
        coordinator.autoScrollEnabled = browsedTurnIndex == nil
    }

    private func canMoveHistory(_ direction: Int) -> Bool {
        let count = navigationItems.count
        if direction < 0 {
            return count > 1 && (browsedTurnIndex ?? count - 1) > 0
        }
        return browsedTurnIndex != nil
    }

    private func showModeToast(_ mode: DirectorMode) {
        let message = mode == .ai ? L.t("User switched to AI mode") : L.t("User switched to Director mode")
        withAnimation { modeToast = message }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            withAnimation { modeToast = nil }
        }
        browsedTurnIndex = nil
    }

    private var codeLanguageMenu: some View {
        Button {
            showCodeLanguageEditor.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 13, weight: .bold))
                Text(coordinator.codeLanguageDraft.isEmpty ? "python" : coordinator.codeLanguageDraft)
                    .font(.system(size: 11, weight: .bold))
                    .lineLimit(1)
            }
            .foregroundStyle(islandYellow)
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(Color(hex: "#292A31"))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .layoutPriority(2)
        .popover(isPresented: $showCodeLanguageEditor, arrowEdge: .bottom) {
            codeLanguageEditor
        }
    }

    @ViewBuilder
    private var captureStatusControls: some View {
        #if os(macOS)
        switch screenshotSubmissionState {
        case .loading:
            ScreenshotLoadingIndicator()
                .frame(width: 34, height: 28)
        case .success:
            Image("ScreenshotSuccess")
                .resizable()
                .interpolation(.high)
                .frame(width: 20, height: 19)
                .frame(width: 34, height: 28)
        case .idle:
            if screenshotCapture.captureMode == .segmentDone, captureCount > 0 {
                Text(String(format: L.t("%d screenshots captured"), captureCount))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                islandIconButton(accessibilityLabel: L.t("Continue Shot")) {
                    ContinueCapturePlusIcon()
                        .frame(width: 10, height: 10)
                } action: {
                    beginScreenshotCapture(reset: false)
                }
                islandButton(systemImage: "checkmark", tint: Color(hex: "#65C889")) {
                    Task { await finishScreenshotAnalysis() }
                }
                islandIconButton(accessibilityLabel: L.t("Delete Previous Screenshot")) {
                    DeleteCaptureIcon()
                        .frame(width: 8, height: 10)
                } action: {
                    removeLastScreenshot()
                }
            } else if screenshotCapture.captureMode == .capturing {
                HStack(spacing: 5) {
                    ScreenshotLoadingIndicator()
                        .scaleEffect(0.82)
                        .frame(width: 18, height: 18)
                    Text(L.t("Getting screenshot..."))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(hex: "#AAAAAA"))
                        .lineLimit(1)
                }
                .fixedSize()
            }
        }
        #endif
    }

    private var captureCount: Int {
        #if os(macOS)
        return screenshotCapture.capturedSegments.count
        #else
        return 0
        #endif
    }

    private var audioControl: some View {
        Button {
            Task { await cycleAudioMode() }
        } label: {
            Image(systemName: audioMode == .microphone ? "mic.fill" : audioMode == .system ? "speaker.wave.2.fill" : "mic.slash.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(islandYellow)
                .frame(width: 34, height: 28)
                .background(Color.white.opacity(0.14))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    @MainActor
    private func cycleAudioMode() async {
        if audioPolicy == .microphoneAndMuted {
            if audioMode == .microphone {
                audioMode = .muted
                storedAudioMode = audioMode.rawValue
                coordinator.disableAI()
            } else {
                audioMode = .microphone
                storedAudioMode = audioMode.rawValue
                await coordinator.activateAudioSource(.microphone)
            }
            return
        }
        switch audioMode {
        case .microphone:
            coordinator.disableAI()
            audioMode = .muted
            storedAudioMode = audioMode.rawValue
        case .system:
            audioMode = .microphone
            storedAudioMode = audioMode.rawValue
            await coordinator.activateAudioSource(.microphone)
        case .muted:
            audioMode = .system
            storedAudioMode = audioMode.rawValue
            await coordinator.activateAudioSource(.system)
        }
    }

    private func islandButton(systemImage: String, tint: Color, badge: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: systemImage).font(.system(size: 13, weight: .bold))
                if let badge { Text(badge).font(.system(size: 10, weight: .bold)) }
            }
            .foregroundStyle(tint)
            .frame(width: 34, height: 28)
            .background(Color.white.opacity(0.14))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func islandAssetButton(imageName: String, accessibilityLabel: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(imageName)
                .resizable()
                .interpolation(.high)
                .frame(width: 12, height: 12)
                .frame(width: 34, height: 28)
                .background(Color.white.opacity(0.14))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }

    private func islandIconButton<Icon: View>(
        accessibilityLabel: String,
        @ViewBuilder icon: () -> Icon,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            icon()
                .frame(width: 34, height: 28)
                .background(Color.white.opacity(0.14))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }

    private var mobileBody: some View {
        VStack(spacing: 0) {
            mobileTopBar
            mobileStatusStrip
            VStack(alignment: .leading, spacing: 8) {
                Text(L.t("Question"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.appMuted)
                HStack(spacing: 12) {
                    historyArrow(direction: -1)
                    Text(hasQuestion ? currentQuestion : L.t("Waiting for interview question..."))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(hasQuestion ? overlayTextPrimary : overlayTextSecondary)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    historyArrow(direction: 1)
                    questionTranslationMenu
                }
                questionTranslationText
            }
            .padding(16)
            .frame(minHeight: 112, alignment: .topLeading)
            .background(questionBackground)

            VStack(alignment: .leading, spacing: 10) {
                Text(L.t("AI Suggested Answer"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.appMuted)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                mobileAnswerArea
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.appSurface.opacity(0.9))

            keywordsBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.appBG.ignoresSafeArea())
        .foregroundStyle(overlayTextPrimary)
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                pendingInterruptBanner
                if let modeToast {
                    Text(modeToast)
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(.ultraThinMaterial).clipShape(Capsule())
                }
            }
            .padding(.top, 12)
        }
        .onReceive(updateTimer) { now = $0 }
        .hotkeyReceivers(coordinator, screenshotHandler: handleScreenshot)
        #if os(macOS)
        .prompterShortcutReceivers(
            onPreviousQuestion: { moveHistory(-1) },
            onNextQuestion: { moveHistory(1) },
            onAnswerNewQuestion: { if coordinator.pendingInterruptQuestion != nil { coordinator.answerPendingInterrupt() } },
            onDeleteScreenshot: { if !screenshotCapture.capturedImages.isEmpty { removeLastScreenshot() } },
            onSubmitScreenshots: {
                guard !screenshotCapture.capturedImages.isEmpty, screenshotSubmissionState != .loading else { return }
                Task { @MainActor in await finishScreenshotAnalysis() }
            }
        )
        .onReceive(NotificationCenter.default.publisher(for: PrompterHotkey.cycleAudioMode.notification)) { _ in Task { await cycleAudioMode() } }
        .onReceive(NotificationCenter.default.publisher(for: PrompterHotkey.exitDualDeviceMode.notification)) { _ in
            guard audioPolicy == .allModesMutedDefault else { return }
            // Leave no screenshot selection or pending capture behind for the next session.
            screenshotCapture.cancelCapture()
            onClose()
        }
        .onChange(of: coordinator.pendingInterruptQuestion) { _, question in
            PrompterHotkeyRegistry.setPendingQuestion(question != nil)
        }
        .onChange(of: screenshotCapture.capturedImages.count) { _, count in
            PrompterHotkeyRegistry.setScreenshotSession(count > 0)
        }
        #endif
        .onAppear {
            applyDensity(.compact)
            #if os(macOS)
            updateScreenShareVisibility()
            registerScreenshotHotkey()
            #endif
        }
        .onChange(of: coordinator.mode) { _, newMode in
            showModeToast(newMode)
        }
        #if os(macOS)
        .onChange(of: screenshotCapture.captureMode) { _, mode in
            handleCaptureModeChange(mode)
        }
        .onChange(of: screenshotHotkey) { oldValue, newValue in
            NSLog("[ScreenshotHotkey] compact AppStorage changed old=%@ new=%@", oldValue, newValue)
            registerScreenshotHotkey()
        }
        .alert(L.t("Set screenshot region first"), isPresented: $showSetupRegionAlert) {
            Button(L.t("OK"), role: .cancel) {}
        } message: {
            Text(L.t("Please set a screenshot region in Settings before using preset region capture."))
        }
        #endif
    }

    private var mobileTopBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                aiButton(showText: true)
                #if os(macOS)
                screenshotButton(showText: true)
                #endif
                if coordinator.mode == .ai { codeLanguageControl(showText: true) }
                sendNowButton(showText: true)
                inputSourceMenu(showText: false)
                languageButton(showText: true)
                if coordinator.mode == .ai { knowledgeButton(showText: false) }
                modeSwitchButton
                pinButton
                closeButton
            }
        .padding(.horizontal, 10)
        }
        .frame(height: 58)
        .background(toolbarGlassBackground)
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Color.white.opacity(0.12)), alignment: .bottom)
    }

    private var mobileStatusStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                mobileStatusPill(listeningLabel, systemImage: "waveform", tint: coordinator.isSpeechListening ? .appGreen : .appMuted)
                mobileStatusPill(recordingLabel, systemImage: "record.circle", tint: isRecording ? .appDanger : .appMuted)
                mobileStatusPill(thinkingLabel, systemImage: "brain.head.profile", tint: isPreparingAnswer ? .appYellow : .appMuted)
            }
            .padding(.horizontal, 12)
        }
        .frame(height: 38)
        .background(Color.black.opacity(0.18))
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Color.white.opacity(0.10)), alignment: .bottom)
    }

    private var mobileAnswerArea: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView(showsIndicators: true) {
                    timelineContent(isMobile: true)
                }
                .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { _ in markUserBrowsingHistory() })
                jumpToLatestButton(proxy: proxy, bottomID: "mobile-answer-bottom")
                    .padding(.trailing, 14)
                    .padding(.bottom, 14)
            }
            .onChange(of: coordinator.aiText) { _, _ in
                guard coordinator.autoScrollEnabled else { return }
                showJumpToLatest = false
                withAnimation(.easeInOut(duration: 0.22)) {
                    proxy.scrollTo("mobile-answer-bottom", anchor: .bottom)
                }
            }
        }
    }

    private var topStatusBar: some View {
        ViewThatFits(in: .horizontal) {
            toolbarLarge
            toolbarMedium
            toolbarSmall
        }
        .padding(.horizontal, 9)
        .frame(height: 48)
        .background(toolbarGlassBackground)
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Color.white.opacity(0.12)), alignment: .bottom)
    }

    private var toolbarLarge: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                aiButton(showText: true)
                #if os(macOS)
                screenshotButton(showText: true)
                #endif
                if coordinator.mode == .ai { codeLanguageControl(showText: true) }
                sendNowButton(showText: true)
                inputSourceMenu(showText: true)
                languageButton(showText: true)
                if coordinator.mode == .ai { knowledgeButton(showText: true) }
                modeSwitchButton
            }
            Spacer(minLength: 10)
            HStack(spacing: 5) {
                statusChip(listeningLabel, systemImage: "waveform", tint: coordinator.isSpeechListening ? .appGreen : .appMuted, showText: true)
                statusChip(recordingLabel, systemImage: "record.circle", tint: isRecording ? .appDanger : .appMuted, showText: true)
                fontControls
                moreMenu
                pinButton
                closeButton
            }
        }
    }

    private var toolbarMedium: some View {
        HStack(spacing: 6) {
            aiButton(showText: true)
            #if os(macOS)
            screenshotButton(showText: false)
            #endif
            if coordinator.mode == .ai { codeLanguageControl(showText: false) }
            sendNowButton(showText: false)
            inputSourceMenu(showText: false)
            languageButton(showText: true)
            if coordinator.mode == .ai { knowledgeButton(showText: false) }
            modeSwitchButton
            Spacer(minLength: 8)
            statusChip(listeningLabel, systemImage: "waveform", tint: coordinator.isSpeechListening ? .appGreen : .appMuted, showText: false)
            fontControls
            moreMenu
            pinButton
            closeButton
        }
    }

    private var toolbarSmall: some View {
        HStack(spacing: 5) {
            aiButton(showText: false)
            #if os(macOS)
            screenshotButton(showText: false)
            #endif
            if coordinator.mode == .ai { codeLanguageControl(showText: false) }
            sendNowButton(showText: false)
            inputSourceMenu(showText: false)
            languageButton(showText: false)
            if coordinator.mode == .ai { knowledgeButton(showText: false) }
            modeSwitchButton
            Spacer(minLength: 5)
            fontControls
            pinButton
            closeButton
        }
    }

    private var questionArea: some View {
        HStack(spacing: 10) {
            #if os(macOS)
            if let image = coordinator.screenshotImage {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 320, maxHeight: 128)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.appBorder))
            }
            #endif

            VStack(alignment: .leading, spacing: 4) {
                ScrollView(showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(currentQuestion)
                            .font(.system(size: density.questionSize, weight: .semibold))
                            .textSelection(.enabled)
                            .foregroundStyle(hasQuestion ? overlayTextPrimary : overlayTextSecondary)
                        questionTranslationText
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                #if os(macOS)
                if coordinator.screenshotImage != nil {
                    Text(screenshotCapture.recognizedText.isEmpty ? L.t("OCR running") : L.t("OCR complete"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.appMuted)
                }
                #endif
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(lastUpdatedText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.appMuted)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .frame(height: coordinatorHasScreenshot ? 150 : 96)
        .background(questionBackground)
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Color.white.opacity(0.12)), alignment: .bottom)
    }

    private var answerArea: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView(showsIndicators: false) {
                    timelineContent(isMobile: false)
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    ReadAloudToolbar(reader: answerReader, color: overlayTextPrimary)
                }
                .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { _ in markUserBrowsingHistory() })
                jumpToLatestButton(proxy: proxy, bottomID: "bottom")
                    .padding(.trailing, 18)
                    .padding(.bottom, 18)
            }
            .onChange(of: coordinator.aiText) { _, _ in
                guard coordinator.autoScrollEnabled else { return }
                showJumpToLatest = false
                withAnimation(.easeInOut(duration: 0.22)) {
                    if isSenderPrompt {
                        proxy.scrollTo("top", anchor: .top)
                    } else {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
            }
            .onChange(of: coordinator.isAwaitingCodeLanguage) { _, _ in
                guard coordinator.autoScrollEnabled else { return }
                withAnimation(.easeInOut(duration: 0.22)) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.18))
    }

    private func timelineContent(isMobile: Bool) -> some View {
        VStack(alignment: .leading, spacing: isMobile ? 14 : 16) {
            Color.clear.frame(height: 1).id(isMobile ? "mobile-answer-top" : "top")
            ForEach(Array(overlayHistoryTurns.enumerated()), id: \.element.id) { index, turn in
                timelineTurnCard(index: index, turn: turn, isMobile: isMobile)
                    .padding(.horizontal, isMobile ? 16 : 22)
            }
            currentAnswerBlock(isMobile: isMobile)
                .padding(.horizontal, isMobile ? 16 : 22)
                .padding(.bottom, isMobile ? 20 : 14)
            Color.clear.frame(height: 1).id(isMobile ? "mobile-answer-bottom" : "bottom")
        }
        .padding(.top, overlayHistoryTurns.isEmpty ? 0 : 14)
        .frame(maxWidth: .infinity, minHeight: isMobile ? 180 : 224, alignment: isSenderPrompt ? .topLeading : .bottom)
    }

    @ViewBuilder
    private func currentAnswerBlock(isMobile: Bool) -> some View {
        #if os(macOS)
        if isPreparingAnswer && !coordinator.verificationProgress.isEmpty {
            thinkingProgress
        } else if screenshotCapture.captureMode == .segmentDone && !screenshotCapture.capturedSegments.isEmpty {
            capturedSegmentsPreview
                .padding(.vertical, 14)
        } else if isSenderPrompt && hasVisibleAnswer {
            senderPromptBlock(isMobile: isMobile)
        } else if hasVisibleAnswer {
            currentAnswerRenderer(isMobile: isMobile)
        } else {
            emptyState
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)
        }
        #else
        if hasVisibleAnswer {
            if isSenderPrompt {
                senderPromptBlock(isMobile: isMobile)
            } else {
                currentAnswerRenderer(isMobile: isMobile)
            }
        } else {
            emptyState
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)
        }
        #endif
    }

    private func currentAnswerRenderer(isMobile: Bool) -> some View {
        Group {
            if isMobile {
                AnswerRenderer(
                    text: cleanAnswer,
                    fontSize: coordinator.fontSize,
                    primary: overlayTextPrimary,
                    secondary: overlayTextSecondary,
                    isPreparing: isPreparingAnswer,
                    reader: answerReader
                )
            } else {
                AnswerRenderer(text: cleanAnswer, fontSize: answerDisplayFontSize, primary: overlayTextPrimary, secondary: overlayTextSecondary, isPreparing: isPreparingAnswer, reader: answerReader)
            }
        }
        .padding(.vertical, isMobile ? 0 : 14)
    }

    private func senderPromptBlock(isMobile: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(L.t("Prompt Sender"), systemImage: "paperplane.fill")
                .font(.system(size: isMobile ? 13 : 12, weight: .semibold))
                .foregroundStyle(Color.appMuted)
            AnswerRenderer(
                text: cleanAnswer,
                fontSize: isMobile ? 20 : max(20, answerDisplayFontSize - 4),
                primary: overlayTextPrimary,
                secondary: overlayTextSecondary,
                isPreparing: false
            )
        }
        .padding(.vertical, isMobile ? 0 : 14)
    }

    private func timelineTurnCard(index: Int, turn: ConversationTurn, isMobile: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                StatusPill(text: "\(L.t("Question")) \(index + 1)", tint: .appYellow)
                Spacer()
                Text(turn.createdAt.formatted(date: .omitted, time: .standard))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(overlayTextSecondary)
            }
            Text(turn.question)
                .font(.system(size: isMobile ? 15 : 14, weight: .semibold))
                .foregroundStyle(overlayTextPrimary)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Divider().overlay(Color.white.opacity(0.12))
            AnswerRenderer(
                text: turn.answer,
                fontSize: isMobile ? min(20, coordinator.fontSize - 4) : min(20, answerDisplayFontSize - 4),
                primary: overlayTextPrimary,
                secondary: overlayTextSecondary,
                isPreparing: false
            )
        }
        .padding(14)
        .background(Color.white.opacity(isLightTheme ? 0.32 : 0.08))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.12)))
    }

    @ViewBuilder
    private func jumpToLatestButton(proxy: ScrollViewProxy, bottomID: String) -> some View {
        if showJumpToLatest || !overlayHistoryTurns.isEmpty {
            Button {
                coordinator.autoScrollEnabled = true
                showJumpToLatest = false
                withAnimation(.easeInOut(duration: 0.2)) {
                    proxy.scrollTo(bottomID, anchor: .bottom)
                }
            } label: {
                Image(systemName: "arrow.down")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.black)
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.9))
                    .clipShape(Circle())
                    .shadow(color: Color.black.opacity(0.2), radius: 10, x: 0, y: 4)
            }
            .buttonStyle(.plain)
            .transition(.scale.combined(with: .opacity))
        }
    }

    private func markUserBrowsingHistory() {
        guard !overlayHistoryTurns.isEmpty else { return }
        coordinator.autoScrollEnabled = false
        showJumpToLatest = true
    }

    private var keywordsBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L.t("Must Mention"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.appMuted)
                Spacer()
                confidencePill
            }
            if extractedKeywords.isEmpty {
                Text(L.t("Waiting for answer keywords"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(overlayTextSecondary)
            } else {
                FlexibleTagLayout(spacing: 6, rowSpacing: 6) {
                    ForEach(extractedKeywords.prefix(4), id: \.self) { keyword in
                        keywordTag(keyword)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: isCompact ? 106 : 72, alignment: .topLeading)
        .background(Color.black.opacity(0.22))
        .overlay(Rectangle().frame(height: 1).foregroundStyle(Color.white.opacity(0.12)), alignment: .top)
    }

    private func keywordTag(_ keyword: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.appGreen)
            Text(keyword)
                .lineLimit(1)
        }
        .font(.system(size: density == .large ? 13 : 12, weight: .semibold))
        .foregroundStyle(overlayTextPrimary)
        .padding(.horizontal, density == .compact ? 7 : 9)
        .frame(height: density == .compact ? 24 : 28)
        .background(keywordBackground)
        .clipShape(Capsule())
    }

    private var fontControls: some View {
        HStack(spacing: 2) {
            Button("A-") { setFontSize(22) }
            Button("A") { setFontSize(26) }
            Button("A+") { setFontSize(30) }
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Color.black)
        .tint(Color.black)
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .frame(height: 26)
        .background(Color.white.opacity(0.76))
        .clipShape(Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.36)))
    }

    private var moreMenu: some View {
        Menu {
            Section(L.t("Density")) {
                ForEach(DensityMode.allCases) { mode in
                    Button(densityTitle(mode)) { applyDensity(mode) }
                }
            }
            Section(L.t("Controls")) {
                Button(coordinator.autoScrollEnabled ? L.t("Auto Scroll On") : L.t("Auto Scroll Off")) {
                    coordinator.autoScrollEnabled.toggle()
                }
                Button(L.t("Copy Answer")) { copyAnswer() }
                Button(L.t("History")) { onHistory() }
            }
        } label: {
            toolbarCapsule(L.t("More"), systemImage: "slider.horizontal.3", tint: .appMuted, showText: true)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.appText)
        .tint(Color.appText)
    }

    private var pinButton: some View {
        toolbarButton("", systemImage: "pin", tint: coordinator.pinned ? .appPrimary : .appMuted) {
            coordinator.pinned.toggle()
            syncPinnedState()
        }
    }

    private var closeButton: some View {
        toolbarButton("", systemImage: "xmark", tint: .appMuted) {
            onClose()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            waveform
            Text(L.t("Listening"))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(overlayTextPrimary)
            Text(L.t("Waiting for interview question"))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(overlayTextSecondary)
        }
        .onAppear { pulse = true }
    }

    #if os(macOS)
    private var capturedSegmentsPreview: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(L.t("Recognized preview"), systemImage: "doc.text.viewfinder")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.appMuted)
                Spacer()
                Text("\(screenshotCapture.segmentCount)\(L.t("shots suffix"))")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(Color.appYellow)
                    .clipShape(Capsule())
            }

            ForEach(Array(screenshotCapture.capturedSegments.enumerated()), id: \.offset) { index, segment in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(L.t("Shot")) \(index + 1)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.appYellow)
                        .frame(width: 58, alignment: .leading)

                    Text(segmentPreviewText(segment))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(overlayTextSecondary)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                .background(Color.black.opacity(isLightTheme ? 0.04 : 0.24))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.appBorder))
            }
        }
        .padding(12)
        .background(Color.appBG.opacity(0.76))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.appBorder))
    }
    #endif

    private var waveform: some View {
        HStack(spacing: 4) {
            ForEach(0..<5, id: \.self) { index in
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.appPrimary.opacity(0.85))
                    .frame(width: 4, height: pulse ? CGFloat([14, 24, 18, 28, 16][index]) : 10)
                    .animation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true).delay(Double(index) * 0.08), value: pulse)
            }
        }
        .frame(height: 30)
    }

    private func aiButton(showText: Bool) -> some View {
        toolbarButton(showText ? "AI" : "", systemImage: "sparkles", tint: coordinator.aiEnabled ? .appGreen : .appMuted) {
            Task { @MainActor in await coordinator.toggleAI() }
        }
        .disabled(coordinator.isStartingAI)
    }

    private func sendNowButton(showText: Bool) -> some View {
        toolbarButton(showText ? L.t("Send") : "", systemImage: "arrow.up.circle.fill", tint: .appYellow) {
            coordinator.forceTriggerSpeech()
        }
        .disabled(!coordinator.canForceTriggerSpeech)
        .opacity(coordinator.canForceTriggerSpeech ? 1 : 0.55)
    }

    private func codeLanguageControl(showText: Bool) -> some View {
        HStack(spacing: 3) {
            Menu {
                ForEach(["python", "c", "c++", "java", "swift", "javascript", "typescript", "go", "rust"], id: \.self) { language in
                    Button(language == "c" || language == "c++" ? language.uppercased() : language) {
                        coordinator.codeLanguageDraft = language
                        if coordinator.canGeneratePendingCode {
                            Task { await coordinator.generatePendingCode(language: language) }
                        }
                    }
                }
                Divider()
                Button(L.t("Other language...")) {
                    showCodeLanguageEditor = true
                }
            } label: {
                toolbarCapsule(codeLanguageLabel(showText: showText), systemImage: "chevron.left.forwardslash.chevron.right", tint: coordinator.canGeneratePendingCode ? .appPrimary : .appMuted, showText: true)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.appText)
            .tint(Color.appText)

            Button {
                Task { await coordinator.generatePendingCode(language: coordinator.codeLanguageDraft) }
            } label: {
                toolbarCapsule("", systemImage: coordinator.isCodeGenerationRunning ? "circle.dotted" : "play.fill", tint: coordinator.canGeneratePendingCode ? .appGreen : .appMuted, showText: false)
            }
            .buttonStyle(.plain)
            .disabled(!coordinator.canGeneratePendingCode)
            .opacity(coordinator.canGeneratePendingCode ? 1 : 0.55)
        }
        .popover(isPresented: $showCodeLanguageEditor, arrowEdge: .bottom) {
            codeLanguageEditor
        }
    }

    #if os(macOS)
    private func screenshotButton(showText: Bool) -> some View {
        Group {
            switch screenshotCapture.captureMode {
            case .idle:
                toolbarButton(showText ? L.t("Screenshot") : "", systemImage: "camera.viewfinder", tint: .appMuted) {
                    beginScreenshotCapture(reset: true)
                }

            case .capturing:
                toolbarCapsule(showText ? L.t("Selecting region...") : "", systemImage: "circle.dotted", tint: .appYellow, showText: showText)
                    .opacity(0.85)

            case .segmentDone:
                HStack(spacing: 4) {
                    Text("\(screenshotCapture.segmentCount)\(L.t("shots suffix"))")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.black)
                        .padding(.horizontal, 6)
                        .frame(height: 22)
                        .background(Color.appYellow)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    Button {
                        beginScreenshotCapture(reset: false)
                    } label: {
                        toolbarIconLabel(showText ? L.t("Continue Shot") : "") {
                            ContinueCapturePlusIcon()
                                .frame(width: 10, height: 10)
                        }
                    }
                    .buttonStyle(.plain)

                    toolbarButton(showText ? L.t("Finish Analysis") : "", systemImage: "checkmark.circle.fill", tint: .appYellow) {
                        Task { await finishScreenshotAnalysis() }
                    }

                    Button {
                        removeLastScreenshot()
                    } label: {
                        toolbarIconLabel("") {
                            DeleteCaptureIcon()
                                .frame(width: 8, height: 10)
                        }
                    }
                    .buttonStyle(.plain)
                }

            case .analyzing:
                toolbarCapsule(showText ? L.t("Analyzing") : "", systemImage: "brain", tint: .appGreen, showText: showText)
                    .opacity(0.85)
            }
        }
    }

    #endif

    private func inputSourceMenu(showText: Bool) -> some View {
        Menu {
            Button(L.t("Microphone")) { setAudio(.microphone) }
            if audioPolicy != .microphoneAndMuted {
                Button(L.t("System Audio")) { setAudio(.system) }
            }
            Button(L.t("Mute")) {
                audioMode = .muted
                storedAudioMode = audioMode.rawValue
                coordinator.disableAI()
            }
        } label: {
            toolbarCapsule(inputSourceLabel(showText: showText), systemImage: inputSourceIcon, tint: coordinator.isSpeechListening ? .appGreen : .appMuted, showText: showText)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.appText)
        .tint(Color.appText)
    }

    private func languageButton(showText: Bool) -> some View {
        toolbarButton(languageLabel(showText: showText), systemImage: "globe", tint: .appPrimary) {
            coordinator.toggleLanguage()
        }
    }

    private func knowledgeButton(showText: Bool) -> some View {
        toolbarButton(showText ? "\(coordinator.session?.activeKBIds.count ?? 0)" : "", systemImage: "folder", tint: .appPrimary) {
            onKB()
        }
    }

    private var codeLanguageEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L.t("Choose code language"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.appMuted)
            HStack(spacing: 8) {
                TextField("python", text: $coordinator.codeLanguageDraft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 140)
                    .onSubmit { showCodeLanguageEditor = false }
                Button(L.t("Save")) {
                    showCodeLanguageEditor = false
                    if coordinator.canGeneratePendingCode {
                        Task { await coordinator.generatePendingCode(language: coordinator.codeLanguageDraft) }
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            FlexibleTagLayout(spacing: 6, rowSpacing: 6) {
                ForEach(["python", "c", "c++", "java", "swift", "javascript", "go"], id: \.self) { language in
                    Button(language == "c" || language == "c++" ? language.uppercased() : language) {
                        coordinator.codeLanguageDraft = language
                        showCodeLanguageEditor = false
                        if coordinator.canGeneratePendingCode {
                            Task { await coordinator.generatePendingCode(language: language) }
                        }
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .buttonStyle(.bordered)
                }
            }
            if coordinator.canGeneratePendingCode {
                Button {
                    showCodeLanguageEditor = false
                    Task { await coordinator.generatePendingCode(language: coordinator.codeLanguageDraft) }
                } label: {
                    Label(L.t("Generate Code"), systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(width: 300)
        .background(Color.appSurface)
    }

    private func toolbarButton(_ title: String, systemImage: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            toolbarCapsule(title, systemImage: systemImage, tint: tint, showText: !title.isEmpty)
        }
        .buttonStyle(.plain)
    }

    private func toolbarIconLabel<Icon: View>(
        _ title: String,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        HStack(spacing: 4) {
            icon()
            if !title.isEmpty {
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .foregroundStyle(Color.appText)
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, title.isEmpty ? 8 : 7)
        .frame(height: isCompact ? 38 : 26)
        .frame(minWidth: isCompact ? (title.isEmpty ? 44 : 58) : nil)
        .fixedSize(horizontal: true, vertical: false)
        .background(Color.appButton)
        .clipShape(Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.36)))
    }

    private func codeLanguageLabel(showText: Bool) -> String {
        let language = coordinator.codeLanguageDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if showText { return language.isEmpty ? "code" : language }
        return language.isEmpty ? "py" : String(language.prefix(4))
    }

    private func statusChip(_ title: String, systemImage: String, tint: Color, showText: Bool) -> some View {
        toolbarCapsule(title, systemImage: systemImage, tint: tint, showText: showText)
    }

    private func mobileStatusPill(_ title: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(iconColor(for: tint))
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(textColor(for: tint))
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(backgroundColor(for: tint))
        .clipShape(Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.36)))
    }

    private func toolbarCapsule(_ title: String, systemImage: String, tint: Color, showText: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(iconColor(for: tint))
            if showText {
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .foregroundStyle(textColor(for: tint))
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .tint(Color.black)
        .padding(.horizontal, showText ? 7 : 8)
        .frame(height: isCompact ? 38 : 26)
        .frame(minWidth: isCompact ? (showText ? 58 : 44) : nil)
        .fixedSize(horizontal: true, vertical: false)
        .background(backgroundColor(for: tint))
        .clipShape(Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.36)))
        .animation(.easeInOut(duration: 0.16), value: showText)
    }

    private var confidencePill: some View {
        Text("\(Int(coordinator.confidence * 100))%")
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .foregroundStyle(confidenceColor)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(Color.appSurface.opacity(0.9))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Color.appBorder))
    }

    private func inputSourceLabel(showText: Bool) -> String {
        guard showText else { return "" }
        return coordinator.audioSource == .microphone ? L.t("Mic") : L.t("System")
    }

    private var inputSourceIcon: String {
        coordinator.audioSource == .microphone ? "mic" : "speaker.wave.2"
    }

    private func languageLabel(showText: Bool) -> String {
        guard showText else { return "" }
        switch coordinator.languageCode {
        case "zh-CN": return "中文"
        case "auto": return "Auto"
        default: return "EN"
        }
    }

    private var listeningLabel: String {
        if coordinator.isStartingAI { return L.t("Starting") }
        if coordinator.isSpeechListening { return L.t("Listening") }
        return L.t("Standby")
    }

    private var recordingLabel: String {
        isRecording ? L.t("Recording") : L.t("Idle")
    }

    private var thinkingLabel: String {
        isPreparingAnswer ? L.t("Thinking") : L.t("Ready")
    }

    private var currentQuestion: String {
        if let browsedTurn { return browsedTurn.question }
        return baseCurrentQuestion
    }

    private var questionTranslationMenu: some View {
        Menu {
            Toggle(L.t("Question translation"), isOn: $translationEnabled)
            if translationEnabled {
                Picker(L.t("Source language"), selection: $translationSourceLanguage) {
                    ForEach(QuestionTranslationLanguage.sources.filter { $0.rawValue != translationTargetLanguage }, id: \.rawValue) {
                        Text(L.t($0.name)).tag($0.rawValue)
                    }
                }
                Picker(L.t("Target language"), selection: $translationTargetLanguage) {
                    ForEach(QuestionTranslationLanguage.targets.filter { $0.rawValue != translationSourceLanguage }, id: \.rawValue) {
                        Text(L.t($0.name)).tag($0.rawValue)
                    }
                }
            }
        } label: {
            Image("QuestionTranslation").resizable().scaledToFit()
                .frame(width: 17, height: 17)
                .foregroundStyle(translationEnabled ? islandYellow : Color(hex: prompterFontColor).opacity(0.67))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(L.t("Question translation"))
    }

    @ViewBuilder
    private var questionTranslationText: some View {
        if let translation = coordinator.questionTranslation(for: currentQuestion) {
            Text(translation)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color(hex: prompterFontColor).opacity(0.88))
                .textSelection(.enabled)
        }
    }

    private var baseCurrentQuestion: String {
        guard hasQuestion else { return L.t("Question") }
        return (coordinator.lastQuestion.isEmpty ? coordinator.prompterText : coordinator.lastQuestion)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasQuestion: Bool {
        let text = (coordinator.lastQuestion.isEmpty ? coordinator.prompterText : coordinator.lastQuestion)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text != "Waiting for interview question..." && text != L.t("Waiting for interview question...")
    }

    private var cleanAnswer: String {
        if let browsedTurn { return browsedTurn.answer }
        return baseCleanAnswer
    }

    private var baseCleanAnswer: String {
        coordinator.aiText
            .replacingOccurrences(of: "💡", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var overlayHistoryTurns: [ConversationTurn] {
        guard let session = coordinator.session else { return [] }
        var turns = session.turns.sorted { $0.createdAt < $1.createdAt }
        if let last = turns.last {
            let sameQuestion = last.question.trimmingCharacters(in: .whitespacesAndNewlines) == baseCurrentQuestion
            let sameAnswer = last.answer.trimmingCharacters(in: .whitespacesAndNewlines) == baseCleanAnswer
            if sameQuestion && sameAnswer {
                turns.removeLast()
            }
        }
        return turns
    }

    private struct NavigationItem {
        let question: String
        let answer: String
    }

    private var navigationItems: [NavigationItem] {
        if coordinator.mode == .director {
            return coordinator.directorQuestions.map { NavigationItem(question: $0.text, answer: $0.renderedAnswer) }
        }
        var items = (coordinator.session?.turns ?? [])
            .sorted { $0.createdAt < $1.createdAt }
            .map { NavigationItem(question: $0.question, answer: $0.answer) }
        if !baseCurrentQuestion.isEmpty {
            let isDuplicate = items.last.map {
                $0.question.trimmingCharacters(in: .whitespacesAndNewlines) == baseCurrentQuestion &&
                $0.answer.trimmingCharacters(in: .whitespacesAndNewlines) == baseCleanAnswer
            } ?? false
            if !isDuplicate {
                items.append(NavigationItem(question: baseCurrentQuestion, answer: baseCleanAnswer))
            }
        }
        return items
    }

    private var browsedTurn: NavigationItem? {
        guard let index = browsedTurnIndex, navigationItems.indices.contains(index) else { return nil }
        return navigationItems[index]
    }

    private var hasAnswer: Bool {
        let answer = cleanAnswer
        return !answer.isEmpty && answer != "Preparing answer suggestion..." && answer != L.t("Preparing answer suggestion...")
    }

    private var isSenderPrompt: Bool {
        coordinator.lastQuestion == "Prompt Sender" || coordinator.mode == .director
    }

    private var hasVisibleAnswer: Bool {
        !cleanAnswer.isEmpty
    }

    private var isPreparingAnswer: Bool {
        cleanAnswer == "Preparing answer suggestion..." || cleanAnswer == L.t("Preparing answer suggestion...")
    }

    private var extractedKeywords: [String] {
        guard hasAnswer else { return [] }
        let fallback = AppLanguage(rawValue: language) == .chinese
            ? ["用户研究", "利益相关者", "设计系统", "影响"]
            : ["User Research", "Stakeholder", "Design System", "Impact"]
        let stopWords: Set<String> = ["that", "with", "from", "this", "then", "they", "were", "have", "about", "would", "could", "first", "when", "into", "also", "helped", "through", "because", "there", "their", "successfully"]
        let words = cleanAnswer
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count > 5 && !stopWords.contains($0.lowercased()) }
        var seen = Set<String>()
        let keywords = words.compactMap { word -> String? in
            let normalized = word.lowercased()
            guard !seen.contains(normalized) else { return nil }
            seen.insert(normalized)
            return word.prefix(1).uppercased() + word.dropFirst()
        }
        return Array((keywords + fallback).prefix(4))
    }

    private var lastUpdatedText: String {
        guard let updated = coordinator.lastUpdatedAt else { return L.t("Waiting") }
        let seconds = max(0, Int(now.timeIntervalSince(updated)))
        if seconds < 1 { return L.t("Now") }
        return AppLanguage(rawValue: language) == .chinese ? "\(seconds) 秒前" : "\(seconds)s ago"
    }

    private var confidenceColor: Color {
        if coordinator.confidence >= 0.72 { return .appGreen }
        if coordinator.confidence >= 0.45 { return .appYellow }
        return .appDanger
    }

    private var isCompact: Bool {
        horizontalSizeClass == .compact
    }

    private var coordinatorHasScreenshot: Bool {
        #if os(macOS)
        return coordinator.screenshotImage != nil
        #else
        return false
        #endif
    }

    private var answerDisplayFontSize: CGFloat {
        coordinatorHasScreenshot ? min(18, coordinator.fontSize) : coordinator.fontSize
    }

    private var isLightTheme: Bool {
        AppThemeMode.current == .light
    }

    private var prompterGlassBackground: Color {
        isLightTheme ? Color.white.opacity(0.42) : Color(hex: "#061326").opacity(0.58)
    }

    private var toolbarGlassBackground: Color {
        isLightTheme ? Color.white.opacity(0.34) : Color(hex: "#07172B").opacity(0.34)
    }

    private var overlayTextPrimary: Color {
        Color(hex: prompterFontColor)
    }

    private var overlayTextSecondary: Color {
        Color(hex: prompterFontColor).opacity(0.72)
    }

    private var questionBackground: Color {
        isLightTheme ? Color.white.opacity(0.24) : Color.black.opacity(0.24)
    }

    private var keywordBackground: Color {
        isLightTheme ? Color.white.opacity(0.28) : Color.white.opacity(0.10)
    }

    private var isRecording: Bool {
        coordinator.speechStatusText.contains("录音") || coordinator.speechStatusText.contains("Recording")
    }

    private func textColor(for tint: Color) -> Color {
        Color.black
    }

    private func iconColor(for tint: Color) -> Color {
        Color.black
    }

    private func backgroundColor(for tint: Color) -> Color {
        if tint == .appMuted {
            return Color.white.opacity(0.76)
        }
        if tint == .appYellow {
            return Color.appYellow.opacity(0.86)
        }
        if tint == .appGreen {
            return Color.appGreen.opacity(0.82)
        }
        if tint == .appDanger {
            return Color.appDanger.opacity(0.74)
        }
        return Color(hex: "#C8D6FF").opacity(0.86)
    }

    private func densityTitle(_ mode: DensityMode) -> String {
        switch mode {
        case .compact: return L.t("Compact")
        case .balanced: return L.t("Balanced")
        case .large: return L.t("Large")
        }
    }

    private func applyDensity(_ mode: DensityMode) {
        density = mode
        setFontSize(mode.answerSize)
    }

    private func syncPinnedState() {
        #if os(macOS)
        PrompterPanel.latestPanel?.setPinned(coordinator.pinned)
        #endif
    }

    private func setFontSize(_ size: CGFloat) {
        coordinator.fontSize = min(36, max(22, size))
    }

    private func setAudio(_ source: AudioSource) {
        Task { @MainActor in
            audioMode = source == .microphone ? .microphone : .system
            storedAudioMode = audioMode.rawValue
            await coordinator.activateAudioSource(source)
        }
    }

    private func copyAnswer() {
        guard hasAnswer else { return }
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cleanAnswer, forType: .string)
        #else
        UIPasteboard.general.string = cleanAnswer
        #endif
    }

    #if os(macOS)
    private var screenshotMode: ScreenshotMode {
        ScreenshotMode(rawValue: screenshotModeRaw) ?? .presetRegion
    }

    private func registerScreenshotHotkey() {
        guard InterviewWindowPresence.hasOpenBoards else {
            NSLog("[ScreenshotHotkey] skipped registration key=%@ because no board is tracked", screenshotHotkey)
            return
        }
        let registered = HotkeyManager.shared.register(key: screenshotHotkey, id: HotkeyManager.screenshotID) {
            NSLog("[ScreenshotHotkey] Carbon action posting .screenshotHotkey")
            NotificationCenter.default.post(name: .screenshotHotkey, object: nil)
        }
        NSLog(
            "[ScreenshotHotkey] registration key=%@ result=%@ isRegistered=%@ boardsOpen=%@",
            screenshotHotkey,
            registered ? "true" : "false",
            HotkeyManager.shared.isRegistered(id: HotkeyManager.screenshotID) ? "true" : "false",
            InterviewWindowPresence.hasOpenBoards ? "true" : "false"
        )
    }

    private func updateScreenShareVisibility() {
        let panels = NSApp.windows.compactMap { $0 as? PrompterPanel }
        if !panels.isEmpty {
            panels.forEach { $0.setHiddenFromScreenCapture(isHiddenFromCapture) }
        } else if let panel = currentPrompterWindow() as? PrompterPanel {
            panel.setHiddenFromScreenCapture(isHiddenFromCapture)
        } else {
            currentPrompterWindow()?.sharingType = isHiddenFromCapture ? .none : .readOnly
        }
    }

    private func currentPrompterWindow() -> NSWindow? {
        PrompterPanel.latestPanel
            ?? NSApp.windows.compactMap { $0 as? PrompterPanel }.last
            ?? NSApp.keyWindow
    }

    @MainActor
    private func handleScreenshot() async {
        NSLog(
            "[ScreenshotHotkey] handleScreenshot mode=%@ screenshotMode=%@ hasPresetRegion=%@ permission=%@",
            String(describing: screenshotCapture.captureMode),
            screenshotMode.rawValue,
            screenshotCapture.hasPresetRegion ? "true" : "false",
            screenshotCapture.hasScreenCapturePermission ? "true" : "false"
        )
        switch screenshotCapture.captureMode {
        case .idle:
            screenshotSubmissionState = .idle
            beginScreenshotCapture(reset: true)
        case .segmentDone:
            screenshotSubmissionState = .idle
            beginScreenshotCapture(reset: false)
        case .capturing, .analyzing:
            NSLog("[ScreenshotHotkey] ignored because capture is already %@", String(describing: screenshotCapture.captureMode))
            return
        }
    }

    @MainActor
    private func beginScreenshotCapture(reset: Bool) {
        switch screenshotMode {
        case .presetRegion:
            screenshotCapture.refreshPresetRegion()
            guard screenshotCapture.hasPresetRegion else {
                NSLog("[ScreenshotHotkey] preset capture stopped because no preset region is configured")
                showSetupRegionAlert = true
                return
            }
            NSLog("[ScreenshotHotkey] starting preset-region capture reset=%@", reset ? "true" : "false")
            Task { @MainActor in
                await screenshotCapture.silentCaptureSegment(reset: reset)
            }
        case .manualSelect:
            NSLog("[ScreenshotHotkey] starting manual selection reset=%@", reset ? "true" : "false")
            beginManualScreenshotCapture(reset: reset)
        }
    }

    @MainActor
    private func beginManualScreenshotCapture(reset: Bool) {
        Task { @MainActor in
            if reset {
                screenshotCapture.startMultiCapture()
            } else {
                screenshotCapture.continueCapture()
            }
        }
    }

    @MainActor
    private func removeLastScreenshot() {
        _ = screenshotCapture.removeLastCapture()
        coordinator.screenshotImage = screenshotCapture.capturedImages.last
        screenshotSubmissionState = .idle
    }

    @MainActor
    private func finishScreenshotAnalysis() async {
        progressExpanded = false
        screenshotSubmissionState = .loading
        let capturedImages = screenshotCapture.capturedImages
        coordinator.showCompanionScreenshots(capturedImages)
        let recognizedText = screenshotCapture.finishAndMerge().trimmingCharacters(in: .whitespacesAndNewlines)
        // Every captured image goes to a vision-capable model, which also covers questions
        // whose options are figures (and figure-only questions OCR cannot read at all).
        // Director mode always transmits the original screenshot. It must not depend
        // on whether the configured AI model supports vision input.
        let capturedJPEG = capturedImages.compactMap { ReceiverCoordinator.jpegForModel($0) }
        let imagesForModel = coordinator.mode == .director
            ? capturedJPEG
            : (coordinator.canSendImagesToAI ? capturedJPEG : [])
        guard !recognizedText.isEmpty || !imagesForModel.isEmpty else {
            coordinator.aiText = L.t("No clear question was recognized. Try capturing a larger region.")
            coordinator.confidence = 0.18
            screenshotCapture.resetMultiCapture()
            screenshotSubmissionState = .idle
            return
        }

        await coordinator.askScreenshotQuestion(rawText: recognizedText, imagesJPEG: imagesForModel)
        screenshotCapture.resetMultiCapture()
        screenshotSubmissionState = .success
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard screenshotSubmissionState == .success else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                screenshotSubmissionState = .idle
            }
        }
    }

    @MainActor
    private func handleCaptureModeChange(_ mode: ScreenshotCapture.CaptureMode) {
        switch mode {
        case .segmentDone:
            currentPrompterWindow()?.orderFrontRegardless()
            updateScreenShareVisibility()
        case .idle, .analyzing:
            currentPrompterWindow()?.orderFrontRegardless()
            updateScreenShareVisibility()
        case .capturing:
            break
        }
    }

    private func segmentPreviewText(_ segment: String) -> String {
        let prefix = String(segment.prefix(120))
        return segment.count > 120 ? "\(prefix)..." : prefix
    }
    #else
    @MainActor
    private func handleScreenshot() async {}
    #endif
}

#if os(macOS)
/// Scrolls the prompter's answer text (the tallest scroll view in the panel) by most of a page.
@MainActor
enum PrompterTextScroller {
    static func scroll(up: Bool) {
        guard let root = PrompterPanel.latestPanel?.contentView,
              let scrollView = tallestScrollView(in: root),
              let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let step = max(60, clip.bounds.height * 0.6)
        let maxY = max(0, document.frame.height - clip.bounds.height)
        // SwiftUI scroll views use a flipped document: larger y is further down.
        let current = clip.bounds.origin.y
        let target = min(max(0, current + (up ? -step : step)), maxY)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: target))
        }
        scrollView.reflectScrolledClipView(clip)
    }

    private static func tallestScrollView(in view: NSView) -> NSScrollView? {
        var best: NSScrollView?
        var bestHeight: CGFloat = 0
        func visit(_ node: NSView) {
            if let scrollView = node as? NSScrollView, let height = scrollView.documentView?.frame.height,
               height > scrollView.contentView.bounds.height + 1, height > bestHeight {
                best = scrollView
                bestHeight = height
            }
            node.subviews.forEach(visit)
        }
        visit(view)
        return best
    }
}

private extension View {
    /// Prompter shortcuts from Settings › Keyboard Shortcuts (see PrompterHotkeyRegistry).
    func prompterShortcutReceivers(
        onPreviousQuestion: @escaping @MainActor () -> Void,
        onNextQuestion: @escaping @MainActor () -> Void,
        onAnswerNewQuestion: @escaping @MainActor () -> Void,
        onDeleteScreenshot: @escaping @MainActor () -> Void,
        onSubmitScreenshots: @escaping @MainActor () -> Void
    ) -> some View {
        self
            .onReceive(NotificationCenter.default.publisher(for: PrompterHotkey.scrollUp.notification)) { _ in
                PrompterTextScroller.scroll(up: true)
            }
            .onReceive(NotificationCenter.default.publisher(for: PrompterHotkey.scrollDown.notification)) { _ in
                PrompterTextScroller.scroll(up: false)
            }
            .onReceive(NotificationCenter.default.publisher(for: PrompterHotkey.previousQuestion.notification)) { _ in
                onPreviousQuestion()
            }
            .onReceive(NotificationCenter.default.publisher(for: PrompterHotkey.nextQuestion.notification)) { _ in
                onNextQuestion()
            }
            .onReceive(NotificationCenter.default.publisher(for: PrompterHotkey.answerNewQuestion.notification)) { _ in
                onAnswerNewQuestion()
            }
            .onReceive(NotificationCenter.default.publisher(for: PrompterHotkey.deleteLastScreenshot.notification)) { _ in
                onDeleteScreenshot()
            }
            .onReceive(NotificationCenter.default.publisher(for: PrompterHotkey.submitScreenshots.notification)) { _ in
                onSubmitScreenshots()
            }
    }
}
#endif

private extension View {
    @ViewBuilder
    func hotkeyReceivers(_ coordinator: ReceiverCoordinator, screenshotHandler: @escaping @MainActor () async -> Void) -> some View {
        #if os(macOS)
        self.onReceive(NotificationCenter.default.publisher(for: .screenshotHotkey)) { _ in
            NSLog("[ScreenshotHotkey] .screenshotHotkey notification received")
            Task { await screenshotHandler() }
        }
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct ResizeCursorTrackingView: NSViewRepresentable {
    let horizontal: Bool

    func makeNSView(context: Context) -> ResizeCursorNSView {
        ResizeCursorNSView(horizontal: horizontal)
    }

    func updateNSView(_ nsView: ResizeCursorNSView, context: Context) {
        nsView.horizontal = horizontal
        nsView.window?.invalidateCursorRects(for: nsView)
    }
}

private final class ResizeCursorNSView: NSView {
    var horizontal: Bool

    init(horizontal: Bool) {
        self.horizontal = horizontal
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: horizontal ? .resizeLeftRight : .resizeUpDown)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.invalidateCursorRects(for: self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
#endif

struct AnswerSpeechCue: Equatable {
    struct Word: Equatable {
        let speech: NSRange
        let display: NSRange
    }

    let section: Int
    let block: Int
    let spoken: String
    let words: [Word]

    static func inlineMarkdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    private static let unspoken = try! NSRegularExpression(pattern:
        #"\x60+[^\n]+?\x60+|\\\[[\s\S]*?\\\]|\\\([\s\S]*?\\\)|\$\$[\s\S]*?\$\$|(?<![\\$])\$(?![\s$])[^$\n]+?\$(?![\d$])|\\begin\{([^}]+)\}[\s\S]*?\\end\{\1\}"#)
    private static let wordPattern = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+(?:[’'-][\p{L}\p{N}]+)*"#)

    static func parse(_ answer: String) -> [Self] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.setLanguage(.english)
        var cues: [Self] = []
        for (section, part) in AnswerBlock.parse(answer).enumerated() {
            guard case .text(let source) = part else { continue }
            let prose = MarkdownDisplayBlock.parse(unspokenProse(source))
            let original = MarkdownDisplayBlock.parse(source)
            for (index, block) in prose.enumerated() {
                guard index < original.count, let speechText = block.prose else { continue }
                let speech = String(inlineMarkdown(speechText).characters)
                let visible = String(inlineMarkdown(original[index].prose ?? "").characters)
                let visibleText = visible as NSString
                let visibleWords = wordPattern.matches(in: visible, range: NSRange(location: 0, length: visibleText.length))
                var nextWord = 0
                tokenizer.string = speech
                tokenizer.enumerateTokens(in: speech.startIndex..<speech.endIndex) { range, _ in
                    let sentence = String(speech[range])
                        .replacingOccurrences(of: #"\uFFFC+"#, with: " ", options: .regularExpression)
                        .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard sentence.range(of: #"[A-Za-z]"#, options: .regularExpression) != nil,
                          sentence.range(of: #"[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}]"#, options: .regularExpression) == nil else { return true }
                    let sentenceText = sentence as NSString
                    let words = wordPattern.matches(in: sentence, range: NSRange(location: 0, length: sentenceText.length))
                        .compactMap { match -> Word? in
                            let spokenWord = sentenceText.substring(with: match.range)
                            guard let found = visibleWords[nextWord...].firstIndex(where: {
                                visibleText.substring(with: $0.range) == spokenWord
                            }) else { return nil }
                            nextWord = found + 1
                            return Word(speech: match.range, display: visibleWords[found].range)
                        }
                    cues.append(Self(section: section, block: index, spoken: sentence, words: words))
                    return true
                }
            }
        }
        return cues
    }

    private static func unspokenProse(_ source: String) -> String {
        let working = NSMutableString(string: source)
        let range = NSRange(location: 0, length: working.length)
        for match in unspoken.matches(in: source, range: range).reversed() {
            let masked = working.substring(with: match.range)
                .replacingOccurrences(of: #"[^\r\n]+"#, with: "\u{FFFC}", options: .regularExpression)
            working.replaceCharacters(in: match.range, with: masked)
        }
        return working as String
    }
}

@MainActor
@Observable
final class AnswerReadAloud: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var activeUtterance: ObjectIdentifier?
    private(set) var cues: [AnswerSpeechCue] = []
    private(set) var index = 0
    var slow = true
    private(set) var voiceUnavailable = false
    private var utteranceOffset = 0
    private var offset = 0
    private var readThrough = 0
    private var started = false
    private var paused = false
    private var finished = false
    var isSpeaking: Bool { activeUtterance != nil && !paused }

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func update(_ text: String) {
        let next = AnswerSpeechCue.parse(text)
        voiceUnavailable = false
        if started && (!next.indices.contains(index) || next[index] != cues[index]) {
            stop()
            index = 0
            started = false
        }
        cues = next
    }

    func start(at passage: Int = 0, offset position: Int = 0) {
        guard cues.indices.contains(passage) else { return }
        stop()
        index = passage
        offset = position
        readThrough = position
        started = true
        finished = false
        speak()
    }

    func seek(section: Int, block: Int, character: Int) -> Bool {
        for (passage, cue) in cues.enumerated() where cue.section == section && cue.block == block {
            if let word = cue.words.first(where: { NSLocationInRange(character, $0.display) }) {
                start(at: passage, offset: word.speech.location)
                return true
            }
        }
        return false
    }

    func togglePlayback() {
        if !started || finished {
            start()
        } else if isSpeaking {
            if synthesizer.pauseSpeaking(at: .immediate) { paused = true }
        } else if paused {
            paused = false
            if !synthesizer.continueSpeaking() {
                stop()
                speak()
            }
        } else {
            speak()
        }
    }

    func changeSpeed() {
        slow.toggle()
        guard activeUtterance != nil else { return }
        let wasPlaying = isSpeaking
        stop()
        if wasPlaying { speak() }
    }

    func highlight(section: Int, block: Int) -> [NSRange] {
        guard started, cues.indices.contains(index) else { return [] }
        return (0...index).flatMap { position -> [NSRange] in
            let cue = cues[position]
            guard cue.section == section && cue.block == block else { return [] }
            let end = position == index ? readThrough : (cue.spoken as NSString).length
            return cue.words.filter { NSMaxRange($0.speech) <= end }
                .map(\.display)
        }
    }

    func following(section: Int, block: Int) -> NSRange? {
        guard started, isSpeaking, cues.indices.contains(index) else { return nil }
        let cue = cues[index]
        guard cue.section == section && cue.block == block else { return nil }
        return cue.words.first(where: { NSMaxRange($0.speech) > offset })?.display
    }

    private func speak() {
        guard cues.indices.contains(index) else { return }
        guard let voice = AVSpeechSynthesisVoice(language: "en-US")
            ?? AVSpeechSynthesisVoice.speechVoices().first(where: { $0.language.hasPrefix("en-") }) else {
            voiceUnavailable = true
            return
        }
        voiceUnavailable = false
        let utterance = AVSpeechUtterance(string: (cues[index].spoken as NSString).substring(from: offset))
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * (slow ? 0.76 : 1)
        utteranceOffset = offset
        activeUtterance = ObjectIdentifier(utterance)
        synthesizer.speak(utterance)
    }

    func stop() {
        activeUtterance = nil
        paused = false
        if synthesizer.isSpeaking || synthesizer.isPaused { synthesizer.stopSpeaking(at: .immediate) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.activeUtterance == id, !self.paused else { return }
            self.offset = self.utteranceOffset + range.location
            self.readThrough = self.utteranceOffset + NSMaxRange(range)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finish(ObjectIdentifier(utterance), advance: true)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finish(ObjectIdentifier(utterance), advance: false)
    }

    private nonisolated func finish(_ id: ObjectIdentifier, advance: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.activeUtterance == id else { return }
            self.activeUtterance = nil
            guard advance else { return }
            self.readThrough = (self.cues[self.index].spoken as NSString).length
            if self.cues.indices.contains(self.index + 1) {
                self.index += 1
                self.offset = 0
                self.readThrough = 0
                if !self.paused { self.speak() }
            } else {
                self.finished = true
            }
        }
    }
}

private struct AnswerRenderer: View {
    let text: String
    let fontSize: CGFloat
    let primary: Color
    let secondary: Color
    let isPreparing: Bool
    var reader: AnswerReadAloud? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { section, block in
                switch block {
                case .text(let value):
                    MarkdownTextView(
                        markdown: value,
                        fontSize: fontSize,
                        color: isPreparing ? secondary : primary,
                        reader: reader,
                        section: section
                    )
                case .code(let value, let language):
                    CodeBlockView(code: value.trimmingCharacters(in: .whitespacesAndNewlines), language: language)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: isPreparing ? "" : text, initial: true) { _, value in
            reader?.update(value)
        }
        .onDisappear {
            reader?.stop()
            reader?.update("")
        }
    }

    private var blocks: [AnswerBlock] {
        AnswerBlock.parse(text)
    }
}

private struct ReadAloudToolbar: View {
    let reader: AnswerReadAloud
    let color: Color

    var body: some View {
        if !reader.cues.isEmpty {
            HStack(spacing: 12) {
                Button { reader.start() } label: {
                    icon("ReadAloud")
                }
                .accessibilityLabel(L.t("Read from the beginning"))
                Button(L.t(reader.slow ? "Slow speed" : "Normal speed")) { reader.changeSpeed() }
                Button { reader.togglePlayback() } label: {
                    icon(reader.isSpeaking ? "ReadAloudPause" : "ReadAloudPlay")
                }
                .accessibilityLabel(L.t(reader.isSpeaking ? "Pause reading" : "Start or resume reading"))
                if reader.voiceUnavailable {
                    Text(L.t("English voice unavailable"))
                }
                Spacer(minLength: 0)
            }
            .buttonStyle(.borderless)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(color)
            #if os(macOS)
            .onHover { hovering in
                if hovering { NSCursor.arrow.set() }
            }
            #endif
            .padding(.horizontal, 20)
            .padding(.vertical, 3)
        }
    }

    private func icon(_ name: String) -> some View {
        Image(name).resizable().scaledToFit().frame(width: 22, height: 22)
    }
}

struct MarkdownTextView: View {
    let markdown: String
    let fontSize: CGFloat
    let color: Color
    var reader: AnswerReadAloud? = nil
    var section = 0

    var body: some View {
        VStack(alignment: .leading, spacing: fontSize * 0.52) {
            ForEach(Array(MarkdownDisplayBlock.parse(markdown).enumerated()), id: \.offset) { index, block in
                switch block {
                case .heading(let level, let value):
                    markdownText(value, at: index, size: headingSize(level), weight: .bold, spacing: fontSize * 0.2)
                        .font(.system(size: headingSize(level), weight: .bold))
                        .lineSpacing(fontSize * 0.2)
                case .paragraph(let value):
                    markdownText(value, at: index, spacing: fontSize * 0.38)
                        .font(.system(size: fontSize, weight: .semibold))
                        .lineSpacing(fontSize * 0.38)
                case .listItem(let marker, let value):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker)
                            .font(.system(size: fontSize, weight: .bold))
                            .foregroundStyle(color.opacity(0.82))
                            .frame(minWidth: fontSize, alignment: .trailing)
                        markdownText(value, at: index, spacing: fontSize * 0.32)
                            .font(.system(size: fontSize, weight: .semibold))
                            .lineSpacing(fontSize * 0.32)
                    }
                case .quote(let value):
                    HStack(alignment: .top, spacing: 9) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(color.opacity(0.45))
                            .frame(width: 3)
                        markdownText(value, at: index, weight: .medium, italic: true)
                            .font(.system(size: fontSize, weight: .medium))
                            .italic()
                            .foregroundStyle(color.opacity(0.82))
                    }
                case .divider:
                    Divider()
                        .overlay(color.opacity(0.22))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func markdownText(_ source: String, at index: Int, size: CGFloat? = nil,
                              weight: Font.Weight = .semibold, spacing: CGFloat = 0, italic: Bool = false) -> some View {
        let attributed = AnswerSpeechCue.inlineMarkdown(source)
        #if os(macOS)
        if let reader {
            ReadAloudParagraph(markdown: attributed, color: NSColor(color), size: size ?? fontSize,
                               weight: weight == .bold ? .bold : weight == .medium ? .medium : .semibold,
                               spacing: spacing, italic: italic,
                               highlights: reader.highlight(section: section, block: index),
                               following: reader.following(section: section, block: index)) { character in
                reader.seek(section: section, block: index, character: character)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(attributed).foregroundColor(color).italic(italic)
        }
        #else
        Text(attributed).foregroundColor(color).italic(italic)
        #endif
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return fontSize * 1.42
        case 2: return fontSize * 1.28
        case 3: return fontSize * 1.16
        default: return fontSize * 1.06
        }
    }
}

#if os(macOS)
private struct ReadAloudParagraph: NSViewRepresentable {
    let markdown: AttributedString
    let color: NSColor
    let size: CGFloat
    let weight: NSFont.Weight
    let spacing: CGFloat
    let italic: Bool
    let highlights: [NSRange]
    let following: NSRange?
    let seek: (Int) -> Bool

    func makeNSView(context: Context) -> ReadAloudTextView {
        let view = ReadAloudTextView()
        view.drawsBackground = false
        view.isEditable = false
        view.isSelectable = true
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        return view
    }

    func updateNSView(_ view: ReadAloudTextView, context: Context) {
        view.seek = seek
        let base = NSMutableAttributedString(attributedString: NSAttributedString(markdown))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = spacing
        let whole = NSRange(location: 0, length: base.length)
        base.addAttributes([.font: NSFont.systemFont(ofSize: size, weight: weight),
                            .foregroundColor: color, .paragraphStyle: paragraph], range: whole)
        let plain = String(markdown.characters)
        for run in markdown.runs {
            guard let start = String.Index(run.range.lowerBound, within: plain),
                  let end = String.Index(run.range.upperBound, within: plain) else { continue }
            let range = NSRange(start..<end, in: plain)
            let intent = run.inlinePresentationIntent ?? []
            let runWeight: NSFont.Weight = intent.contains(.stronglyEmphasized) ? .bold : weight
            var font = intent.contains(.code)
                ? NSFont.monospacedSystemFont(ofSize: size, weight: runWeight)
                : NSFont.systemFont(ofSize: size, weight: runWeight)
            if italic || intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            base.addAttribute(.font, value: font, range: range)
        }
        if view.baseText != base {
            view.baseText = base
            view.textStorage?.setAttributedString(base)
            view.invalidateIntrinsicContentSize()
        }
        guard let layout = view.layoutManager else { return }
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
        for range in highlights where NSMaxRange(range) <= whole.length {
            layout.addTemporaryAttribute(.foregroundColor, value: NSColor.systemYellow, forCharacterRange: range)
        }
        if view.following != following {
            view.following = following
            if let following, NSMaxRange(following) <= whole.length, let container = view.textContainer {
                layout.ensureLayout(for: container)
                let glyphs = layout.glyphRange(forCharacterRange: following, actualCharacterRange: nil)
                let bounds = layout.boundingRect(forGlyphRange: glyphs, in: container)
                view.scrollToVisible(bounds.insetBy(dx: 0, dy: -12))
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: ReadAloudTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, let container = view.textContainer,
              let layout = view.layoutManager else { return nil }
        container.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: max(size, ceil(layout.usedRect(for: container).height)))
    }
}

private final class ReadAloudTextView: NSTextView {
    var seek: ((Int) -> Bool)?
    var baseText: NSAttributedString?
    var following: NSRange?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let layout = layoutManager, let container = textContainer {
            let point = convert(event.locationInWindow, from: nil)
            let character = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
            if character < (string as NSString).length, seek?(character) == true { return }
        }
        super.mouseDown(with: event)
    }
}
#endif

private enum MarkdownDisplayBlock {
    case heading(Int, String)
    case paragraph(String)
    case listItem(String, String)
    case quote(String)
    case divider

    var prose: String? {
        switch self {
        case .heading(_, let value), .listItem(_, let value), .paragraph(let value), .quote(let value): value
        case .divider: nil
        }
    }

    static func parse(_ markdown: String) -> [MarkdownDisplayBlock] {
        var result: [MarkdownDisplayBlock] = []
        var paragraphLines: [String] = []

        func flushParagraph() {
            guard !paragraphLines.isEmpty else { return }
            result.append(.paragraph(paragraphLines.joined(separator: "\n")))
            paragraphLines.removeAll(keepingCapacity: true)
        }

        for rawLine in markdown.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else {
                flushParagraph()
                continue
            }

            let headingMarks = trimmed.prefix { $0 == "#" }
            if (1...6).contains(headingMarks.count),
               trimmed.dropFirst(headingMarks.count).first == " " {
                flushParagraph()
                let value = trimmed.dropFirst(headingMarks.count + 1).trimmingCharacters(in: .whitespaces)
                result.append(.heading(headingMarks.count, value))
                continue
            }

            if ["---", "***", "___"].contains(trimmed) {
                flushParagraph()
                result.append(.divider)
                continue
            }

            if trimmed.hasPrefix("> ") {
                flushParagraph()
                result.append(.quote(String(trimmed.dropFirst(2))))
                continue
            }

            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                flushParagraph()
                result.append(.listItem("•", String(trimmed.dropFirst(2))))
                continue
            }

            let pieces = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            if pieces.count == 2,
               pieces[0].hasSuffix("."),
               pieces[0].dropLast().allSatisfy(\.isNumber) {
                flushParagraph()
                result.append(.listItem(String(pieces[0]), String(pieces[1])))
                continue
            }

            paragraphLines.append(trimmed)
        }

        flushParagraph()
        return result.isEmpty ? [.paragraph(markdown)] : result
    }
}

private struct ScreenshotLoadingIndicator: View {
    @State private var rotation = 0.0

    var body: some View {
        Image("ScreenshotLoading")
            .resizable()
            .interpolation(.high)
            .frame(width: 22, height: 19)
            .rotationEffect(.degrees(rotation))
            .onAppear {
                rotation = 0
                withAnimation(.linear(duration: 0.85).repeatForever(autoreverses: false)) {
                    rotation = 360
                }
            }
    }
}

struct WaveformView: View {
    let level: Double
    let active: Bool
    let tint: Color

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<28, id: \.self) { index in
                let profile = 0.35 + abs(sin(Double(index) * 0.78)) * 0.65
                let height: CGFloat = active ? CGFloat(5 + (level * 21 * profile)) : 7
                Capsule()
                    .fill(active ? tint : Color(hex: "#777777"))
                    .frame(width: 2, height: height)
                    .animation(.easeOut(duration: 0.10), value: level)
            }
        }
    }
}

private struct ContinueCapturePlusIcon: View {
    var body: some View {
        ContinueCapturePlusShape()
            .fill(Color(hex: "#F4EA2A"))
    }
}

private struct ContinueCapturePlusShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 10
        let sy = rect.height / 10
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }

        var path = Path()
        path.move(to: point(9.4711, 4.47222))
        path.addLine(to: point(5.52444, 4.47222))
        path.addLine(to: point(5.52444, 0.526668))
        path.addCurve(to: point(4.4711, 0.526668), control1: point(5.52444, 0.236554), control2: point(5.289, 0))
        path.addLine(to: point(4.4711, 4.47333))
        path.addLine(to: point(0.526668, 4.47333))
        path.addCurve(to: point(0.526668, 5.52667), control1: point(0.235438, 4.47333), control2: point(0, 4.70877))
        path.addLine(to: point(4.47333, 5.52667))
        path.addLine(to: point(4.47333, 9.47333))
        path.addCurve(to: point(5.52667, 9.47333), control1: point(4.47333, 9.76345), control2: point(4.70877, 10))
        path.addLine(to: point(5.52667, 5.52667))
        path.addLine(to: point(9.47333, 5.52667))
        path.addCurve(to: point(9.4711, 4.47222), control1: point(9.76456, 5.52667), control2: point(10, 5.29123))
        path.closeSubpath()
        return path
    }
}

private struct DeleteCaptureIcon: View {
    var body: some View {
        ZStack {
            DeleteCaptureBodyShape()
                .fill(.white, style: FillStyle(eoFill: true))
            DeleteCaptureDetailShape()
                .fill(.white, style: FillStyle(eoFill: true))
        }
    }
}

private struct DeleteCaptureBodyShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 7.5
        let sy = rect.height / 10
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }
        var path = Path()
        path.move(to: point(6.875, 10))
        path.addLine(to: point(0.625, 10))
        path.addLine(to: point(0.625, 2.8125))
        path.addLine(to: point(1.25, 2.8125))
        path.addLine(to: point(1.25, 9.375))
        path.addLine(to: point(6.25, 9.375))
        path.addLine(to: point(6.25, 2.8125))
        path.addLine(to: point(6.875, 2.8125))
        path.closeSubpath()
        path.addRect(CGRect(x: rect.minX, y: rect.minY + 1.5625 * sy, width: rect.width, height: 0.625 * sy))
        return path
    }
}

private struct DeleteCaptureDetailShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 7.5
        let sy = rect.height / 10
        var path = Path()
        path.addRect(CGRect(x: rect.minX + 2.1875 * sx, y: rect.minY, width: 3.125 * sx, height: 2.1875 * sy))
        path.addRect(CGRect(x: rect.minX + 2.8125 * sx, y: rect.minY + 0.625 * sy, width: 1.875 * sx, height: 0.9375 * sy))
        path.addRect(CGRect(x: rect.minX + 2.5 * sx, y: rect.minY + 3.75 * sy, width: 0.625 * sx, height: 4.375 * sy))
        path.addRect(CGRect(x: rect.minX + 4.375 * sx, y: rect.minY + 3.75 * sy, width: 0.625 * sx, height: 4.375 * sy))
        return path
    }
}

/// The prompter body. At `dockProgress == 1` it is the notch island: flush with
/// the screen top, concave "ears" flaring into the menu bar and rounded bottom
/// corners. At `dockProgress == 0` it is a floating card with all four corners
/// rounded. In between, the ears retract first and the top corners then round
/// off, so the outline never self-intersects while it morphs.
struct TextreamDynamicIslandShape: Shape {
    var topInset: CGFloat = 16
    var bottomRadius: CGFloat = 18
    var dockProgress: CGFloat = 1

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get { AnimatablePair(AnimatablePair(topInset, bottomRadius), dockProgress) }
        set {
            topInset = newValue.first.first
            bottomRadius = newValue.first.second
            dockProgress = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let width = rect.width
        let height = rect.height
        let inset = min(topInset, width / 2)
        let progress = min(max(dockProgress, 0), 1)
        let bodyWidth = max(0, width - inset * 2)
        let maxRadius = max(0, min(bodyWidth / 2, height / 2))
        let bottom = min(bottomRadius, maxRadius)
        // Ear size (concave, outward) and top corner radius (convex, inward);
        // at most one of them is non-zero at any time.
        let ear = min(inset, height / 2) * max(0, progress * 2 - 1)
        let top = min(bottomRadius, maxRadius) * max(0, 1 - progress * 2)

        var path = Path()
        path.move(to: CGPoint(x: inset + top - ear, y: 0))
        path.addLine(to: CGPoint(x: width - inset - top + ear, y: 0))
        path.addQuadCurve(
            to: CGPoint(x: width - inset, y: top + ear),
            control: CGPoint(x: width - inset, y: 0)
        )
        path.addLine(to: CGPoint(x: width - inset, y: height - bottom))
        path.addQuadCurve(
            to: CGPoint(x: width - inset - bottom, y: height),
            control: CGPoint(x: width - inset, y: height)
        )
        path.addLine(to: CGPoint(x: inset + bottom, y: height))
        path.addQuadCurve(
            to: CGPoint(x: inset, y: height - bottom),
            control: CGPoint(x: inset, y: height)
        )
        path.addLine(to: CGPoint(x: inset, y: top + ear))
        path.addQuadCurve(
            to: CGPoint(x: inset + top - ear, y: 0),
            control: CGPoint(x: inset, y: 0)
        )
        path.closeSubpath()
        return path
    }
}

private enum AnswerBlock {
    case text(String)
    case code(String, String)

    static func parse(_ text: String) -> [AnswerBlock] {
        var blocks: [AnswerBlock] = []
        var lines: [String] = []
        var fence: String?
        var language = "code"

        func flush() {
            let value = lines.joined(separator: "\n")
            lines.removeAll(keepingCapacity: true)
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            blocks.append(fence == nil ? .text(value) : .code(value, language))
        }

        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for line in normalized.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let marker = trimmed.first, marker == "`" || marker == "~" else {
                lines.append(line)
                continue
            }
            let opening = String(trimmed.prefix { $0 == marker })
            let info = trimmed.dropFirst(opening.count).trimmingCharacters(in: .whitespaces)
            if let current = fence {
                if current.first == marker, opening.count >= current.count, info.isEmpty {
                    flush()
                    fence = nil
                } else {
                    lines.append(line)
                }
            } else if opening.count >= 3 {
                flush()
                fence = opening
                language = info.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? "code"
            } else {
                lines.append(line)
            }
        }
        flush()
        return blocks
    }
}

private struct FlexibleTagLayout: Layout {
    var spacing: CGFloat = 6
    var rowSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 0
        var lineWidth: CGFloat = 0
        var lineHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var widestLine: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if lineWidth > 0 && lineWidth + spacing + size.width > maxWidth {
                widestLine = max(widestLine, lineWidth)
                totalHeight += lineHeight + rowSpacing
                lineWidth = size.width
                lineHeight = size.height
            } else {
                lineWidth += lineWidth == 0 ? size.width : spacing + size.width
                lineHeight = max(lineHeight, size.height)
            }
        }

        widestLine = max(widestLine, lineWidth)
        totalHeight += lineHeight
        return CGSize(width: maxWidth == 0 ? widestLine : maxWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + rowSpacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
