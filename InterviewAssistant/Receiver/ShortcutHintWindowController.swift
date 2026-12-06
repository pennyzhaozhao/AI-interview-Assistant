#if os(macOS)
import AppKit
import SwiftUI

@MainActor
final class ShortcutHintWindowController: NSWindowController {
    private let normalSize = NSSize(width: 360, height: 350)
    private let collapsedSize = NSSize(width: 360, height: 52)

    init() {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let origin = NSPoint(x: screen.maxX - normalSize.width - 22, y: screen.minY + 24)
        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: normalSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false
        panel.alphaValue = 0.78
        panel.sharingType = .none

        var controller: ShortcutHintWindowController!
        let root = ShortcutHintView { mode in controller.resize(mode) }
        panel.contentView = NSHostingView(rootView: root)
        super.init(window: panel)
        controller = self
    }

    required init?(coder: NSCoder) { nil }

    func show() { showWindow(nil); window?.orderFrontRegardless() }

    private func resize(_ mode: ShortcutHintView.SizeMode) {
        guard let window else { return }
        let size = switch mode {
        case .collapsed: collapsedSize
        case .normal: normalSize
        }
        var frame = window.frame
        frame.origin.y += frame.height - size.height
        frame.size = size
        window.setFrame(frame, display: true, animate: true)
    }
}

private struct ShortcutHintView: View {
    enum SizeMode { case collapsed, normal }
    let onResize: (SizeMode) -> Void
    @State private var mode: SizeMode = .normal

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "keyboard")
                    .foregroundStyle(Color.appPrimary)
                Text(L.t("Interview Shortcuts"))
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                windowButton("minus") {
                    mode = mode == .collapsed ? .normal : .collapsed
                    onResize(mode)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 52)
            .background(NativeWindowDragSurface())

            if mode != .collapsed {
                Divider().opacity(0.45)
                ScrollView {
                    VStack(spacing: 7) {
                        ForEach(PrompterHotkey.allCases) { hotkey in
                            HStack(spacing: 9) {
                                Image(systemName: hotkey.icon)
                                    .frame(width: 18)
                                    .foregroundStyle(Color.appPrimary)
                                Text(hotkey.title)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Text(HotkeyManager.displayString(hotkey.currentKey))
                                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                                    .foregroundStyle(Color.appMuted)
                            }
                            .padding(.horizontal, 14)
                            .frame(height: 27)
                        }
                    }
                    .padding(.vertical, 10)
                }
            }
        }
        .foregroundStyle(Color.appText)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.16)))
    }

    private func windowButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
                .frame(width: 24, height: 24)
                .background(Color.white.opacity(0.09))
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

/// Native AppKit drag handling is used because SwiftUI gestures inside a non-activating
/// panel can be swallowed by ScrollView/text hit testing.
struct NativeWindowDragSurface: NSViewRepresentable {
    var onDragBegan: () -> Void = {}
    var onDragEnded: () -> Void = {}

    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        view.onDragBegan = onDragBegan
        view.onDragEnded = onDragEnded
        return view
    }
    func updateNSView(_ nsView: DragView, context: Context) {
        nsView.onDragBegan = onDragBegan
        nsView.onDragEnded = onDragEnded
    }

    final class DragView: NSView {
        private var startMouse: NSPoint?
        private var startOrigin: NSPoint?
        var onDragBegan: () -> Void = {}
        var onDragEnded: () -> Void = {}

        override func mouseDown(with event: NSEvent) {
            startMouse = NSEvent.mouseLocation
            startOrigin = window?.frame.origin
            onDragBegan()
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let startMouse, let startOrigin else { return }
            let mouse = NSEvent.mouseLocation
            let origin = NSPoint(x: startOrigin.x + mouse.x - startMouse.x, y: startOrigin.y + mouse.y - startMouse.y)
            if let panel = window as? PrompterPanel { panel.moveFloating(to: origin) }
            else { window.setFrameOrigin(origin) }
        }

        override func mouseUp(with event: NSEvent) {
            startMouse = nil
            startOrigin = nil
            onDragEnded()
        }
    }
}
#endif
