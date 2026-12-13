#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics
import CoreImage
import CoreMedia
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
    /// Click count computed by the page (1 = single, 2 = double, 3 = triple click).
    var clicks: Int?
    /// For `control` events: whether the page is now controlling this computer.
    var active: Bool?

    // Declared explicitly: the synthesized CodingKeys is not visible to the custom decoder helpers.
    enum CodingKeys: String, CodingKey {
        case type, x, y, button, dx, dy, delta, code, key, text, index, ctrl, alt, shift, meta, clicks, active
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
        clicks = Self.lenientDouble(c, .clicks).map { Int($0) }
        active = try? c.decodeIfPresent(Bool.self, forKey: .active)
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

/// Continuous screen capture with ScreenCaptureKit. Frames are captured on the GPU at the target
/// size and JPEG-encoded with Core Image off the main thread, so streaming never blocks input
/// handling. Thread-safe: all mutable state is guarded by `lock`.
final class MacScreenStreamer: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var stream: SCStream?
    private var configuration: SCStreamConfiguration?
    private var latestBuffer: CVPixelBuffer?
    private var latestSequence = 0
    private var encoded: (data: Data, sequence: Int)?
    private let sampleQueue = DispatchQueue(label: "InterviewAssistant.remote.capture", qos: .userInteractive)
    private let context = CIContext(options: nil)

    /// Longest edge of the streamed image in pixels. Retina displays are streamed at their pixel
    /// resolution up to this size, which keeps text sharp on the controller.
    static let maximumPixelEdge: CGFloat = 2880
    static let jpegQuality = 0.8

    func start(displayID: CGDirectDisplayID, pixelScale: CGFloat, showsCursor: Bool) async throws {
        await stop()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw RemoteDesktopError.noDisplay
        }
        let configuration = Self.configuration(for: display, pixelScale: pixelScale, showsCursor: showsCursor)
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        // State is set before capture starts: the first frame can arrive while startCapture is
        // still running, and a static screen sends no further complete frames, so clearing the
        // buffer afterwards could leave the viewer with no picture at all.
        lock.withLock {
            self.stream = stream
            self.configuration = configuration
            latestBuffer = nil
            encoded = nil
        }
        do {
            try await stream.startCapture()
        } catch {
            lock.withLock {
                if self.stream === stream {
                    self.stream = nil
                    self.configuration = nil
                }
            }
            throw error
        }
        NSLog("[RemoteDesktop] stream started %dx%d cursor=%@", configuration.width, configuration.height, showsCursor ? "true" : "false")
    }

    var isRunning: Bool { lock.withLock { stream != nil } }

    func stop() async {
        let current: SCStream? = lock.withLock {
            let current = stream
            stream = nil
            configuration = nil
            latestBuffer = nil
            encoded = nil
            return current
        }
        guard let current else { return }
        try? await current.stopCapture()
    }

    /// The remote pointer is hidden while someone controls this computer: the controller's own
    /// pointer is then the only one on screen. When nobody controls it, the pointer is streamed.
    func setShowsCursor(_ showsCursor: Bool) async {
        let target: (SCStream, SCStreamConfiguration)? = lock.withLock {
            guard let stream, let configuration, configuration.showsCursor != showsCursor else { return nil }
            configuration.showsCursor = showsCursor
            return (stream, configuration)
        }
        guard let target else { return }
        try? await target.0.updateConfiguration(target.1)
    }

    /// JPEG of the newest frame when it is newer than `sequence`, otherwise nil.
    func jpeg(after sequence: Int) -> (data: Data, sequence: Int)? {
        let snapshot: (buffer: CVPixelBuffer, sequence: Int, cached: (data: Data, sequence: Int)?)? = lock.withLock {
            guard let latestBuffer, latestSequence != sequence else { return nil }
            return (latestBuffer, latestSequence, encoded)
        }
        guard let snapshot else { return nil }
        if let cached = snapshot.cached, cached.sequence == snapshot.sequence { return cached }
        let image = CIImage(cvPixelBuffer: snapshot.buffer)
        let quality = CIImageRepresentationOption(rawValue: "kCGImageDestinationLossyCompressionQuality")
        guard let data = context.jpegRepresentation(of: image, colorSpace: CGColorSpaceCreateDeviceRGB(), options: [quality: Self.jpegQuality]) else {
            return nil
        }
        let result = (data: data, sequence: snapshot.sequence)
        lock.withLock { encoded = result }
        return result
    }

    static func configuration(for display: SCDisplay, pixelScale: CGFloat, showsCursor: Bool) -> SCStreamConfiguration {
        let width = CGFloat(display.width) * max(1, pixelScale)
        let height = CGFloat(display.height) * max(1, pixelScale)
        let factor = min(1, maximumPixelEdge / max(1, max(width, height)))
        let configuration = SCStreamConfiguration()
        configuration.width = max(2, Int((width * factor).rounded()))
        configuration.height = max(2, Int((height * factor).rounded()))
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.queueDepth = 4
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = showsCursor
        return configuration
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        // Only complete frames carry new pixels; idle frames mean "nothing changed".
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let rawStatus = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: rawStatus),
           status != .complete {
            return
        }
        guard let pixelBuffer = sampleBuffer.imageBuffer else { return }
        lock.withLock {
            latestBuffer = pixelBuffer
            latestSequence &+= 1
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        NSLog("[RemoteDesktop] stream stopped: %@", error.localizedDescription)
        lock.withLock {
            if self.stream === stream {
                self.stream = nil
                configuration = nil
            }
        }
    }
}

