#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics
import ScreenCaptureKit
import Security

/// One input event sent by the remote-control web page.
///
/// Every field except `type` is optional on the wire. The page only sends the fields an event
/// needs (a key press has no coordinates, a mouse move has no modifiers), so the decoder must not
/// require them. The previous synthesized `Decodable` conformance required every non-optional
/// property, which made almost every request fail to decode and get silently dropped.
struct RemoteInputCommand: Codable, Equatable {
    var type: String?
    var x: Double?
    var y: Double?
    var button: String?
    /// Scroll deltas in CSS pixels; positive `dy` scrolls the content down (browser convention).
    var dx: Double?
    var dy: Double?
    /// Legacy wheel delta (Windows convention, ±120 per notch, positive = up).
    var delta: Int?
    /// `KeyboardEvent.code`, the physical key. Preferred over `key`.
    var code: String?
    /// `KeyboardEvent.key` or a legacy key name.
    var key: String?
    var text: String?
    var index: Int?
    var ctrl: Bool?
    var alt: Bool?
    var shift: Bool?
    var meta: Bool?

    // Declared explicitly: the synthesized CodingKeys is not visible to the custom decoder helpers.
    enum CodingKeys: String, CodingKey {
        case type, x, y, button, dx, dy, delta, code, key, text, index, ctrl, alt, shift, meta
    }

    init(type: String? = nil) { self.type = type }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        x = Self.lenientDouble(c, .x)
        y = Self.lenientDouble(c, .y)
        button = try? c.decodeIfPresent(String.self, forKey: .button)
        dx = Self.lenientDouble(c, .dx)
        dy = Self.lenientDouble(c, .dy)
        delta = Self.lenientDouble(c, .delta).map { Int($0) }
        code = try? c.decodeIfPresent(String.self, forKey: .code)
        key = try? c.decodeIfPresent(String.self, forKey: .key)
        text = try? c.decodeIfPresent(String.self, forKey: .text)
        index = Self.lenientDouble(c, .index).map { Int($0) }
        ctrl = try? c.decodeIfPresent(Bool.self, forKey: .ctrl)
        alt = try? c.decodeIfPresent(Bool.self, forKey: .alt)
        shift = try? c.decodeIfPresent(Bool.self, forKey: .shift)
        meta = try? c.decodeIfPresent(Bool.self, forKey: .meta)
    }

    private static func lenientDouble(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
        if let value = try? c.decodeIfPresent(Double.self, forKey: key) { return value }
        if let value = try? c.decodeIfPresent(Int.self, forKey: key) { return Double(value) }
        return nil
    }

    var normalizedType: String { (type ?? "").lowercased() }

    var modifierFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if ctrl == true { flags.insert(.maskControl) }
        if alt == true { flags.insert(.maskAlternate) }
        if shift == true { flags.insert(.maskShift) }
        if meta == true { flags.insert(.maskCommand) }
        return flags
    }

    /// Decodes either a single command object or a batch `{"events":[...]}` / `[...]`.
    static func decodeBatch(from data: Data) throws -> [RemoteInputCommand] {
        let decoder = JSONDecoder()
        if let batch = try? decoder.decode(Batch.self, from: data) { return batch.events }
        if let list = try? decoder.decode([RemoteInputCommand].self, from: data) { return list }
        return [try decoder.decode(RemoteInputCommand.self, from: data)]
    }

    private struct Batch: Decodable { var events: [RemoteInputCommand] }
}

/// Machine-readable failures returned by `/remote/input`. The web page shows a message per code.
enum RemoteInputError: String, Error {
    case accessibilityPermissionMissing = "accessibility_permission_missing"
    case remoteControlDisabled = "remote_control_disabled"
    case invalidCommand = "invalid_command"
    case inputInjectionFailed = "input_injection_failed"
    case unauthorized = "unauthorized"

    var httpStatus: Int {
        switch self {
        case .accessibilityPermissionMissing: 403
        case .remoteControlDisabled: 409
        case .invalidCommand: 400
        case .inputInjectionFailed: 500
        case .unauthorized: 401
        }
    }
}

enum RemoteDesktopError: Error, LocalizedError {
    case notEnabled
    case noDisplay
    case encodingFailed
    case screenRecordingPermissionMissing

    var code: String {
        switch self {
        case .notEnabled: "remote_control_disabled"
        case .noDisplay: "no_display"
        case .encodingFailed: "encoding_failed"
        case .screenRecordingPermissionMissing: "screen_recording_permission_missing"
        }
    }

    var errorDescription: String? { code }
}

/// Browser key identifiers → macOS virtual key codes. Kept outside the main-actor service so the
/// static tables have no actor isolation.
enum RemoteKeyMap {
    /// (modifier flag, key code) for ⌘, ⇧, ⌥, ⌃ — pressed in this order before a shortcut key.
    static var modifierKeys: [(flag: CGEventFlags, keyCode: CGKeyCode)] {
        [(.maskCommand, 55), (.maskShift, 56), (.maskAlternate, 58), (.maskControl, 59)]
    }

