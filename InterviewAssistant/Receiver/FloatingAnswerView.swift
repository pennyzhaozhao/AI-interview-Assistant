import SwiftUI
#if os(macOS)
import AppKit
#endif

struct FloatingAnswerView: View {
    @Bindable var coordinator: ReceiverCoordinator
    let initialOpacity: Double
    let onClose: () -> Void
    @State private var opacity: Double
    @State private var isVisible = true
    @State private var isDragging = false
    @State private var hideTask: Task<Void, Never>?

    init(coordinator: ReceiverCoordinator, initialOpacity: Double, onClose: @escaping () -> Void) {
        self.coordinator = coordinator
        self.initialOpacity = initialOpacity
        self.onClose = onClose
        _opacity = State(initialValue: initialOpacity)
    }

    var body: some View {
        ScrollView {
            Text(coordinator.aiText.isEmpty ? "A" : coordinator.aiText)
                .font(.system(size: coordinator.fontSize, weight: .medium))
                .foregroundStyle(Color.white.opacity(isVisible ? opacity : 0))
                .blendMode(.difference)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
        }
        .background(Color.clear)
        .contentShape(Rectangle())
        #if os(macOS)
        .overlay {
            NativeWindowDragSurface(
                onDragBegan: {
                    isDragging = true
                    reveal(autoHide: false)
                },
                onDragEnded: {
                    isDragging = false
                    reveal(autoHide: true)
                }
            )
        }
        #endif
        .onAppear { reveal(autoHide: true) }
        .onDisappear { hideTask?.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: PrompterHotkey.floatingTextLighter.notification)) { _ in handleVisibilityShortcut(delta: 0.08) }
        .onReceive(NotificationCenter.default.publisher(for: PrompterHotkey.floatingTextDarker.notification)) { _ in handleVisibilityShortcut(delta: -0.08) }
        .onChange(of: coordinator.aiText) { _, _ in reveal(autoHide: !isDragging) }
    }

    private func handleVisibilityShortcut(delta: Double) {
        // The first press while hidden is a wake-up gesture only. A subsequent
        // press changes visibility, preventing an accidental double action.
        guard isVisible else {
            reveal(autoHide: true)
            return
        }
        opacity = min(0.82, max(0.12, opacity + delta))
        reveal(autoHide: !isDragging)
    }

    private func reveal(autoHide: Bool) {
        hideTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) { isVisible = true }
        guard autoHide, !isDragging else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.3)) { isVisible = false }
        }
    }

}