/// Minimal RFC 6455 framing for the remote-control WebSocket (server side: unmasked frames out,
/// masked frames in).
enum WebSocketCodec {
    struct Frame {
        let fin: Bool
        let opcode: UInt8
        let payload: Data
    }

    static let acceptGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    /// Removes and returns the first complete frame in `buffer`, or nil when more bytes are needed.
    static func parse(_ buffer: inout Data) -> Frame? {
        let header = [UInt8](buffer.prefix(14))
        guard header.count >= 2 else { return nil }
        let fin = header[0] & 0x80 != 0
        let opcode = header[0] & 0x0F
        let masked = header[1] & 0x80 != 0
        var length = UInt64(header[1] & 0x7F)
        var offset = 2
        if length == 126 {
            guard header.count >= 4 else { return nil }
            length = UInt64(header[2]) << 8 | UInt64(header[3])
            offset = 4
        } else if length == 127 {
            guard header.count >= 10 else { return nil }
            length = (2..<10).reduce(UInt64(0)) { $0 << 8 | UInt64(header[$1]) }
            offset = 10
        }
        guard length <= 16 * 1024 * 1024 else {
            buffer.removeAll()
            return Frame(fin: true, opcode: 0x8, payload: Data())
        }
        var mask = [UInt8]()
        if masked {
            guard header.count >= offset + 4 else { return nil }
            mask = Array(header[offset..<(offset + 4)])
            offset += 4
        }
        let total = offset + Int(length)
        guard buffer.count >= total else { return nil }
        let start = buffer.startIndex
        var payload = [UInt8](buffer[(start + offset)..<(start + total)])
        if masked {
            for index in payload.indices { payload[index] ^= mask[index & 3] }
        }
        buffer = Data(buffer.dropFirst(total))
        return Frame(fin: fin, opcode: opcode, payload: Data(payload))
    }