    /// ANSI virtual key codes by `KeyboardEvent.code` (physical key, layout independent).
    static let codeMap: [String: CGKeyCode] = {
        var map: [String: CGKeyCode] = [
            "KeyA": 0, "KeyS": 1, "KeyD": 2, "KeyF": 3, "KeyH": 4, "KeyG": 5, "KeyZ": 6, "KeyX": 7,
            "KeyC": 8, "KeyV": 9, "IntlBackslash": 10, "KeyB": 11, "KeyQ": 12, "KeyW": 13, "KeyE": 14,
            "KeyR": 15, "KeyY": 16, "KeyT": 17, "Digit1": 18, "Digit2": 19, "Digit3": 20, "Digit4": 21,
            "Digit6": 22, "Digit5": 23, "Equal": 24, "Digit9": 25, "Digit7": 26, "Minus": 27,
            "Digit8": 28, "Digit0": 29, "BracketRight": 30, "KeyO": 31, "KeyU": 32, "BracketLeft": 33,
            "KeyI": 34, "KeyP": 35, "Enter": 36, "KeyL": 37, "KeyJ": 38, "Quote": 39, "KeyK": 40,
            "Semicolon": 41, "Backslash": 42, "Comma": 43, "Slash": 44, "KeyN": 45, "KeyM": 46,
            "Period": 47, "Tab": 48, "Space": 49, "Backquote": 50, "Backspace": 51, "Escape": 53,
            "CapsLock": 57, "NumpadDecimal": 65, "NumpadMultiply": 67, "NumpadAdd": 69, "NumLock": 71,
            "NumpadDivide": 75, "NumpadEnter": 76, "NumpadSubtract": 78, "NumpadEqual": 81,
            "Numpad0": 82, "Numpad1": 83, "Numpad2": 84, "Numpad3": 85, "Numpad4": 86, "Numpad5": 87,
            "Numpad6": 88, "Numpad7": 89, "Numpad8": 91, "Numpad9": 92,
            "F1": 122, "F2": 120, "F3": 99, "F4": 118, "F5": 96, "F6": 97, "F7": 98, "F8": 100,
            "F9": 101, "F10": 109, "F11": 103, "F12": 111, "F13": 105, "F14": 107, "F15": 113,
            "F16": 106, "F17": 64, "F18": 79, "F19": 80, "F20": 90,
            "Insert": 114, "Help": 114, "Home": 115, "PageUp": 116, "Delete": 117, "End": 119,
            "PageDown": 121, "ArrowLeft": 123, "ArrowRight": 124, "ArrowDown": 125, "ArrowUp": 126,
            "ContextMenu": 110
        ]
        map["NumpadComma"] = 95
        return map
    }()

    /// Legacy names (`KeyboardEvent.key` values and single characters on a US layout).
    static let keyNameMap: [String: CGKeyCode] = {
        var map: [String: CGKeyCode] = [
            "enter": 36, "return": 36, "tab": 48, "space": 49, " ": 49, "backspace": 51, "escape": 53,
            "esc": 53, "delete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
            "arrowleft": 123, "arrowright": 124, "arrowdown": 125, "arrowup": 126,
            "=": 24, "-": 27, "]": 30, "[": 33, "'": 39, ";": 41, "\\": 42, ",": 43, "/": 44,
            ".": 47, "`": 50
        ]
        for (code, value) in codeMap {
            if code.hasPrefix("Key") { map[code.dropFirst(3).lowercased()] = value }
            if code.hasPrefix("Digit") { map[String(code.dropFirst(5))] = value }
            if code.hasPrefix("F"), Int(code.dropFirst()) != nil { map[code.lowercased()] = value }
        }
        return map
    }()

    static func keyCode(code: String?, key: String?) -> CGKeyCode? {
        if let code, let value = codeMap[code] { return value }
        if let key, let value = keyNameMap[key.lowercased()] { return value }
        return nil
    }

}

/// Shares one display of this Mac to the LAN web page and injects the page's mouse and keyboard
/// events with CGEvent. Requires Screen Recording (to capture) and Accessibility (to post events).
/// The app is not sandboxed (see InterviewAssistant.entitlements), which CGEvent posting needs;
/// the Hardened Runtime does not restrict it.
@MainActor
final class MacRemoteDesktopService {
    private(set) var isEnabled = false
    private(set) var shareAudio = false
    private(set) var selectedDisplayID: CGDirectDisplayID = CGMainDisplayID()

    private let eventSource = CGEventSource(stateID: .hidSystemState)
    private var pressedButtons: Set<String> = []
    private var lastPoint: CGPoint?
    private var lastDown: (time: TimeInterval, point: CGPoint, button: String, count: Int)?

    // MARK: Permissions

    /// Accessibility ("辅助功能") permission, needed to post mouse and keyboard events.
    static var accessibilityGranted: Bool { AXIsProcessTrusted() }

    /// Screen Recording permission, needed to capture frames. macOS only refreshes this value for
    /// a running process in some versions, so a relaunch can be required after granting it.
    static var screenRecordingGranted: Bool { CGPreflightScreenCaptureAccess() }

    var canControlInput: Bool { Self.accessibilityGranted }

    /// The bundle macOS checks permissions for. An Xcode build runs from DerivedData, which is a
    /// different app to macOS than a copy in /Applications.
    static var appPath: String { Bundle.main.bundlePath }

