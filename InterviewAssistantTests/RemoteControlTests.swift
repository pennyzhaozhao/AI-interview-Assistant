#if os(macOS)
import XCTest
@testable import InterviewAssistant

final class RemoteControlTests: XCTestCase {
    // The web page sends only the fields an event needs. These used to fail to decode because the
    // synthesized Decodable required every non-optional property, so all input was dropped.
    func testPartialCommandsDecode() throws {
        let key = try JSONDecoder().decode(RemoteInputCommand.self, from: Data(#"{"type":"key","code":"KeyC","meta":true}"#.utf8))
        XCTAssertEqual(key.normalizedType, "key")
        XCTAssertEqual(key.code, "KeyC")
        XCTAssertEqual(key.meta, true)
        XCTAssertNil(key.x)

        let move = try JSONDecoder().decode(RemoteInputCommand.self, from: Data(#"{"type":"move","x":0.25,"y":1}"#.utf8))
        XCTAssertEqual(move.x, 0.25)
        XCTAssertEqual(move.y, 1)
        XCTAssertNil(move.ctrl)
    }

    func testBatchDecoding() throws {
        let body = Data(#"{"events":[{"type":"down","button":"left","x":0.1,"y":0.2},{"type":"up","button":"left","x":0.1,"y":0.2},{"type":"paste","text":"你好"}]}"#.utf8)
        let commands = try RemoteInputCommand.decodeBatch(from: body)
        XCTAssertEqual(commands.map(\.normalizedType), ["down", "up", "paste"])
        XCTAssertEqual(commands.last?.text, "你好")
        XCTAssertEqual(try RemoteInputCommand.decodeBatch(from: Data(#"{"type":"wheel","dy":120}"#.utf8)).count, 1)
        XCTAssertThrowsError(try RemoteInputCommand.decodeBatch(from: Data("not json".utf8)))
    }

    func testClickCountAndControlDecode() throws {
        let commands = try RemoteInputCommand.decodeBatch(from: Data(#"{"events":[{"type":"control","active":true},{"type":"down","button":"right","x":0.5,"y":0.5,"clicks":2}]}"#.utf8))
        XCTAssertEqual(commands.first?.active, true)
        XCTAssertEqual(commands.last?.clicks, 2)
        XCTAssertEqual(commands.last?.button, "right")
    }

    func testWebSocketFramesRoundTrip() {
        for size in [5, 300, 70_000] {
            let payload = Data((0..<size).map { UInt8($0 & 0xFF) })
            var buffer = WebSocketCodec.encode(opcode: 0x2, payload: payload)
            let frame = WebSocketCodec.parse(&buffer)
            XCTAssertEqual(frame?.opcode, 0x2)
            XCTAssertEqual(frame?.payload, payload)
            XCTAssertTrue(buffer.isEmpty)
        }
        // A masked client text frame, delivered in two pieces.
        let text = Data(#"{"events":[]}"#.utf8)
        let mask: [UInt8] = [1, 2, 3, 4]
        var masked = Data([0x81, 0x80 | UInt8(text.count)] + mask)
        masked.append(contentsOf: text.enumerated().map { $0.element ^ mask[$0.offset & 3] })
        var partial = masked.prefix(5)
        XCTAssertNil(WebSocketCodec.parse(&partial))
        var whole = masked
        XCTAssertEqual(WebSocketCodec.parse(&whole)?.payload, text)
    }

    func testKeyCodes() {
        XCTAssertEqual(RemoteKeyMap.keyCode(code: "KeyC", key: nil), 8)
        XCTAssertEqual(RemoteKeyMap.keyCode(code: "KeyV", key: nil), 9)
        XCTAssertEqual(RemoteKeyMap.keyCode(code: "Enter", key: nil), 36)
        XCTAssertEqual(RemoteKeyMap.keyCode(code: "ArrowUp", key: nil), 126)
        XCTAssertEqual(RemoteKeyMap.keyCode(code: nil, key: "Backspace"), 51)
        XCTAssertEqual(RemoteKeyMap.keyCode(code: nil, key: "f5"), 96)
        XCTAssertNil(RemoteKeyMap.keyCode(code: "Unknown", key: "Unknown"))
    }

    @MainActor
    func testDisabledServiceRejectsInputWithExplicitError() {
        let service = MacRemoteDesktopService()
        var command = RemoteInputCommand(type: "move")
        command.x = 0.5
        command.y = 0.5
        XCTAssertEqual(service.apply(command), .remoteControlDisabled)
        XCTAssertEqual(service.apply([command]).error, .remoteControlDisabled)
    }

    func testSystemShortcutsAreReserved() {
        for key in ["Cmd+Shift+Q", "Cmd+Option+Shift+Q", "Cmd+Q", "Cmd+Control+Q", "Cmd+Option+Q", "Cmd+Option+Escape", "Cmd+Tab", "Cmd+Space", "Cmd+Shift+3", "Control+Left"] {
            XCTAssertNotNil(HotkeyManager.reservedReason(key), key)
        }
        for key in ["Cmd+Option+Control+X", "Cmd+Shift+Space", "Cmd+Shift+S", "Cmd+Up", "Cmd+Shift+A", "Cmd+N"] {
            XCTAssertNil(HotkeyManager.reservedReason(key), key)
        }
    }

    func testExitShortcutDefaultIsSafeAndMigrated() {
        let hotkey = PrompterHotkey.exitDualDeviceMode
        XCTAssertEqual(hotkey.defaultKey, "Cmd+Option+Control+X")
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: hotkey.preferenceKey)
        defer {
            if let previous { defaults.set(previous, forKey: hotkey.preferenceKey) } else { defaults.removeObject(forKey: hotkey.preferenceKey) }
        }
        for legacy in ["Cmd+Option+Q", "Cmd+Shift+Q", "Cmd+Shift+Escape"] {
            defaults.set(legacy, forKey: hotkey.preferenceKey)
            XCTAssertEqual(hotkey.currentKey, hotkey.defaultKey, legacy)
        }
        XCTAssertTrue(HotkeyManager.sameCombination("Cmd+Option+Control+X", "Control+Option+Cmd+X"))
    }

    @MainActor
    func testDefaultShortcutsDoNotConflict() {
        for hotkey in PrompterHotkey.allCases {
            let keys = Dictionary(uniqueKeysWithValues: PrompterHotkey.allCases.map { ($0, $0.defaultKey) })
            XCTAssertNil(hotkey.problem(with: hotkey.defaultKey, keys: keys), hotkey.rawValue)
        }
    }
}
#endif