    static func encode(opcode: UInt8, payload: Data) -> Data {
        var frame = Data([0x80 | opcode])
        let count = payload.count
        if count < 126 {
            frame.append(UInt8(count))
        } else if count <= 0xFFFF {
            frame.append(126)
            frame.append(UInt8(count >> 8))
            frame.append(UInt8(count & 0xFF))
        } else {
            frame.append(127)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((UInt64(count) >> UInt64(shift)) & 0xFF))
            }
        }
        frame.append(payload)
        return frame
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

    /// Continuous capture used by WebSocket viewers (HTTP fallback viewers use `captureJPEG`).
    let streamer = MacScreenStreamer()
    private var streamViewers = 0
    private var streamChain: Task<Void, Never>?
    /// Viewers currently controlling this Mac; while any are, the pointer is not streamed.
    private var controllers: Set<String> = []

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
        // The controller may have opened the page before remote control was switched on.
        if streamViewers > 0 { restartStream() }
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
        controllers.removeAll()
        // Viewers stay counted: their sessions close on their own, and if control is enabled
        // again while they are connected the stream restarts for them.
        enqueueStream { await $0.stop() }
    }

    // MARK: Streaming

    func viewerConnected() {
        streamViewers += 1
        if streamViewers == 1 { restartStream() }
    }

    func viewerDisconnected(id: String) {
        streamViewers = max(0, streamViewers - 1)
        setControlling(false, id: id)
        if streamViewers == 0 { enqueueStream { await $0.stop() } }
    }

    func setControlling(_ active: Bool, id: String) {
        let wasEmpty = controllers.isEmpty
        if active { controllers.insert(id) } else { controllers.remove(id) }
        guard wasEmpty != controllers.isEmpty else { return }
        let showsCursor = controllers.isEmpty
        enqueueStream { await $0.setShowsCursor(showsCursor) }
    }

    private func restartStream() {
        guard isEnabled, streamViewers > 0, Self.screenRecordingGranted else { return }
        let displayID = currentDisplayID()
        let scale = Self.pixelScale(for: displayID)
        let showsCursor = controllers.isEmpty
        enqueueStream { streamer in
            do {
                try await streamer.start(displayID: displayID, pixelScale: scale, showsCursor: showsCursor)
            } catch {
                NSLog("[RemoteDesktop] stream start failed: %@", error.localizedDescription)
            }
        }
    }

    /// Restarts the stream when viewers are connected but it is not running (it failed to start,
    /// or the system stopped it, e.g. after the display slept).
    func ensureStreaming() {
        guard isEnabled, streamViewers > 0, !streamer.isRunning else { return }
        restartStream()
    }

    /// Runs stream operations one after another so start, stop and reconfiguration never race.
    private func enqueueStream(_ operation: @escaping @Sendable (MacScreenStreamer) async -> Void) {
        let previous = streamChain
        let streamer = self.streamer
        streamChain = Task {
            await previous?.value
            await operation(streamer)
        }
    }

    /// Pixels per point of the display (2 on Retina), so the stream matches its real sharpness.
    private static func pixelScale(for displayID: CGDirectDisplayID) -> CGFloat {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let screen = NSScreen.screens.first { ($0.deviceDescription[key] as? NSNumber)?.uint32Value == displayID }
        return screen?.backingScaleFactor ?? 2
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
        // The page normalizes coordinates, so the pixel size only affects sharpness.
        let configuration = MacScreenStreamer.configuration(for: display, pixelScale: Self.pixelScale(for: displayID), showsCursor: controllers.isEmpty)
        configuration.captureResolution = .best
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        let representation = NSBitmapImageRep(cgImage: image)
        guard let data = representation.representation(using: .jpeg, properties: [.compressionFactor: MacScreenStreamer.jpegQuality]) else {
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
            let clicks = command.clicks.map { min(max($0, 1), 3) } ?? clickCount(button: button, at: point)
            if command.clicks != nil { lastDown = (ProcessInfo.processInfo.systemUptime, point, button, clicks) }
            pressedButtons.insert(button)
            lastPoint = point
            return post(mouseType(button: button, down: true), at: point, button: button, flags: command.modifierFlags, clickState: clicks)
        case "up":
            let button = normalizedButton(command.button)
            guard let point = point(for: command) ?? lastPoint else { return .invalidCommand }
            pressedButtons.remove(button)
            lastPoint = point
            let clicks = command.clicks.map { min(max($0, 1), 3) } ?? (lastDown?.button == button ? lastDown?.count ?? 1 : 1)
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
            if streamViewers > 0 { restartStream() }
            return nil
        case "release":
            releaseHeldInput()
            return nil
        case "control":
            // Handled by the transport, which knows which viewer sent it (see TCPLineServer).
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

    /// The remote-control page shared with the Windows app (shared/remote-control/remote-control.html,
    /// copied in by scripts/sync_remote_page.py).
    static func webPage(token: String, chinese: Bool) -> String {
        let tokenJSON = (try? JSONSerialization.data(withJSONObject: [token]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return sharedPageTemplate
            .replacingOccurrences(of: "__LANG__", with: chinese ? "zh-CN" : "en")
            .replacingOccurrences(of: "__PLATFORM__", with: "mac")
            .replacingOccurrences(of: "__API__", with: "/remote")
            .replacingOccurrences(of: "__TOKEN_JSON__", with: tokenJSON)
    }

    static let sharedPageTemplate = #"""
    <!doctype html><html lang="__LANG__"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no"><title>Remote Control</title>
    <!--
      Shared LAN remote-control page for the macOS and Windows apps.
      Source of truth: shared/remote-control/remote-control.html
      After editing, run: python3 scripts/sync_remote_page.py
      Placeholders (each wrapped in two underscores): LANG (zh-CN/en), PLATFORM (mac/windows), API (route prefix), TOKEN_JSON.
    -->
    <style>
    *{box-sizing:border-box}html,body{margin:0;height:100%;background:#0c1220;color:#f7f9ff;font:14px -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;overscroll-behavior:none}
    main{display:flex;flex-direction:column;height:100vh;max-width:1920px;margin:auto;padding:10px;gap:8px}
    .top{display:flex;align-items:center;justify-content:space-between;gap:10px}.top h2{margin:0;font-size:18px}
    .status{display:inline-flex;align-items:center;gap:6px;color:#9eabc3;font-size:13px;margin-top:3px}.dot{width:8px;height:8px;border-radius:50%;background:#5b6780}.dot.ok{background:#34c27a}.dot.live{background:#4d8bff;box-shadow:0 0 0 3px #4d8bff33}
    .hint{color:#71809b;font-size:12px;margin-top:3px}.actions{display:flex;gap:8px}
    .actions button{border:0;border-radius:10px;padding:9px 12px;background:#202c43;color:#fff;font-weight:600;cursor:pointer}.actions button:hover{background:#2a3958}
    .exit{background:#4a1e2a!important;color:#ffb8c3!important}
    .notice{display:none;border-radius:10px;padding:10px 12px;background:#3b2a12;color:#ffd79a;font-size:13px;line-height:1.45;word-break:break-word}.notice.show{display:block}.notice.error{background:#431b25;color:#ffc2cc}
    .screen{position:relative;flex:1;min-height:220px;background:#03060c;border:2px solid #326cff;border-radius:14px;overflow:hidden;touch-action:none;outline:none;transition:border-color .15s,box-shadow .15s;cursor:default}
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
    <div class="top"><div><h2 id="title"></h2><div class="status"><span id="dot" class="dot"></span><span id="status"></span></div><div id="hint" class="hint"></div></div>
    <div class="actions"><button id="display" style="display:none"></button><button id="full"></button><button id="exit" class="exit"></button></div></div>
    <div id="notice" class="notice"></div>
    <div id="screen" class="screen" tabindex="-1"><img id="frame" alt=""><div id="badge" class="badge"></div></div>
    </main><div id="toast" class="toast"></div><textarea id="bridge" class="bridge" aria-hidden="true" autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck="false"></textarea>
    <script>
    (()=>{
    const P={lang:'__LANG__',platform:'__PLATFORM__',api:'__API__',token:(__TOKEN_JSON__)[0]};
    const I18N={
    zh:{title:'局域网远程控制',waiting:'等待电脑开始共享…',connected:'已连接 · 点击画面开始控制',controlling:'控制中 · 鼠标移出蓝框即释放',fullscreenHint:'全屏中 · 点击画面开始控制，按 Esc 退出全屏',offline:'连接已断开，正在重试…',closed:'会话已结束',exit:'结束面试',fullscreen:'全屏',display:'切换显示器',
    hint:'点击蓝框内画面开始控制；鼠标移出蓝框即释放控制。Ctrl/⌘+C、Ctrl/⌘+V 自动同步剪贴板。',
    accessibility_permission_missing:'Mac 尚未授予“辅助功能”权限，无法控制鼠标和键盘。请在 Mac 上打开 系统设置 → 隐私与安全性 → 辅助功能，允许 Jomi；若已允许仍无效，请移除后重新添加，并完全退出、重新打开 App。',
    screen_recording_permission_missing:'Mac 尚未授予“屏幕录制”权限，无法显示画面。请在 系统设置 → 隐私与安全性 → 屏幕与系统录音 中允许 Jomi，然后完全退出并重新打开 App。',
    remote_control_disabled:'远程控制已关闭或会话已结束。',capture_failed:'电脑无法截取屏幕画面。如果刚重新构建过 App，请在 系统设置 → 隐私与安全性 → 屏幕与系统录音 中删除旧的 Jomi 后重新允许，并完全退出重开 App。',no_display:'没有找到可共享的显示器。',invalid_command:'电脑无法识别这次输入。',
    input_injection_failed_mac:'Mac 拒绝了这次输入注入，请检查辅助功能权限后重启 App。',
    input_injection_failed_windows:'Windows 拒绝了这次输入。如果正在操作的窗口以管理员身份运行，请也以管理员身份运行 Jomi。',
    unauthorized:'链接无效或已过期，请在电脑上重新扫码。',clipboardCopied:'已将远程剪贴板同步到本机',
    clipboardTap:'远程剪贴板已更新。浏览器限制自动写入：再按一次 Ctrl/⌘+C 或点击此提示即可复制到本机。'},
    en:{title:'LAN Remote Control',waiting:'Waiting for the computer to start sharing…',connected:'Connected · click the screen to take control',controlling:'Controlling · move outside the blue frame to release',fullscreenHint:'Fullscreen · click the screen to take control, Esc to exit',offline:'Connection lost, retrying…',closed:'Session ended',exit:'End interview',fullscreen:'Fullscreen',display:'Switch display',
    hint:'Click inside the blue frame to take control; move outside it to release. Ctrl/⌘+C and Ctrl/⌘+V sync the clipboard automatically.',
    accessibility_permission_missing:'The Mac has not granted Accessibility permission, so mouse and keyboard input cannot be injected. On the Mac open System Settings → Privacy & Security → Accessibility and allow Jomi. If it is already allowed, remove it, add it again, then fully quit and reopen the app.',
    screen_recording_permission_missing:'The Mac has not granted Screen Recording permission. Allow Jomi in System Settings → Privacy & Security → Screen & System Audio Recording, then fully quit and reopen the app.',
    remote_control_disabled:'Remote control is off or the session has ended.',capture_failed:'The computer could not capture its screen. If the app was just rebuilt, remove the old Jomi under System Settings → Privacy & Security → Screen & System Audio Recording, allow it again, then fully quit and reopen the app.',no_display:'No display is available to share.',invalid_command:'The computer did not understand this input.',
    input_injection_failed_mac:'The Mac rejected the injected input. Check Accessibility permission and restart the app.',
    input_injection_failed_windows:'Windows rejected the input. If the window you are controlling runs as administrator, run Jomi as administrator too.',
    unauthorized:'This link is invalid or expired. Scan the QR code on the computer again.',clipboardCopied:'Remote clipboard copied to this device',
    clipboardTap:'The remote clipboard changed. The browser blocks automatic writes here: press Ctrl/⌘+C again or click this message to copy it to this device.'}};
    const T=I18N[P.lang.startsWith('zh')?'zh':'en'];
    T.input_injection_failed=P.platform==='mac'?T.input_injection_failed_mac:T.input_injection_failed_windows;
    const q='token='+encodeURIComponent(P.token);
    const $=id=>document.getElementById(id),frame=$('frame'),screen=$('screen'),bridge=$('bridge'),statusEl=$('status'),dot=$('dot'),notice=$('notice'),badge=$('badge'),toast=$('toast');
    document.title=T.title;$('title').textContent=T.title;$('hint').textContent=T.hint;$('full').textContent='⛶ '+T.fullscreen;$('exit').textContent=T.exit;$('display').textContent='🖥 '+T.display;
    const isMacClient=/Mac|iPhone|iPad|iPod/.test(navigator.platform||navigator.userAgent||'');
    let controlling=false,closed=false,offline=false,state={active:false,inputReady:true,screenRecording:true},inputError='';
    let clipSeq=-1,remoteClip=null,remoteClipAt=0,pendingCopy=null,pulling=false,needsGesture=false,composing=false,lastPointer=null;
    const held=new Set();

    // ---------- optional system audio ----------
    // Browsers require a user gesture before audio can start. The first click/key on the controller
    // unlocks Web Audio; complete short WAV segments are then fetched and scheduled back-to-back.
    let audioContext=null,audioNext=0,audioLoopStarted=false;
    function unlockAudio(){
      if(!state.shareAudio)return;
      if(!audioContext)audioContext=new(window.AudioContext||window.webkitAudioContext)();
      audioContext.resume().catch(()=>{});
      if(!audioLoopStarted){audioLoopStarted=true;pumpAudio()}
    }
    async function pumpAudio(){
      if(closed)return;
      let delay=220;
      if(state.shareAudio&&audioContext&&audioContext.state==='running'){
        try{
          const r=await fetch(P.api+'/audio?'+q+'&t='+Date.now(),{cache:'no-store'});
          if(r.ok&&r.status!==204){
            const bytes=await r.arrayBuffer();
            if(bytes.byteLength>44){
              const decoded=await audioContext.decodeAudioData(bytes.slice(0));
              const source=audioContext.createBufferSource();source.buffer=decoded;source.connect(audioContext.destination);
              if(audioNext<audioContext.currentTime||audioNext-audioContext.currentTime>.8)audioNext=audioContext.currentTime+.035;
              source.start(audioNext);audioNext+=decoded.duration;delay=25;
            }
          }
        }catch{}
      }
      setTimeout(pumpAudio,delay);
    }
    window.addEventListener('pointerdown',unlockAudio,{passive:true});
    window.addEventListener('keydown',unlockAudio,{passive:true});

    // ---------- status / notices ----------
    function render(){
      let text,cls='dot';
      if(closed)text=T.closed;
      else if(offline)text=T.offline;
      else if(!state.active)text=T.waiting;
      else if(controlling){text=T.controlling;cls='dot live'}
      else if(isFullscreen()){text=T.fullscreenHint;cls='dot ok'}
      else{text=T.connected;cls='dot ok'}
      statusEl.textContent=text;dot.className=cls;
      let msg='';
      if(inputError==='unauthorized')msg=T.unauthorized;
      else if(state.active&&state.screenRecording===false)msg=T.screen_recording_permission_missing;
      else if(state.active&&state.inputReady===false)msg=T.accessibility_permission_missing+(state.appPath?' ['+state.appPath+(state.adHocSigned?' · ad-hoc':'')+']':'');
      else if(inputError&&T[inputError])msg=T[inputError];
      notice.textContent=msg;notice.className='notice'+(msg?' show error':'');
      badge.textContent=controlling?T.controlling:(isFullscreen()?T.fullscreenHint:'');
      badge.classList.toggle('show',controlling||isFullscreen());
      screen.classList.toggle('controlling',controlling);
    }
    let toastTimer=0;
    function showToast(text,onClick){toast.textContent=text;toast.className='toast show'+(onClick?' action':'');toast.onclick=onClick?(e=>{e.stopPropagation();onClick()}):null;clearTimeout(toastTimer);toastTimer=setTimeout(()=>toast.className='toast',onClick?9000:2200)}
    function applyStatus(s){
      state=s;offline=false;
      if(s.inputReady&&inputError==='accessibility_permission_missing')inputError='';
      const sel=$('display'),n=(s.displays||[]).length;sel.style.display=n>1?'':'none';
      if(n>1)sel.textContent='🖥 '+T.display+' '+((s.display||0)+1)+'/'+n;
      if(clipSeq<0)clipSeq=s.clipboardSeq;
      else if(s.clipboardSeq!==clipSeq&&!pulling){clipSeq=s.clipboardSeq;if(controlling)pullClipboard(false)}
      render();
    }

    // ---------- frames ----------
    // Frames arrive as binary WebSocket messages. Only the newest frame is decoded; frames that
    // arrive while one is still decoding replace each other, so the picture never lags behind.
    let frameURL=null,decoding=false,pendingBlob=null;
    function showFrame(blob){
      if(decoding){pendingBlob=blob;return}
      decoding=true;const url=URL.createObjectURL(blob);
      frame.onload=frame.onerror=()=>{if(frameURL)URL.revokeObjectURL(frameURL);frameURL=url;decoding=false;if(pendingBlob){const b=pendingBlob;pendingBlob=null;showFrame(b)}};
      frame.src=url;
    }

    // ---------- transport: WebSocket, HTTP polling as fallback ----------
    let ws=null,wsReady=false,wsFailures=0,httpMode=false;
    function connect(){
      if(closed||httpMode)return;
      let socket;
      try{socket=new WebSocket((location.protocol==='https:'?'wss://':'ws://')+location.host+P.api+'/ws?'+q)}catch{startHttp();return}
      ws=socket;socket.binaryType='blob';
      socket.onopen=()=>{wsReady=true;wsFailures=0;offline=false;sendNow({type:'control',active:controlling});flushQueue();render()};
      socket.onmessage=e=>{
        if(typeof e.data!=='string'){showFrame(e.data);return}
        let m;try{m=JSON.parse(e.data)}catch{return}
        if(m.type==='status')applyStatus(m);
        else if(m.type==='error'){inputError=m.error||'';if(m.error==='accessibility_permission_missing')state.inputReady=false;render()}
        else if(m.type==='ok'&&inputError&&inputError!=='unauthorized'){inputError='';render()}
      };
      socket.onclose=()=>{
        const wasOpen=wsReady;wsReady=false;if(ws===socket)ws=null;if(closed)return;
        if(!wasOpen&&++wsFailures>=3){startHttp();return}
        offline=true;render();setTimeout(connect,wasOpen?300:800);
      };
    }
    function sendNow(ev){if(wsReady&&ws){ws.send(JSON.stringify({events:[ev]}));return true}return false}

    // Fallback for networks or browsers that block WebSockets: ordered HTTP batches and frame polling.
    let queue=[],sending=false;
    function startHttp(){if(httpMode)return;httpMode=true;refreshStatus();loadFrame()}
    async function refreshStatus(){
      if(closed)return;
      try{
        const r=await fetch(P.api+'/status?'+q,{cache:'no-store'});
        if(r.status===401||r.status===403){inputError='unauthorized';state={active:false};render()}
        else applyStatus(await r.json());
      }catch{offline=true;render()}
      setTimeout(refreshStatus,800);
    }
    function loadFrame(){if(closed)return;frame.onload=()=>setTimeout(loadFrame,30);frame.onerror=()=>setTimeout(loadFrame,700);frame.src=P.api+'/frame?'+q+'&t='+Date.now()}
    async function flushHttp(){
      if(sending||!queue.length)return;sending=true;
      const batch=queue.splice(0,queue.length);
      try{
        const r=await fetch(P.api+'/input?'+q,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({events:batch})});
        let j={};try{j=await r.json()}catch{}
        const prev=inputError;inputError=(!r.ok||j.ok===false)?(j.error||'input_injection_failed'):'';
        if(inputError==='accessibility_permission_missing')state.inputReady=false;
        if(prev!==inputError)render();
      }catch{offline=true;render()}
      sending=false;if(queue.length)flushHttp();
    }
    function flushQueue(){
      if(wsReady&&ws){if(queue.length){ws.send(JSON.stringify({events:queue.splice(0,queue.length)}))}return}
      if(httpMode)flushHttp();
    }
    // Pointer moves are coalesced to one per animation frame; everything else is sent at once, in order.
    let pendingMove=null,moveScheduled=false;
    function send(ev){
      if(ev.type==='move'){pendingMove=ev;if(!moveScheduled){moveScheduled=true;requestAnimationFrame(()=>{moveScheduled=false;if(pendingMove){const m=pendingMove;pendingMove=null;send2(m)}})}return}
      if(pendingMove){const m=pendingMove;pendingMove=null;send2(m)}
      send2(ev);
    }
    function send2(ev){
      const last=queue[queue.length-1];
      if(ev.type==='wheel'&&last&&last.type==='wheel'){last.dx+=ev.dx;last.dy+=ev.dy;last.x=ev.x;last.y=ev.y}
      else queue.push(ev);
      flushQueue();
    }

    // ---------- coordinates ----------
    // Normalized coordinates of the visible image content, excluding the object-fit:contain
    // letterbox (null over the black bars). Client coordinates and the element rect are both CSS
    // pixels, so browser zoom and device pixel ratio cancel out.
    function point(e){
      const r=frame.getBoundingClientRect(),nw=frame.naturalWidth,nh=frame.naturalHeight;
      if(!nw||!nh||!r.width||!r.height)return null;
      const scale=Math.min(r.width/nw,r.height/nh),w=nw*scale,h=nh*scale,left=r.left+(r.width-w)/2,top=r.top+(r.height-h)/2;
      const x=(e.clientX-left)/w,y=(e.clientY-top)/h;
      if(x<0||y<0||x>1||y>1)return null;
      return{x,y};
    }

    // ---------- modifiers: map the controller's keyboard to the remote platform ----------
    function mods(e){
      if(P.platform==='mac')return isMacClient?{meta:e.metaKey,ctrl:e.ctrlKey,alt:e.altKey,shift:e.shiftKey}:{meta:e.ctrlKey,ctrl:false,alt:e.altKey,shift:e.shiftKey};
      return isMacClient?{ctrl:e.metaKey||e.ctrlKey,meta:false,alt:e.altKey,shift:e.shiftKey}:{ctrl:e.ctrlKey,meta:e.metaKey,alt:e.altKey,shift:e.shiftKey};
    }
    function primaryMods(){return P.platform==='mac'?{meta:true}:{ctrl:true}}
    function primaryPressed(e){return(isMacClient?e.metaKey&&!e.ctrlKey:e.ctrlKey&&!e.metaKey)&&!e.altKey}

    // ---------- control state ----------
    function activate(){
      if(controlling||closed||!state.active)return;
      controlling=true;bridge.value='';bridge.focus({preventScroll:true});send({type:'control',active:true});render();
      if(window.isSecureContext&&navigator.clipboard&&navigator.clipboard.readText){navigator.clipboard.readText().then(t=>{if(t)send({type:'clipboard',text:t})}).catch(()=>{})}
    }
    function release(){
      if(!controlling)return;
      const p=lastPointer||{x:0,y:0};
      for(const b of held)send({type:'up',button:b,x:p.x,y:p.y});
      held.clear();suppress=0;controlling=false;send({type:'control',active:false});bridge.blur();render();
    }

    // ---------- mouse ----------
    // Buttons are tracked from the `buttons` bitmask of every pointer and mouse event rather than from
    // pointerdown/pointerup alone: physical touchpad buttons (e.g. ThinkPad TrackPoint keys) and a
    // second button pressed while another is held only show up as a bitmask change.
    const BUTTONS=[[1,'left'],[2,'right'],[4,'middle']];
    let suppress=0,lastClick={button:'',time:0,x:0,y:0,count:0};
    function clickCount(button,e){
      const now=performance.now(),near=Math.abs(e.clientX-lastClick.x)<6&&Math.abs(e.clientY-lastClick.y)<6;
      const count=(lastClick.button===button&&now-lastClick.time<500&&near)?Math.min(lastClick.count+1,3):1;
      lastClick={button,time:now,x:e.clientX,y:e.clientY,count};return count;
    }
    function syncButtons(e){
      if(!controlling)return;
      const mask=(e.buttons|0);suppress&=mask;
      const p=point(e);if(p)lastPointer=p;const at=p||lastPointer;if(!at)return;
      for(const[bit,name]of BUTTONS){
        const pressed=(mask&bit)!==0&&(suppress&bit)===0;
        if(pressed&&!held.has(name)){held.add(name);send(Object.assign({type:'down',button:name,x:at.x,y:at.y,clicks:clickCount(name,e)},mods(e)))}
        else if(!pressed&&held.has(name)){held.delete(name);send(Object.assign({type:'up',button:name,x:at.x,y:at.y,clicks:lastClick.button===name?lastClick.count:1},mods(e)))}
      }
    }
    screen.addEventListener('pointerdown',e=>{
      e.preventDefault();
      if(!controlling){activate();suppress=e.buttons|0;return} // the activating click is not forwarded
      bridge.focus({preventScroll:true});syncButtons(e);
    });
    screen.addEventListener('mousedown',e=>{e.preventDefault();syncButtons(e)});
    screen.addEventListener('pointermove',e=>{
      if(!controlling)return;
      syncButtons(e);
      const p=point(e);if(!p)return;lastPointer=p;
      send(Object.assign({type:'move',x:p.x,y:p.y},mods(e)));
    });
    window.addEventListener('pointerup',syncButtons);
    window.addEventListener('mouseup',syncButtons);
    screen.addEventListener('pointerleave',e=>{if(e.pointerType!=='touch')release()});
    screen.addEventListener('contextmenu',e=>e.preventDefault());
    screen.addEventListener('auxclick',e=>e.preventDefault());
    screen.addEventListener('dragstart',e=>e.preventDefault());
    screen.addEventListener('wheel',e=>{
      if(!controlling)return;e.preventDefault();const p=point(e)||lastPointer;
      const unit=e.deltaMode===1?40:e.deltaMode===2?800:1;
      send(Object.assign({type:'wheel',dx:e.deltaX*unit,dy:e.deltaY*unit},p||{},mods(e)));
    },{passive:false});
    window.addEventListener('blur',release);
    document.addEventListener('visibilitychange',()=>{if(document.hidden)release()});

    // ---------- fullscreen: only the remote screen element ----------
    function isFullscreen(){return(document.fullscreenElement||document.webkitFullscreenElement)===screen}
    async function toggleFullscreen(){
      try{
        if(document.fullscreenElement||document.webkitFullscreenElement)await(document.exitFullscreen||document.webkitExitFullscreen).call(document);
        else{release();await(screen.requestFullscreen||screen.webkitRequestFullscreen).call(screen);if(navigator.keyboard&&navigator.keyboard.lock)navigator.keyboard.lock().catch(()=>{})}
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
      if(e.isComposing||e.key==='Process'||e.keyCode===229||composing)return; // the local IME composes
      if(MOD_CODES.has(e.code))return;
      const altGraph=e.getModifierState&&e.getModifierState('AltGraph');
      if(altGraph&&e.key&&e.key.length===1){e.preventDefault();send({type:'text',text:e.key});return}
      if(primaryPressed(e)&&e.code==='KeyV'){
        // The browser fires a paste event with the local clipboard (works on plain HTTP too).
        clearTimeout(pasteFallback);pasteFallback=setTimeout(()=>send(Object.assign({type:'key',code:'KeyV'},primaryMods())),350);return;
      }
      if(primaryPressed(e)&&(e.code==='KeyC'||e.code==='KeyX')){
        // A previous automatic write was blocked: this key press is a user gesture, so the copy
        // event below can put the remote text on the local clipboard synchronously.
        if(needsGesture&&remoteClip!==null&&Date.now()-remoteClipAt<15000){pendingCopy=remoteClip;needsGesture=false}
        send(Object.assign({type:'key',code:e.code,shift:e.shiftKey},primaryMods()));
        pullClipboard(true);return;
      }
      e.preventDefault();
      const m=mods(e);
      if(e.key&&e.key.length===1&&!m.meta&&!m.ctrl&&e.code!=='Space'){send({type:'text',text:e.key});return}
      send(Object.assign({type:'key',code:e.code,key:e.key},m));
    },true);
    bridge.addEventListener('compositionstart',()=>{composing=true});
    bridge.addEventListener('compositionend',e=>{composing=false;if(controlling&&e.data)send({type:'text',text:e.data});bridge.value=''});
    bridge.addEventListener('input',()=>{if(!composing)bridge.value=''});
    document.addEventListener('paste',e=>{
      if(!controlling)return;clearTimeout(pasteFallback);e.preventDefault();
      const text=(e.clipboardData&&e.clipboardData.getData('text/plain'))||'';
      send(text?{type:'paste',text}:Object.assign({type:'key',code:'KeyV'},primaryMods()));
    });
    document.addEventListener('copy',e=>{
      if(pendingCopy===null)return;
      e.preventDefault();e.clipboardData.setData('text/plain',pendingCopy);
      const t=pendingCopy;pendingCopy=null;if(t===remoteClip)showToast(T.clipboardCopied);
    });
    document.addEventListener('cut',e=>{if(controlling)e.preventDefault()});

    // ---------- clipboard: remote -> this device ----------
    function writeLocal(text){
      if(window.isSecureContext&&navigator.clipboard&&navigator.clipboard.writeText)return navigator.clipboard.writeText(text).then(()=>true,()=>execCopy(text));
      return Promise.resolve(execCopy(text));
    }
    function execCopy(text){
      pendingCopy=text;const active=document.activeElement;let ok=false;
      try{bridge.value=text;bridge.select();ok=document.execCommand('copy')}catch{}
      bridge.value='';if(controlling)bridge.focus({preventScroll:true});else if(active&&active.focus)active.focus();
      if(!ok)pendingCopy=null;return ok;
    }
    async function pullClipboard(waitForChange){if(pulling)return;pulling=true;try{await pullClipboardNow(waitForChange)}finally{pulling=false}}
    async function pullClipboardNow(waitForChange){
      const start=clipSeq,deadline=Date.now()+(waitForChange?1500:1);let data=null;
      do{
        try{const r=await fetch(P.api+'/clipboard?'+q,{cache:'no-store'});if(r.ok)data=await r.json()}catch{}
        if(data&&(!waitForChange||data.seq!==start))break;
        await new Promise(res=>setTimeout(res,100));
      }while(Date.now()<deadline);
      if(!data)return;clipSeq=data.seq;if(!data.text)return;
      remoteClip=data.text;remoteClipAt=Date.now();
      const ok=await writeLocal(data.text);
      if(ok){showToast(T.clipboardCopied);pendingCopy=null;needsGesture=false}
      else{pendingCopy=null;needsGesture=true;showToast(T.clipboardTap,()=>{needsGesture=false;if(execCopy(remoteClip))showToast(T.clipboardCopied)})}
    }

    $('exit').addEventListener('click',async()=>{release();closed=true;try{await fetch(P.api+'/exit?'+q,{method:'POST'})}catch{}if(ws)ws.close();render()});
    render();
    if('WebSocket' in window)connect();else startHttp();
    })();
    </script></body></html>
    """#
}
#endif