    /// True for “Sign to Run Locally” (ad-hoc) builds. Their identity changes with every build, so
    /// an Accessibility permission granted to a previous build no longer applies.
    static let isAdHocSigned: Bool = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: UInt32(kSecCSSigningInformation)), &info) == errSecSuccess,
              let dictionary = info as? [String: Any] else { return false }
        // "teamid" is kSecCodeInfoTeamIdentifier; ad-hoc signatures have no team.
        return dictionary["teamid"] == nil
    }()

    static func requestAccessibilityPrompt() {
        // The literal value of kAXTrustedCheckOptionPrompt (the global is not concurrency-safe in Swift 6).
        let prompt = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(prompt)
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    static func openScreenRecordingSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    private static func open(_ value: String) {
        guard let url = URL(string: value) else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Lifecycle

    func enable(shareAudio: Bool) {
        self.shareAudio = shareAudio
        isEnabled = true
        selectedDisplayID = CGMainDisplayID()
        if !Self.screenRecordingGranted { CGRequestScreenCaptureAccess() }
        if !Self.accessibilityGranted { Self.requestAccessibilityPrompt() }
        NSLog("[RemoteDesktop] enabled accessibility=%@ screenRecording=%@",
              Self.accessibilityGranted ? "true" : "false",
              Self.screenRecordingGranted ? "true" : "false")
    }

    func disable() {
        releaseHeldInput()
        isEnabled = false
        shareAudio = false
        lastDown = nil
        lastPoint = nil
    }

    /// Releases any mouse button still held by the remote side (e.g. the page was closed mid-drag).
    func releaseHeldInput() {
        guard Self.accessibilityGranted else { pressedButtons.removeAll(); return }
        let point = lastPoint ?? currentCursorLocation()
        for button in pressedButtons {
            post(mouseType(button: button, down: false), at: point, button: button, flags: [], clickState: 1)
        }
        pressedButtons.removeAll()
    }

    // MARK: Displays

    struct DisplayInfo: Encodable {
        let index: Int
        let width: Int
        let height: Int
        let main: Bool
    }

    var displays: [DisplayInfo] {
        activeDisplayIDs().enumerated().map { index, id in
            let bounds = CGDisplayBounds(id)
            return DisplayInfo(index: index, width: Int(bounds.width), height: Int(bounds.height), main: id == CGMainDisplayID())
        }
    }

    var selectedDisplayIndex: Int {
        activeDisplayIDs().firstIndex(of: currentDisplayID()) ?? 0
    }

    private func activeDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [CGMainDisplayID()] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [CGMainDisplayID()] }
        let list = Array(ids.prefix(Int(count)))
        // Main display first so index 0 is always the menu-bar display.
        let main = CGMainDisplayID()
        return list.filter { $0 == main } + list.filter { $0 != main }
    }

    /// The selected display, falling back to the main display when it was unplugged.
    private func currentDisplayID() -> CGDirectDisplayID {
        activeDisplayIDs().contains(selectedDisplayID) ? selectedDisplayID : CGMainDisplayID()
    }

    // MARK: Capture

    func captureJPEG() async throws -> Data {
        guard isEnabled else { throw RemoteDesktopError.notEnabled }
        guard Self.screenRecordingGranted else { throw RemoteDesktopError.screenRecordingPermissionMissing }
        let displayID = currentDisplayID()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw RemoteDesktopError.noDisplay
        }
        // SCDisplay width/height are in points; the frame is normalized by the page, so the pixel
        // size only affects sharpness. Cap the long edge to keep the LAN stream responsive.
        let scale = min(1.5, 1920 / max(1, CGFloat(max(display.width, display.height))))
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(CGFloat(display.width) * scale))
        configuration.height = max(1, Int(CGFloat(display.height) * scale))
        configuration.showsCursor = true
        configuration.captureResolution = .best
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        let representation = NSBitmapImageRep(cgImage: image)
        guard let data = representation.representation(using: .jpeg, properties: [.compressionFactor: 0.62]) else {
            throw RemoteDesktopError.encodingFailed
        }
        return data
    }

    // MARK: Clipboard

    var clipboardChangeCount: Int { NSPasteboard.general.changeCount }

    func clipboardText() -> String {
        NSPasteboard.general.string(forType: .string) ?? ""
    }

    private func setClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Input

    /// Applies a batch in order. Returns the number of commands applied and the first error.
    func apply(_ commands: [RemoteInputCommand]) -> (processed: Int, error: RemoteInputError?) {
        guard isEnabled else { return (0, .remoteControlDisabled) }
        guard Self.accessibilityGranted else { return (0, .accessibilityPermissionMissing) }
        var processed = 0
        for command in commands {
            if let error = apply(command) {
                NSLog("[RemoteDesktop] input failed type=%@ error=%@", command.normalizedType, error.rawValue)
                return (processed, error)
            }
            processed += 1
        }
        return (processed, nil)
    }

    /// Applies one command; returns nil on success. Never silently drops an event.
    @discardableResult
    func apply(_ command: RemoteInputCommand) -> RemoteInputError? {
        guard isEnabled else { return .remoteControlDisabled }
        let type = command.normalizedType
        // Clipboard-only commands do not need Accessibility.
        if type == "clipboard" {
            guard let text = command.text else { return .invalidCommand }
            setClipboard(text)
            return nil
        }
        guard Self.accessibilityGranted else { return .accessibilityPermissionMissing }
        switch type {
        case "move":
            guard let point = point(for: command) else { return .invalidCommand }
            let dragging = ["left", "right", "middle"].first { pressedButtons.contains($0) }
            let eventType: CGEventType
            switch dragging {
            case "left": eventType = .leftMouseDragged
            case "right": eventType = .rightMouseDragged
            case "middle": eventType = .otherMouseDragged
            default: eventType = .mouseMoved
            }
            lastPoint = point
            return post(eventType, at: point, button: dragging ?? "left", flags: command.modifierFlags, clickState: 0)
        case "down":
            guard let point = point(for: command) else { return .invalidCommand }
            let button = normalizedButton(command.button)
            let clicks = clickCount(button: button, at: point)
            pressedButtons.insert(button)
            lastPoint = point
            return post(mouseType(button: button, down: true), at: point, button: button, flags: command.modifierFlags, clickState: clicks)
        case "up":
            let button = normalizedButton(command.button)
            guard let point = point(for: command) ?? lastPoint else { return .invalidCommand }
            pressedButtons.remove(button)
            lastPoint = point
            let clicks = lastDown?.button == button ? lastDown?.count ?? 1 : 1
            return post(mouseType(button: button, down: false), at: point, button: button, flags: command.modifierFlags, clickState: clicks)
        case "wheel":
            return postScroll(command)
        case "key":
            return postKey(command)
        case "text":
            guard let text = command.text, !text.isEmpty else { return .invalidCommand }
            return postText(text)
        case "paste":
            // Put the controller's clipboard on this Mac, then press ⌘V.
            if let text = command.text, !text.isEmpty { setClipboard(text) }
            var paste = RemoteInputCommand(type: "key")
            paste.code = "KeyV"
            paste.meta = true
            return postKey(paste)
        case "display":
            let ids = activeDisplayIDs()
            guard let index = command.index, ids.indices.contains(index) else { return .invalidCommand }
            releaseHeldInput()
            selectedDisplayID = ids[index]
            return nil
        case "release":
            releaseHeldInput()
            return nil
        default:
            return .invalidCommand
        }
    }

    /// Maps normalized (0…1) image coordinates to global display coordinates (points, top-left
    /// origin, the space CGEvent uses). Using points makes Retina scaling irrelevant, and the
    /// selected display's bounds place the point correctly in a multi-display layout.
    private func point(for command: RemoteInputCommand) -> CGPoint? {
        guard let x = command.x, let y = command.y, x.isFinite, y.isFinite else { return nil }
        let bounds = CGDisplayBounds(currentDisplayID())
        let nx = CGFloat(min(1, max(0, x)))
        let ny = CGFloat(min(1, max(0, y)))
        return CGPoint(
            x: bounds.minX + min(nx * bounds.width, bounds.width - 1),
            y: bounds.minY + min(ny * bounds.height, bounds.height - 1)
        )
    }

    private func currentCursorLocation() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    private func normalizedButton(_ value: String?) -> String {
        switch value?.lowercased() {
        case "right": "right"
        case "middle": "middle"
        default: "left"
        }
    }

    /// Double and triple clicks need an increasing click state on both down and up events.
    private func clickCount(button: String, at point: CGPoint) -> Int {
        let now = ProcessInfo.processInfo.systemUptime
        var count = 1
        if let last = lastDown, last.button == button,
           now - last.time <= NSEvent.doubleClickInterval,
           abs(last.point.x - point.x) <= 5, abs(last.point.y - point.y) <= 5 {
            count = min(last.count + 1, 3)
        }
        lastDown = (now, point, button, count)
        return count
    }

    private func mouseType(button: String, down: Bool) -> CGEventType {
        switch button {
        case "right": down ? .rightMouseDown : .rightMouseUp
        case "middle": down ? .otherMouseDown : .otherMouseUp
        default: down ? .leftMouseDown : .leftMouseUp
        }
    }

    @discardableResult
    private func post(_ type: CGEventType, at point: CGPoint, button: String, flags: CGEventFlags, clickState: Int) -> RemoteInputError? {
        let cgButton: CGMouseButton = button == "right" ? .right : button == "middle" ? .center : .left
        guard let event = CGEvent(mouseEventSource: eventSource, mouseType: type, mouseCursorPosition: point, mouseButton: cgButton) else {
            return .inputInjectionFailed
        }
        if clickState > 0 { event.setIntegerValueField(.mouseEventClickState, value: Int64(clickState)) }
        if button == "middle" { event.setIntegerValueField(.mouseEventButtonNumber, value: 2) }
        if !flags.isEmpty { event.flags = flags }
        event.post(tap: .cghidEventTap)
        return nil
    }

    private func postScroll(_ command: RemoteInputCommand) -> RemoteInputError? {
        // Browser: positive dy = content moves up (scroll down). CGEvent: positive = scroll up.
        var vertical = -(command.dy ?? 0)
        let horizontal = -(command.dx ?? 0)
        if command.dy == nil, command.dx == nil, let delta = command.delta {
            vertical = Double(delta) / 120 * 40
        }
        let clampedV = Int32(max(-2000, min(2000, vertical.rounded())))
        let clampedH = Int32(max(-2000, min(2000, horizontal.rounded())))
        guard clampedV != 0 || clampedH != 0 else { return nil }
        if let point = point(for: command) {
            lastPoint = point
            post(.mouseMoved, at: point, button: "left", flags: [], clickState: 0)
        }
        guard let event = CGEvent(scrollWheelEvent2Source: eventSource, units: .pixel, wheelCount: 2, wheel1: clampedV, wheel2: clampedH, wheel3: 0) else {
            return .inputInjectionFailed
        }
        if !command.modifierFlags.isEmpty { event.flags = command.modifierFlags }
        event.post(tap: .cghidEventTap)
        return nil
    }

    private func postKey(_ command: RemoteInputCommand) -> RemoteInputError? {
        guard let code = RemoteKeyMap.keyCode(code: command.code, key: command.key) else { return .invalidCommand }
        let flags = command.modifierFlags
        // Press the modifiers as real keys first: some apps read the modifier state instead of the
        // flags on the key event, and ⌘-shortcuts are then recognized reliably.
        var active: CGEventFlags = []
        var pressed: [(CGEventFlags, CGKeyCode)] = []
        for modifier in RemoteKeyMap.modifierKeys where flags.contains(modifier.flag) {
            active.insert(modifier.flag)
            guard let event = CGEvent(keyboardEventSource: eventSource, virtualKey: modifier.keyCode, keyDown: true) else {
                return .inputInjectionFailed
            }
            event.flags = active
            event.post(tap: .cghidEventTap)
            pressed.append((modifier.flag, modifier.keyCode))
        }
        var failure: RemoteInputError?
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: down) else {
                failure = .inputInjectionFailed
                break
            }
            event.flags = active.union(Self.implicitFlags(for: code))
            event.post(tap: .cghidEventTap)
        }
        for (flag, keyCode) in pressed.reversed() {
            active.remove(flag)
            let event = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: false)
            event?.flags = active
            event?.post(tap: .cghidEventTap)
        }
        return failure
    }

    /// Arrow and navigation keys carry these flags when typed on a real keyboard.
    private static func implicitFlags(for code: CGKeyCode) -> CGEventFlags {
        switch code {
        case 123, 124, 125, 126: [.maskNumericPad, .maskSecondaryFn]
        case 115, 116, 117, 119, 121, 114: [.maskSecondaryFn]
        case 96, 97, 98, 99, 100, 101, 103, 105, 107, 109, 111, 113, 118, 120, 122: [.maskSecondaryFn]
        default: []
        }
    }

    private func postText(_ text: String) -> RemoteInputError? {
        let units = Array(text.utf16)
        // CGEvent carries at most ~20 UTF-16 units per event.
        var start = 0
        while start < units.count {
            var end = min(start + 20, units.count)
            // Do not split a surrogate pair.
            if end < units.count, UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
            let chunk = Array(units[start..<end])
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: down) else {
                    return .inputInjectionFailed
                }
                chunk.withUnsafeBufferPointer { buffer in
                    event.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
                }
                event.post(tap: .cghidEventTap)
            }
            start = end
        }
        return nil
    }

    // MARK: Web page

    static func webPage(token: String, chinese: Bool) -> String {
        let strings: [String: String] = chinese ? [
            "title": "局域网远程控制",
            "waiting": "等待电脑开始共享…",
            "connected": "已连接 · 点击画面开始控制",
            "controlling": "控制中 · 鼠标移出蓝框即释放",
            "fullscreenHint": "全屏中 · 点击画面开始控制，按 Esc 退出全屏",
            "offline": "连接已断开，正在重试…",
            "closed": "会话已结束",
            "exit": "结束面试",
            "fullscreen": "全屏",
            "display": "切换显示器",
            "hint": "点击蓝框内画面开始控制；鼠标移出蓝框即释放控制。支持 Ctrl/⌘+C、Ctrl/⌘+V 自动同步剪贴板。",
            "accessibility_permission_missing": "Mac 尚未授予“辅助功能”权限，无法控制鼠标和键盘。请在 Mac 上打开 系统设置 → 隐私与安全性 → 辅助功能，允许 InterviewAssistant；若已允许仍无效，请完全退出并重新打开 App。",
            "screen_recording_permission_missing": "Mac 尚未授予“屏幕录制”权限，无法显示画面。请在 系统设置 → 隐私与安全性 → 屏幕与系统录音 中允许 InterviewAssistant，然后完全退出并重新打开 App。",
            "remote_control_disabled": "远程控制已关闭或会话已结束。",
            "invalid_command": "Mac 无法识别这次输入。",
            "input_injection_failed": "Mac 拒绝了这次输入注入，请检查辅助功能权限后重启 App。",
            "unauthorized": "链接无效或已过期，请在 Mac 上重新扫码。",
            "clipboardCopied": "已将 Mac 剪贴板同步到本机",
            "clipboardTap": "Mac 剪贴板已更新。浏览器限制自动写入：再按一次 Ctrl/⌘+C 或点击此提示即可复制到本机。",
            "clipboardPermission": "浏览器未授予剪贴板权限；请使用 Ctrl/⌘+V 粘贴（会自动同步到 Mac）。"
        ] : [
            "title": "LAN Remote Control",
            "waiting": "Waiting for the Mac to start sharing…",
            "connected": "Connected · click the screen to take control",
            "controlling": "Controlling · move outside the blue frame to release",
            "fullscreenHint": "Fullscreen · click the screen to take control, Esc to exit",
            "offline": "Connection lost, retrying…",
            "closed": "Session ended",
            "exit": "End interview",
            "fullscreen": "Fullscreen",
            "display": "Switch display",
            "hint": "Click inside the blue frame to take control; move outside it to release. Ctrl/⌘+C and Ctrl/⌘+V sync the clipboard automatically.",
            "accessibility_permission_missing": "The Mac has not granted Accessibility permission, so mouse and keyboard input cannot be injected. On the Mac open System Settings → Privacy & Security → Accessibility and allow InterviewAssistant. If it is already allowed, fully quit and reopen the app.",
            "screen_recording_permission_missing": "The Mac has not granted Screen Recording permission. Allow InterviewAssistant in System Settings → Privacy & Security → Screen & System Audio Recording, then fully quit and reopen the app.",
            "remote_control_disabled": "Remote control is off or the session has ended.",
            "invalid_command": "The Mac did not understand this input.",
            "input_injection_failed": "The Mac rejected the injected input. Check Accessibility permission and restart the app.",
            "unauthorized": "This link is invalid or expired. Scan the QR code on the Mac again.",
            "clipboardCopied": "Mac clipboard copied to this device",
            "clipboardTap": "The Mac clipboard changed. The browser blocks automatic writes here: press Ctrl/⌘+C again or click this message to copy it to this device.",
            "clipboardPermission": "The browser did not allow clipboard access; paste with Ctrl/⌘+V (it syncs to the Mac automatically)."
        ]
        let json = (try? JSONSerialization.data(withJSONObject: strings))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let tokenJSON = (try? JSONSerialization.data(withJSONObject: [token]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return page
            .replacingOccurrences(of: "__LANG__", with: chinese ? "zh-CN" : "en")
            .replacingOccurrences(of: "__TITLE__", with: strings["title"] ?? "")
            .replacingOccurrences(of: "__TOKEN_JSON__", with: tokenJSON)
            .replacingOccurrences(of: "__I18N__", with: json)
    }

    /// The page is a raw string so JavaScript needs no Swift escaping.
    private static let page = #"""
    <!doctype html><html lang="__LANG__"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no"><title>__TITLE__</title>
    <style>
    *{box-sizing:border-box}html,body{margin:0;height:100%;background:#0c1220;color:#f7f9ff;font:14px -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;overscroll-behavior:none}
    main{display:flex;flex-direction:column;height:100vh;max-width:1920px;margin:auto;padding:10px;gap:8px}
    .top{display:flex;align-items:center;justify-content:space-between;gap:10px}.top h2{margin:0;font-size:18px}
    .status{display:inline-flex;align-items:center;gap:6px;color:#9eabc3;font-size:13px;margin-top:3px}.dot{width:8px;height:8px;border-radius:50%;background:#5b6780}.dot.ok{background:#34c27a}.dot.live{background:#4d8bff;box-shadow:0 0 0 3px #4d8bff33}
    .hint{color:#71809b;font-size:12px;margin-top:3px}.actions{display:flex;gap:8px}
    .actions button{border:0;border-radius:10px;padding:9px 12px;background:#202c43;color:#fff;font-weight:600;cursor:pointer}.actions button:hover{background:#2a3958}
    .exit{background:#4a1e2a!important;color:#ffb8c3!important}
    .notice{display:none;border-radius:10px;padding:10px 12px;background:#3b2a12;color:#ffd79a;font-size:13px;line-height:1.45}.notice.show{display:block}.notice.error{background:#431b25;color:#ffc2cc}
    .screen{position:relative;flex:1;min-height:220px;background:#03060c;border:2px solid #326cff;border-radius:14px;overflow:hidden;touch-action:none;outline:none;transition:border-color .15s,box-shadow .15s}
    .screen.controlling{border-color:#5d95ff;box-shadow:0 0 0 3px #326cff55,inset 0 0 0 1px #8fb4ff55}
    .screen img{position:absolute;inset:0;width:100%;height:100%;object-fit:contain;user-select:none;-webkit-user-drag:none;pointer-events:none}
    .badge{position:absolute;left:50%;top:10px;transform:translateX(-50%);padding:5px 12px;border-radius:999px;background:#0c1220cc;color:#cfe0ff;font-size:12px;pointer-events:none;opacity:0;transition:opacity .2s;white-space:nowrap}
    .badge.show{opacity:1}
    .screen:fullscreen,.screen:-webkit-full-screen{width:100vw;height:100vh;border-radius:0;border-width:2px;flex:none}
    .toast{position:fixed;left:50%;bottom:18px;transform:translateX(-50%);max-width:min(560px,92vw);padding:10px 14px;border-radius:12px;background:#1d2a44;color:#e8efff;font-size:13px;box-shadow:0 8px 30px #0008;display:none;z-index:50;cursor:default}
    .toast.show{display:block}.toast.action{cursor:pointer;background:#244a9a}
    .bridge{position:fixed;left:0;top:0;width:1px;height:1px;opacity:0;border:0;padding:0;resize:none;pointer-events:none}
    @media(max-width:650px){.hint{display:none}.top h2{font-size:15px}}
    </style></head><body><main>
    <div class="top"><div><h2>__TITLE__</h2><div class="status"><span id="dot" class="dot"></span><span id="status"></span></div><div id="hint" class="hint"></div></div>
    <div class="actions"><button id="display" style="display:none"></button><button id="full"></button><button id="exit" class="exit"></button></div></div>
    <div id="notice" class="notice"></div>
    <div id="screen" class="screen" tabindex="-1"><img id="frame" alt=""><div id="badge" class="badge"></div></div>
    </main><div id="toast" class="toast"></div><textarea id="bridge" class="bridge" aria-hidden="true" autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck="false"></textarea>
    <script>
    (()=>{
    const T=__I18N__,token=(__TOKEN_JSON__)[0],q='token='+encodeURIComponent(token);
    const $=id=>document.getElementById(id),frame=$('frame'),screen=$('screen'),bridge=$('bridge'),statusEl=$('status'),dot=$('dot'),notice=$('notice'),badge=$('badge'),toast=$('toast');
    $('hint').textContent=T.hint;$('full').textContent='⛶ '+T.fullscreen;$('exit').textContent=T.exit;$('display').textContent='🖥 '+T.display;
    const isMacClient=/Mac|iPhone|iPad|iPod/.test(navigator.platform||navigator.userAgent||'');
    let controlling=false,closed=false,state={active:false,inputReady:false,screenRecording:true},inputError='',clipSeq=-1,remoteClip=null,remoteClipAt=0,pendingCopy=null,lastPointer=null,frameLoading=false,composing=false,offline=false,pulling=false,needsGesture=false;
    const held=new Set();

    // ---------- status / notices ----------
    function render(){
      let text,cls='dot';
      if(closed){text=T.closed}
      else if(offline){text=T.offline}
      else if(!state.active){text=T.waiting}
      else if(controlling){text=T.controlling;cls='dot live'}
      else if(isFullscreen()){text=T.fullscreenHint;cls='dot ok'}
      else{text=T.connected;cls='dot ok'}
      statusEl.textContent=text;dot.className=cls;
      let msg='',err=false;
      if(state.active&&state.screenRecording===false){msg=T.screen_recording_permission_missing;err=true}
      else if(state.active&&state.inputReady===false){msg=T.accessibility_permission_missing+(state.appPath?' ['+state.appPath+(state.adHocSigned?' · ad-hoc':'')+']':'');err=true}
      else if(inputError&&T[inputError]){msg=T[inputError];err=true}
      notice.textContent=msg;notice.className='notice'+(msg?' show':'')+(err?' error':'');
      badge.textContent=controlling?T.controlling:(isFullscreen()?T.fullscreenHint:'');
      badge.classList.toggle('show',controlling||isFullscreen());
      screen.classList.toggle('controlling',controlling);
    }
    let toastTimer=0;
    function showToast(text,onClick){toast.textContent=text;toast.className='toast show'+(onClick?' action':'');toast.onclick=onClick?(e=>{e.stopPropagation();onClick()}):null;clearTimeout(toastTimer);toastTimer=setTimeout(()=>toast.className='toast',onClick?9000:2200)}

    async function refreshStatus(){
      if(closed)return;
      try{
        const r=await fetch('/remote/status?'+q,{cache:'no-store'});
        if(r.status===401||r.status===403){state={active:false};inputError='unauthorized';render();setTimeout(refreshStatus,2000);return}
        const s=await r.json();state=s;offline=false;
        if(s.inputReady&&inputError==='accessibility_permission_missing')inputError='';
        const sel=$('display');sel.style.display=(s.displays&&s.displays.length>1)?'':'none';
        if(s.displays&&s.displays.length>1)sel.textContent='🖥 '+T.display+' '+((s.display||0)+1)+'/'+s.displays.length;
        if(clipSeq<0)clipSeq=s.clipboardSeq;
        else if(s.clipboardSeq!==clipSeq&&!pulling){clipSeq=s.clipboardSeq;if(controlling)pullClipboard(false)}
        if(s.active&&!frameLoading)loadFrame();
      }catch{offline=true}
      render();setTimeout(refreshStatus,800);
    }

    // ---------- frames ----------
    function loadFrame(){if(closed||!state.active){frameLoading=false;return}frameLoading=true;frame.src='/remote/frame?'+q+'&t='+Date.now()}
    frame.onload=()=>setTimeout(loadFrame,40);
    frame.onerror=()=>setTimeout(loadFrame,700);

    // ---------- coordinates ----------
    // Maps a pointer to normalized coordinates of the *visible image content*, excluding the
    // object-fit:contain letterbox. Returns null over the black bars. clientX/Y and the element
    // rect are both CSS pixels, so browser zoom and device pixel ratio cancel out.
    function point(e){
      const r=frame.getBoundingClientRect(),nw=frame.naturalWidth,nh=frame.naturalHeight;
      if(!nw||!nh||!r.width||!r.height)return null;
      const scale=Math.min(r.width/nw,r.height/nh),w=nw*scale,h=nh*scale,left=r.left+(r.width-w)/2,top=r.top+(r.height-h)/2;
      const x=(e.clientX-left)/w,y=(e.clientY-top)/h;
      if(x<0||y<0||x>1||y>1)return null;
      return{x,y};
    }

    // ---------- input queue (ordered, one request in flight, moves coalesced) ----------
    let queue=[],sending=false;
    function send(ev){
      const last=queue[queue.length-1];
      if(ev.type==='move'&&last&&last.type==='move'){queue[queue.length-1]=ev}
      else if(ev.type==='wheel'&&last&&last.type==='wheel'){last.dx+=ev.dx;last.dy+=ev.dy;last.x=ev.x;last.y=ev.y}
      else queue.push(ev);
      flush();
    }
    async function flush(){
      if(sending||!queue.length)return;sending=true;
      const batch=queue.splice(0,queue.length);
      try{
        const r=await fetch('/remote/input?'+q,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({events:batch})});
        let j={};try{j=await r.json()}catch{}
        const prev=inputError;inputError=(!r.ok||j.ok===false)?(j.error||'input_injection_failed'):'';
        if(inputError==='accessibility_permission_missing')state.inputReady=false;
        if(prev!==inputError)render();
      }catch{offline=true;render()}
      sending=false;if(queue.length)flush();
    }
    function mods(e){
      // Windows/Linux controllers: Ctrl acts as ⌘ on the Mac so Ctrl+C / Ctrl+V / Ctrl+Z work as expected.
      return isMacClient?{meta:e.metaKey,ctrl:e.ctrlKey,alt:e.altKey,shift:e.shiftKey}:{meta:e.ctrlKey,ctrl:false,alt:e.altKey,shift:e.shiftKey};
    }
    function btn(e){return e.button===2?'right':e.button===1?'middle':'left'}

    // ---------- control state ----------
    function activate(){
      if(controlling||closed||!state.active)return;
      controlling=true;bridge.value='';bridge.focus({preventScroll:true});render();
      if(window.isSecureContext&&navigator.clipboard&&navigator.clipboard.readText){navigator.clipboard.readText().then(t=>{if(t)send({type:'clipboard',text:t})}).catch(()=>{})}
    }
    function release(){
      if(!controlling)return;
      for(const b of held){const p=lastPointer||{x:0,y:0};send({type:'up',button:b,x:p.x,y:p.y})}
      held.clear();controlling=false;bridge.blur();render();
    }
    screen.addEventListener('pointerdown',e=>{
      e.preventDefault();
      if(!controlling){activate();return} // the activating click is not forwarded
      bridge.focus({preventScroll:true});
      const p=point(e);if(!p)return;lastPointer=p;const b=btn(e);held.add(b);
      send(Object.assign({type:'down',button:b,x:p.x,y:p.y},mods(e)));
    });
    screen.addEventListener('pointermove',e=>{
      if(!controlling)return;const p=point(e);if(!p)return;lastPointer=p;
      send(Object.assign({type:'move',x:p.x,y:p.y},mods(e)));
    });
    window.addEventListener('pointerup',e=>{
      if(!controlling)return;const b=btn(e);if(!held.has(b))return;held.delete(b);
      const p=point(e)||lastPointer;if(!p)return;
      send(Object.assign({type:'up',button:b,x:p.x,y:p.y},mods(e)));
    });
    screen.addEventListener('pointerleave',e=>{if(e.pointerType==='mouse'||e.pointerType==='pen')release()});
    screen.addEventListener('contextmenu',e=>e.preventDefault());
    screen.addEventListener('dragstart',e=>e.preventDefault());
    screen.addEventListener('wheel',e=>{
      if(!controlling)return;e.preventDefault();const p=point(e)||lastPointer;
      const unit=e.deltaMode===1?40:e.deltaMode===2?800:1;
      send(Object.assign({type:'wheel',dx:e.deltaX*unit,dy:e.deltaY*unit},p||{}));
    },{passive:false});
    window.addEventListener('blur',release);
    document.addEventListener('visibilitychange',()=>{if(document.hidden)release()});

    // ---------- fullscreen: only the remote screen element ----------
    function isFullscreen(){return(document.fullscreenElement||document.webkitFullscreenElement)===screen}
    async function toggleFullscreen(){
      try{
        if(document.fullscreenElement||document.webkitFullscreenElement){await(document.exitFullscreen||document.webkitExitFullscreen).call(document)}
        else{release();await(screen.requestFullscreen||screen.webkitRequestFullscreen).call(screen);if(navigator.keyboard&&navigator.keyboard.lock){navigator.keyboard.lock().catch(()=>{})}}
      }catch{}
    }
    $('full').addEventListener('click',toggleFullscreen);
    function onFullscreenChange(){release();if(!isFullscreen()&&navigator.keyboard&&navigator.keyboard.unlock)navigator.keyboard.unlock();render()}
    document.addEventListener('fullscreenchange',onFullscreenChange);document.addEventListener('webkitfullscreenchange',onFullscreenChange);
    $('display').addEventListener('click',()=>{const n=(state.displays||[]).length;if(n>1){release();send({type:'display',index:((state.display||0)+1)%n})}});

    // ---------- keyboard ----------
    const MOD_CODES=new Set(['ShiftLeft','ShiftRight','ControlLeft','ControlRight','AltLeft','AltRight','MetaLeft','MetaRight','OSLeft','OSRight','CapsLock','Fn']);
    let pasteFallback=0;
    document.addEventListener('keydown',e=>{
      if(!controlling)return;
      if(e.isComposing||e.key==='Process'||e.keyCode===229||composing)return; // let the local IME compose
      if(MOD_CODES.has(e.code))return;
      const altGraph=e.getModifierState&&e.getModifierState('AltGraph');
      if(altGraph&&e.key&&e.key.length===1){e.preventDefault();send({type:'text',text:e.key});return}
      const m=mods(e);
      if(m.meta&&!m.ctrl&&!m.alt&&e.code==='KeyV'){
        // Let the browser fire a paste event (works on plain HTTP); it carries the local clipboard.
        clearTimeout(pasteFallback);pasteFallback=setTimeout(()=>send({type:'key',code:'KeyV',meta:true}),350);return;
      }
      if(m.meta&&!m.ctrl&&!m.alt&&(e.code==='KeyC'||e.code==='KeyX')){
        // A previous automatic write was blocked by the browser: this key press is a user gesture,
        // so the copy event below can put the Mac text on the local clipboard synchronously.
        if(needsGesture&&remoteClip!==null&&Date.now()-remoteClipAt<15000){pendingCopy=remoteClip;needsGesture=false}
        send({type:'key',code:e.code,meta:true,shift:m.shift});
        pullClipboard(true);return;
      }
      e.preventDefault();
      if(e.key&&e.key.length===1&&!m.meta&&!m.ctrl&&e.code!=='Space'){send({type:'text',text:e.key});return}
      send(Object.assign({type:'key',code:e.code,key:e.key},m));
    },true);
    bridge.addEventListener('compositionstart',()=>{composing=true});
    bridge.addEventListener('compositionend',e=>{composing=false;if(controlling&&e.data)send({type:'text',text:e.data});bridge.value=''});
    bridge.addEventListener('input',e=>{if(!composing)bridge.value=''});
    document.addEventListener('paste',e=>{
      if(!controlling)return;clearTimeout(pasteFallback);e.preventDefault();
      const text=(e.clipboardData&&e.clipboardData.getData('text/plain'))||'';
      send(text?{type:'paste',text}:{type:'key',code:'KeyV',meta:true});
    });
    document.addEventListener('copy',e=>{
      if(pendingCopy===null)return;
      e.preventDefault();e.clipboardData.setData('text/plain',pendingCopy);
      const t=pendingCopy;pendingCopy=null;if(t===remoteClip)showToast(T.clipboardCopied);
    });
    document.addEventListener('cut',e=>{if(controlling)e.preventDefault()});

    // ---------- clipboard: Mac -> this device ----------
    function writeLocal(text){
      if(window.isSecureContext&&navigator.clipboard&&navigator.clipboard.writeText){
        return navigator.clipboard.writeText(text).then(()=>true,()=>execCopy(text));
      }
      return Promise.resolve(execCopy(text));
    }
    function execCopy(text){
      pendingCopy=text;const active=document.activeElement;let ok=false;
      try{bridge.value=text;bridge.select();ok=document.execCommand('copy')}catch{}
      bridge.value='';if(controlling)bridge.focus({preventScroll:true});else if(active&&active.focus)active.focus();
      if(!ok)pendingCopy=null;return ok;
    }
    async function pullClipboard(waitForChange){
      if(pulling)return;pulling=true;try{await pullClipboardNow(waitForChange)}finally{pulling=false}
    }
    async function pullClipboardNow(waitForChange){
      const start=clipSeq,deadline=Date.now()+(waitForChange?1500:1);
      let data=null;
      do{
        try{const r=await fetch('/remote/clipboard?'+q,{cache:'no-store'});if(r.ok)data=await r.json()}catch{}
        if(data&&(!waitForChange||data.seq!==start))break;
        await new Promise(res=>setTimeout(res,120));
      }while(Date.now()<deadline);
      if(!data)return;clipSeq=data.seq;
      if(!data.text)return;
      remoteClip=data.text;remoteClipAt=Date.now();
      const ok=await writeLocal(data.text);
      if(ok){showToast(T.clipboardCopied);pendingCopy=null;needsGesture=false}
      else{pendingCopy=null;needsGesture=true;showToast(T.clipboardTap,()=>{needsGesture=false;if(execCopy(remoteClip))showToast(T.clipboardCopied)})}
    }

    $('exit').addEventListener('click',async()=>{closed=true;release();try{await fetch('/remote/exit?'+q,{method:'POST'})}catch{}render()});
    render();refreshStatus();
    })();
    </script></body></html>
    """#
}
#endif
