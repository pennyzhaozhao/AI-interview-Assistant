import SwiftUI
import SwiftData

enum PrompterAudioPolicy {
    case standard
    case microphoneAndMuted
    case allModesMutedDefault
}

enum PrompterDisplayStyle { case standard, hiddenCompanion, floatingAnswer }

struct ReceiverContainerView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var knowledgeBases: [KnowledgeBase]
    @State private var coordinator: ReceiverCoordinator
    @State private var showKB = false
    @State private var showHistory = false
    let session: InterviewSession
    let host: String
    var initialMode: DirectorMode = .ai
    var audioPolicy: PrompterAudioPolicy = .standard
    var displayStyle: PrompterDisplayStyle = .standard
    var floatingTextOpacity: Double = 0.34
    var floatingHideSeconds: Double = 5
    var floatingTextFontSize: Double = 22
    var closeWindow: (() -> Void)?

    init(
        session: InterviewSession,
        host: String,
        initialMode: DirectorMode = .ai,
        audioPolicy: PrompterAudioPolicy = .standard,
        displayStyle: PrompterDisplayStyle = .standard,
        floatingTextOpacity: Double = 0.34,
        floatingHideSeconds: Double = 5,
        floatingTextFontSize: Double = 22,
        directorServer: TCPLineServer? = nil,
        closeWindow: (() -> Void)? = nil
    ) {
        self.session = session
        self.host = host
        self.initialMode = initialMode
        self.audioPolicy = audioPolicy
        self.displayStyle = displayStyle
        self.floatingTextOpacity = floatingTextOpacity
        self.floatingHideSeconds = floatingHideSeconds
        self.floatingTextFontSize = floatingTextFontSize
        self.closeWindow = closeWindow
        _coordinator = State(initialValue: ReceiverCoordinator(directorServer: directorServer))
    }

    var body: some View {
        ZStack {
            PrompterOverlayView(
                coordinator: coordinator,
                audioPolicy: audioPolicy,
                onClose: close,
                onKB: { showKB = true },
                onHistory: { showHistory = true }
            )
            .opacity(displayStyle == .standard ? 1 : 0.001)
            .allowsHitTesting(displayStyle == .standard)
            if displayStyle == .floatingAnswer {
                FloatingAnswerView(coordinator: coordinator, initialOpacity: floatingTextOpacity, hideAfterSeconds: floatingHideSeconds, fontSize: floatingTextFontSize, onClose: close)
            }
        }
            .onAppear {
                coordinator.start(session: session, knowledgeBases: knowledgeBases, modelContext: modelContext, host: host, initialMode: initialMode)
                JomiCenter.shared.beginInterviewWindow()   // Jomi hides while an interview runs
            }
            .onDisappear {
                coordinator.stop()
                JomiCenter.shared.endInterviewWindow()
            }
            .sheet(isPresented: $showKB) {
                KnowledgeBaseManagerView(
                    activeIDs: Binding(get: { Set(session.activeKBIds) }, set: { session.activeKBIds = Array($0) }),
                    showsDismissButton: true
                )
            }
            .sheet(isPresented: $showHistory) {
                ZStack(alignment: .topTrailing) {
                    HistoryView()
                    Button(L.t("Done")) {
                        showHistory = false
                    }
                    .font(.appCaptionMedium)
                    .buttonStyle(AppButtonStyle())
                    .padding(20)
                }
            }
    }

    private func close() {
        coordinator.stop()
        closeWindow?()
        dismiss()
    }
}
