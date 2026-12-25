import Foundation
import Network
#if os(macOS)
import CryptoKit
#endif
import Observation
#if canImport(Darwin)
import Darwin
#endif

enum DirectorMode: String, Codable, Sendable {
    case ai
    case director
}

enum DirectorConnectionState: Sendable, Equatable {
    case disconnected
    case connecting
    case connected
    case retrying
    case failed
}

struct DirectorPacket: Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case hello, question, answer, mode, snapshot, command
    }

    var kind: Kind
    var questionID: String? = nil
    var question: String? = nil
    var questionTranslation: String? = nil
    var translationSourceLanguage: String? = nil
    var translationTargetLanguage: String? = nil
    var text: String? = nil
    /// Original screenshot payload. Kept separate from OCR text so controllers can
    /// display the exact pixels captured by the Host.
    var imageBase64: String? = nil
    var imageMimeType: String? = nil
    var imageURL: String? = nil
    var imageURLs: [String]? = nil
    var mode: DirectorMode? = nil
    var hostBoardOpen: Bool? = nil
    var audioMode: String? = nil
    var audioSwitching: Bool? = nil
    var isThinking: Bool? = nil
    var verificationProgress: String? = nil
    var createdAt: Date = .now

    static func answer(_ text: String, questionID: String?) -> DirectorPacket {
        DirectorPacket(kind: .answer, questionID: questionID, text: text)
    }
}

@MainActor
@Observable
final class TCPLineConnection {
    enum Mode {
        case sender
        case receiver
    }

    var statusText = "disconnected"
    var isConnected = false
    var state: DirectorConnectionState = .disconnected
    var lastErrorText = ""
    var onLine: ((String) -> Void)?
    var onPacket: ((DirectorPacket) -> Void)?

    var isConnecting: Bool {
        state == .connecting || state == .retrying
    }

    private var connection: NWConnection?
    private var buffer = Data()
    private let port: UInt16
    private var reconnectTask: Task<Void, Never>?
    private var reconnectHost = ""
    private var reconnectMode: Mode = .receiver
    private var allowsReconnect = false

    init(port: UInt16 = 9999) {
        self.port = port
    }

    func connect(host: String, mode: Mode) {
        disconnect()
        let cleanHost = host.sanitizedIPAddressInput
        guard !cleanHost.isEmpty else {
            state = .failed
            statusText = "invalid host"
            lastErrorText = "Enter a valid host IP address"
            return
        }
        let endpoint = NWEndpoint.Host(cleanHost)
        reconnectHost = cleanHost
        reconnectMode = mode
        allowsReconnect = true
        let connection = NWConnection(host: endpoint, port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        self.connection = connection
        state = .connecting
        lastErrorText = ""
        statusText = "连接 \(cleanHost)..."
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.connection === connection else { return }
                switch state {
                case .ready:
                    self.isConnected = true
                    self.state = .connected
                    self.lastErrorText = ""
                    self.statusText = mode == .sender ? "connected" : "IP 接收中"
                    self.receive(on: connection)
                    if mode == .sender {
                        self.send(DirectorPacket(kind: .hello))
                    }
                case .waiting(let error):
                    self.isConnected = false
                    self.state = .connecting
                    self.lastErrorText = error.localizedDescription
                    self.statusText = "waiting"
                case .failed(let error):
                    self.isConnected = false
                    self.state = .retrying
                    self.lastErrorText = error.localizedDescription
                    self.statusText = "retrying"
                    self.scheduleReconnect(host: cleanHost, mode: mode)
                case .cancelled:
                    self.isConnected = false
                    self.state = .disconnected
                default:
                    break
                }
            }
        }
        connection.start(queue: .global(qos: .userInitiated))
    }

    func sendLine(_ text: String) {
        let data = Data((text + "\n").utf8)
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }

    func send(_ packet: DirectorPacket) {
        guard let data = try? JSONEncoder.director.encode(packet),
              let line = String(data: data, encoding: .utf8) else { return }
        sendLine(line)
    }

    func disconnect() {
        allowsReconnect = false
        reconnectTask?.cancel()
        reconnectTask = nil
        connection?.cancel()
        connection = nil
        buffer.removeAll(keepingCapacity: true)
        isConnected = false
        state = .disconnected
        statusText = "disconnected"
        lastErrorText = ""
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, self.connection === connection else { return }
                if let data {
                    self.buffer.append(data)
                    while let range = self.buffer.firstRange(of: Data("\n".utf8)) {
                        let lineData = self.buffer[..<range.lowerBound]
                        self.buffer.removeSubrange(..<range.upperBound)
                        if let line = String(data: lineData, encoding: .utf8), !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            if let data = line.data(using: .utf8),
                               let packet = try? JSONDecoder.director.decode(DirectorPacket.self, from: data) {
                                self.onPacket?(packet)
                            } else {
                                self.onLine?(line)
                            }
                        }
                    }
                }
                if !isComplete, error == nil {
                    self.receive(on: connection)
                } else if self.allowsReconnect, !self.reconnectHost.isEmpty {
                    self.isConnected = false
                    self.state = .retrying
                    self.lastErrorText = error?.localizedDescription ?? "The host closed the connection"
                    self.statusText = "retrying"
                    self.scheduleReconnect(host: self.reconnectHost, mode: self.reconnectMode)
                }
            }
        }
    }

    private func scheduleReconnect(host: String, mode: Mode) {
        guard allowsReconnect else { return }
        state = .retrying
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            await MainActor.run {
                guard let self, self.allowsReconnect else { return }
                self.connect(host: host, mode: mode)
            }
        }
    }
}

@MainActor
@Observable
final class TCPLineServer {
    var statusText = "disconnected"
    var isRunning = false
    var clientCount = 0
    var onPacket: ((DirectorPacket) -> Void)?
    var stateProvider: (() -> DirectorPacket)?

    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private let port: UInt16
    private let advertisesBonjour: Bool
    private var restartTask: Task<Void, Never>?
    private var imagePayloads: [String: (data: Data, mimeType: String)] = [:]
    private var imagePayloadOrder: [String] = []
    #if os(macOS)
    private let remoteDesktop = MacRemoteDesktopService()
    private var remoteToken: String?
    private var remoteSessions: [String: RemoteWebSocketSession] = [:]
    #endif

    init(port: UInt16 = 9999, advertisesBonjour: Bool = true) {
        self.port = port
        self.advertisesBonjour = advertisesBonjour
    }

    func start() {
        stop()
        do {
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = true
            let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
            // Advertising the controller makes macOS request Local Network access
            // consistently. The QR code still connects directly by IP, so Bonjour
            // discovery is an aid rather than a dependency.
            if advertisesBonjour {
                listener.service = NWListener.Service(
                    name: "Jomi Director",
                    type: "_interview-director._tcp"
                )
            }
            self.listener = listener
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                        self.statusText = "listening"
                    case .failed(let error):
                        self.isRunning = false
                        self.statusText = Self.statusDescription(for: error)
                        self.scheduleRestart()
                    case .waiting(let error):
                        self.isRunning = false
                        self.statusText = Self.statusDescription(for: error)
                    case .cancelled:
                        self.isRunning = false
                    default:
                        break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    self?.accept(connection)
                }
            }
            listener.start(queue: .global(qos: .userInitiated))
        } catch {
            statusText = error.localizedDescription
        }
    }

    func sendLine(_ text: String) {
        let data = Data((text + "\n").utf8)
        let liveConnections = connections
        for connection in liveConnections {
            connection.send(content: data, completion: .contentProcessed { _ in })
        }
    }

    func send(_ packet: DirectorPacket) {
        cacheImage(from: packet)
        guard let data = try? JSONEncoder.director.encode(packet),
              let line = String(data: data, encoding: .utf8) else { return }
        sendLine(line)
    }

    #if os(macOS)
    @discardableResult
    func prepareRemoteControl() -> String {
        if let remoteToken { return remoteToken }
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        remoteToken = token
        return token
    }

    var remoteControlURL: String {
        "http://\(LocalNetworkInfo.preferredIPAddress()):\(port)/?remote=1&token=\(prepareRemoteControl())"
    }

    func enableRemoteControl(shareAudio: Bool = false) {
        remoteDesktop.enable(shareAudio: shareAudio)
    }

    /// Stops accepting remote input and frames but keeps the server (and its token) alive.
    func disableRemoteControl() {
        remoteDesktop.disable()
    }

    var isRemoteControlEnabled: Bool { remoteDesktop.isEnabled }
    #endif

    private func cacheImage(from packet: DirectorPacket) {
        guard let id = packet.questionID,
              let encoded = packet.imageBase64,
              let data = Data(base64Encoded: encoded) else { return }
        storeImage(data, id: id, mimeType: packet.imageMimeType ?? "image/jpeg")
    }

    func storeImage(_ data: Data, id: String, mimeType: String) {
        imagePayloads[id] = (data, mimeType)
        imagePayloadOrder.removeAll { $0 == id }
        imagePayloadOrder.append(id)
        while imagePayloadOrder.count > 40 {
            imagePayloads.removeValue(forKey: imagePayloadOrder.removeFirst())
        }
    }

    func stop() {
        restartTask?.cancel()
        restartTask = nil
        listener?.cancel()
        listener = nil
        #if os(macOS)
        // Closing a session calls back into remoteSessionClosed, so iterate over a copy.
        let sessions = Array(remoteSessions.values)
        remoteSessions.removeAll()
        sessions.forEach { $0.close() }
        #endif
        connections.forEach { $0.cancel() }
        connections = []
        clientCount = 0
        isRunning = false
        #if os(macOS)
        remoteDesktop.disable()
        remoteToken = nil
        #endif
    }

    private func scheduleRestart() {
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.start() }
        }
    }

    private static func statusDescription(for error: NWError) -> String {
        if case .posix(let code) = error, code == .EACCES || code == .EPERM {
            return L.t("Local network access is denied. Allow Jomi in System Settings → Privacy & Security → Local Network, then reopen the app.")
        }
        return error.localizedDescription
    }

    private func accept(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            Task { @MainActor in
                guard let self, let connection else { return }
                if case .ready = state {
                    if !self.connections.contains(where: { $0 === connection }) {
                        self.connections.append(connection)
                    }
                    self.clientCount = self.connections.count
                    self.statusText = "listening"
                    self.receiveRequest(on: connection, buffer: Data())
                }
                if case .waiting(let error) = state {
                    self.statusText = Self.statusDescription(for: error)
                }
                if case .cancelled = state {
                    self.connections.removeAll { $0 === connection }
                    self.clientCount = self.connections.count
                }
                if case .failed = state {
                    self.connections.removeAll { $0 === connection }
                    self.clientCount = self.connections.count
                }
            }
        }
        connection.start(queue: .global(qos: .userInitiated))
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self, weak connection] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, let connection else { return }
                var accumulated = buffer
                if let data { accumulated.append(data) }

                if accumulated.starts(with: Data("GET ".utf8)) || accumulated.starts(with: Data("POST ".utf8)) {
                    if self.handleHTTPRequest(accumulated, on: connection) { return }
                } else {
                    while let range = accumulated.firstRange(of: Data("\n".utf8)) {
                        let lineData = accumulated[..<range.lowerBound]
                        accumulated.removeSubrange(..<range.upperBound)
                        if let packet = try? JSONDecoder.director.decode(DirectorPacket.self, from: Data(lineData)) {
                            self.onPacket?(packet)
                        }
                    }
                }

                if !isComplete && error == nil {
                    self.receiveRequest(on: connection, buffer: accumulated)
                }
            }
        }
    }

    private func handleHTTPRequest(_ data: Data, on connection: NWConnection) -> Bool {
        // Parse on bytes: Content-Length counts bytes, and a UTF-8 body (e.g. pasted Chinese text)
        // can be split across TCP reads in the middle of a character.
        guard let headerEnd = data.firstRange(of: Data("\r\n\r\n".utf8)),
              let header = String(data: data[data.startIndex..<headerEnd.lowerBound], encoding: .utf8) else { return false }
        let headerLines = header.components(separatedBy: "\r\n")
        let first = headerLines.first?.split(separator: " ") ?? []
        guard first.count >= 2 else { return false }
        let method = String(first[0])
        let path = String(first[1])
        let contentLength = headerLines.first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces) ?? "0") } ?? 0
        #if os(macOS)
        if method == "GET", path.hasPrefix("/remote/ws") {
            upgradeRemoteWebSocket(path: path, headers: headerLines, leftover: Data(data[headerEnd.upperBound...]), on: connection)
            return true
        }
        #endif
        let bodyBytes = data[headerEnd.upperBound...]
        guard bodyBytes.count >= contentLength else { return false }
        let bodyData = Data(bodyBytes.prefix(contentLength))

        #if os(macOS)
        if handleRemoteRequest(method: method, path: path, body: bodyData, on: connection) { return true }
        #endif

        if method == "GET" && (path == "/" || path.hasPrefix("/?")) {
            sendHTTP(200, contentType: "text/html; charset=utf-8", body: path.contains("companion=1") ? Self.companionWebPage : Self.controllerWebPage, on: connection)
        } else if method == "GET", ["/companion/katex.js", "/companion/read-aloud.js"].contains(path),
                  let url = Bundle.main.url(forResource: path == "/companion/katex.js" ? "katex.min" : "read-aloud",
                                            withExtension: "js", subdirectory: "companion"),
                  let data = try? Data(contentsOf: url) {
            sendHTTPData(200, contentType: "application/javascript; charset=utf-8", body: data, on: connection)
        } else if method == "GET" && path.hasPrefix("/image") {
            let requestedID = path.components(separatedBy: "id=").dropFirst().first?
                .components(separatedBy: "&").first
            let cached = requestedID.flatMap { imagePayloads[$0] }
            let packet = stateProvider?() ?? DirectorPacket(kind: .snapshot)
            let fallbackData = packet.imageBase64.flatMap { Data(base64Encoded: $0) }
            guard let body = cached?.data ?? fallbackData else {
                sendHTTP(404, contentType: "text/plain", body: "Image not found", on: connection)
                return true
            }
            sendHTTPData(200, contentType: cached?.mimeType ?? packet.imageMimeType ?? "image/jpeg", body: body, on: connection)
        } else if method == "GET" && path == "/state" {
            var packet = stateProvider?() ?? DirectorPacket(kind: .snapshot, mode: .director, hostBoardOpen: false)
            // Keep polling responses small and let the browser fetch image bytes separately.
            // This is substantially more reliable on mobile Safari than a large Base64 JSON field.
            if packet.imageBase64 != nil {
                packet.imageURL = "/image?id=\(packet.questionID ?? "latest")"
                packet.imageBase64 = nil
            }
            let payload = (try? JSONEncoder.director.encode(packet)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            sendHTTP(200, contentType: "application/json", body: payload, on: connection)
        } else if method == "POST" && path == "/send" {
            // Browser commands have no timestamp. Native director packets retain their
            // existing wire format, including dates supplied by the controller.
            let command = try? JSONDecoder().decode(BrowserCommand.self, from: bodyData)
            let packet = (try? JSONDecoder.director.decode(DirectorPacket.self, from: bodyData))
                ?? command.flatMap { $0.kind == "command" ? DirectorPacket(kind: .command, text: $0.text) : nil }
            guard let packet else {
                sendHTTP(400, contentType: "application/json", body: "{\"ok\":false}", on: connection)
                return true
            }
            let handler = onPacket
            sendHTTP(200, contentType: "application/json", body: "{\"ok\":true}", on: connection)
            handler?(packet)
        } else {
            sendHTTP(404, contentType: "text/plain", body: "Not found", on: connection)
        }
        return true
    }

    private struct BrowserCommand: Decodable {
        let kind: String
        let text: String
    }

    #if os(macOS)
    /// Routes of the remote-control web page. Every failure returns an explicit JSON error code so
    /// the page can tell the user what is wrong instead of silently dropping input.
    private func handleRemoteRequest(method: String, path: String, body: Data, on connection: NWConnection) -> Bool {
        let route = path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? path
        if method == "GET" && (route == "/" || route.isEmpty) && path.contains("remote=1") {
            guard remoteAuthorized(path) else {
                sendHTTP(403, contentType: "text/plain; charset=utf-8", body: "Invalid or expired remote-control link", on: connection)
                return true
            }
            sendHTTP(200, contentType: "text/html; charset=utf-8", body: MacRemoteDesktopService.webPage(token: remoteToken ?? "", chinese: AppLanguage.current == .chinese), on: connection)
            return true
        }
        guard route.hasPrefix("/remote/") else { return false }
        guard remoteAuthorized(path) else {
            sendJSON(RemoteInputError.unauthorized.httpStatus, ["ok": false, "error": RemoteInputError.unauthorized.rawValue], on: connection)
            return true
        }
        switch (method, route) {
        case ("GET", "/remote/status"):
            sendJSON(200, remoteStatus(), on: connection)
        case ("GET", "/remote/frame"):
            Task { @MainActor [weak self, weak connection] in
                guard let self, let connection else { return }
                do {
                    let jpeg = try await self.remoteDesktop.captureJPEG()
                    self.sendHTTPData(200, contentType: "image/jpeg", body: jpeg, on: connection)
                } catch let error as RemoteDesktopError {
                    self.sendJSON(error == .notEnabled ? 409 : 503, ["ok": false, "error": error.code], on: connection)
                } catch {
                    self.sendJSON(503, ["ok": false, "error": "capture_failed", "message": error.localizedDescription], on: connection)
                }
            }
        case ("GET", "/remote/clipboard"):
            guard remoteDesktop.isEnabled else {
                sendJSON(409, ["ok": false, "error": RemoteInputError.remoteControlDisabled.rawValue], on: connection)
                return true
            }
            sendJSON(200, ["ok": true, "text": remoteDesktop.clipboardText(), "seq": remoteDesktop.clipboardChangeCount], on: connection)
        case ("POST", "/remote/input"):
            guard let commands = try? RemoteInputCommand.decodeBatch(from: body), !commands.isEmpty else {
                NSLog("[RemoteDesktop] invalid input body bytes=%d", body.count)
                sendJSON(400, ["ok": false, "error": RemoteInputError.invalidCommand.rawValue], on: connection)
                return true
            }
            let result = applyRemoteInput(commands, viewerID: "http")
            if let error = result.error {
                sendJSON(error.httpStatus, ["ok": false, "error": error.rawValue, "processed": result.processed], on: connection)
            } else {
                sendJSON(200, ["ok": true, "processed": result.processed], on: connection)
            }
        case ("POST", "/remote/exit"):
            onPacket?(DirectorPacket(kind: .command, text: "session:exit"))
            sendJSON(200, ["ok": true], on: connection)
        default:
            sendJSON(404, ["ok": false, "error": "not_found"], on: connection)
        }
        return true
    }

    func ensureRemoteStreaming() { remoteDesktop.ensureStreaming() }

    func remoteKeyframe() async throws -> Data { try await remoteDesktop.captureJPEG() }

    /// Shared by `/remote/status` and the WebSocket status messages.
    func remoteStatus() -> [String: Any] {
        let displays = remoteDesktop.displays.map { ["index": $0.index, "width": $0.width, "height": $0.height, "main": $0.main] as [String: Any] }
        return [
            "type": "status",
            "platform": "mac",
            "active": remoteDesktop.isEnabled,
            "controlEnabled": remoteDesktop.isEnabled,
            "inputReady": remoteDesktop.canControlInput,
            "accessibility": MacRemoteDesktopService.accessibilityGranted,
            "screenRecording": MacRemoteDesktopService.screenRecordingGranted,
            "shareAudio": remoteDesktop.shareAudio,
            "displays": displays,
            "display": remoteDesktop.selectedDisplayIndex,
            "clipboardSeq": remoteDesktop.clipboardChangeCount,
            "appPath": MacRemoteDesktopService.appPath,
            "adHocSigned": MacRemoteDesktopService.isAdHocSigned
        ]
    }

    /// Applies input from one viewer. `control` events are handled here because they need to know
    /// which viewer sent them (the pointer is hidden from the stream while anyone controls).
    func applyRemoteInput(_ commands: [RemoteInputCommand], viewerID: String) -> (processed: Int, error: RemoteInputError?) {
        var processed = 0
        var batch: [RemoteInputCommand] = []
        func flush() -> RemoteInputError? {
            guard !batch.isEmpty else { return nil }
            let result = remoteDesktop.apply(batch)
            processed += result.processed
            batch.removeAll()
            return result.error
        }
        for command in commands {
            if command.normalizedType == "control" {
                if let error = flush() { return (processed, error) }
                guard remoteDesktop.isEnabled else { return (processed, .remoteControlDisabled) }
                remoteDesktop.setControlling(command.active == true, id: viewerID)
                if command.active != true { remoteDesktop.releaseHeldInput() }
                processed += 1
            } else {
                batch.append(command)
            }
        }
        if let error = flush() { return (processed, error) }
        return (processed, nil)
    }

    private func upgradeRemoteWebSocket(path: String, headers: [String], leftover: Data, on connection: NWConnection) {
        guard remoteAuthorized(path) else {
            sendJSON(RemoteInputError.unauthorized.httpStatus, ["ok": false, "error": RemoteInputError.unauthorized.rawValue], on: connection)
            return
        }
        let key = headers.dropFirst().first { $0.lowercased().hasPrefix("sec-websocket-key:") }?
            .split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces)
        guard let key, !key.isEmpty else {
            sendJSON(400, ["ok": false, "error": "websocket_required"], on: connection)
            return
        }
        let accept = Data(Insecure.SHA1.hash(data: Data((key + WebSocketCodec.acceptGUID).utf8))).base64EncodedString()
        let response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
        // A WebSocket must not receive the director line protocol broadcast by sendLine.
        connections.removeAll { $0 === connection }
        clientCount = connections.count
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in })
        let session = RemoteWebSocketSession(connection: connection, server: self, streamer: remoteDesktop.streamer)
        remoteSessions[session.id] = session
        remoteDesktop.viewerConnected()
        session.start(leftover: leftover)
    }

    func remoteSessionClosed(_ id: String) {
        guard remoteSessions.removeValue(forKey: id) != nil else { return }
        remoteDesktop.viewerDisconnected(id: id)
    }

    func remoteExitRequested() {
        onPacket?(DirectorPacket(kind: .command, text: "session:exit"))
    }

    private func sendJSON(_ status: Int, _ object: [String: Any], on connection: NWConnection) {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        sendHTTPData(status, contentType: "application/json; charset=utf-8", body: data, on: connection)
    }

    private func remoteAuthorized(_ path: String) -> Bool {
        guard let remoteToken, let supplied = queryValue("token", in: path) else { return false }
        return supplied == remoteToken
    }

    private func queryValue(_ name: String, in path: String) -> String? {
        guard let query = path.split(separator: "?", maxSplits: 1).dropFirst().first else { return nil }
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.first == Substring(name), parts.count == 2 {
                return String(parts[1]).removingPercentEncoding ?? String(parts[1])
            }
        }
        return nil
    }
    #endif

    private func sendHTTP(_ status: Int, contentType: String, body: String, on connection: NWConnection) {
        sendHTTPData(status, contentType: contentType, body: Data(body.utf8), on: connection)
    }

    private func sendHTTPData(_ status: Int, contentType: String, body bodyData: Data, on connection: NWConnection) {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 403: reason = "Forbidden"
        case 409: reason = "Conflict"
        case 500: reason = "Internal Server Error"
        case 503: reason = "Service Unavailable"
        default: reason = "Not Found"
        }
        let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(contentType)\r\nContent-Length: \(bodyData.count)\r\nAccess-Control-Allow-Origin: *\r\nCache-Control: no-store, no-cache, must-revalidate\r\nPragma: no-cache\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(bodyData)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }

    private static let controllerWebPageEnglish = """
    <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"><title>Director Mode</title>
    <style>*{box-sizing:border-box}body{margin:0;background:#f7f8fb;color:#111;font:16px -apple-system,BlinkMacSystemFont,sans-serif}.wrap{max-width:760px;margin:auto;padding:24px}h1{font-size:34px}.status{color:#ef3434;font-weight:700}.card{background:#fff;border-radius:16px;padding:20px;margin:16px 0;box-shadow:0 8px 30px #0000000d}.q{min-height:110px;font-size:20px;white-space:pre-wrap}.shot{display:block;width:100%;max-height:58vh;object-fit:contain;border-radius:12px;background:#111;cursor:zoom-in}.nav{display:flex;justify-content:space-between;align-items:center}textarea{width:100%;min-height:180px;border:1px solid #ddd;border-radius:12px;padding:14px;font:16px ui-monospace,monospace}button{border:0;border-radius:10px;background:#111;color:#fff;padding:12px 22px;font-weight:700}.muted{color:#777;font-size:13px}.lightbox{position:fixed;inset:0;background:#000d;display:none;align-items:center;justify-content:center;padding:20px;z-index:20;cursor:zoom-out}.lightbox.open{display:flex}.lightbox img{max-width:100%;max-height:100%;object-fit:contain}</style></head>
    <body><main class="wrap"><h1>Director Mode</h1><div id="status" class="status">Connecting…</div><section class="card"><div class="nav"><button onclick="move(-1)">‹</button><b>Question</b><button onclick="move(1)">›</button></div><div id="question" class="q"></div><div id="count" class="muted"></div></section><section class="card"><textarea id="answer" placeholder="Send Markdown content…"></textarea><div class="nav"><span class="muted">Markdown supported</span><button onclick="sendAnswer()">Send</button></div></section></main><div id="lightbox" class="lightbox" onclick="closeImage()"><img id="fullImage" alt="Screenshot"></div>
    <script>let history=[],index=-1,last='',mode='director',boardOpen=false;async function refresh(){try{let s=await(await fetch('/state',{cache:'no-store'})).json();mode=s.mode||'director';boardOpen=s.hostBoardOpen===true;document.getElementById('status').textContent=boardOpen?(mode==='ai'?'Host opened the prompt board · AI mode':'Host opened the prompt board · Director mode'):'Host closed the prompt board';if(s.questionID&&s.questionID!==last){last=s.questionID;history.push({id:s.questionID,text:s.text||'',imageBase64:s.imageBase64||'',imageMimeType:s.imageMimeType||'image/jpeg',imageURL:s.imageURL||''});index=history.length-1;render()}}catch(e){document.getElementById('status').textContent='Disconnected'}}function imageSource(q){if(q?.imageURL)return q.imageURL+'&v='+encodeURIComponent(q.id);return q?.imageBase64?`data:${q.imageMimeType};base64,${q.imageBase64}`:''}function render(){let q=history[index],box=document.getElementById('question'),src=imageSource(q);box.replaceChildren();if(src){let img=document.createElement('img');img.className='shot';img.alt='Screenshot';img.src=src;img.onclick=()=>openImage(img.src);img.onerror=()=>{box.textContent=q?.text||'Screenshot failed to load'};box.appendChild(img)}else{box.textContent=q?.text||''}document.getElementById('count').textContent=history.length?`${index+1} / ${history.length}`:''}function openImage(src){document.getElementById('fullImage').src=src;document.getElementById('lightbox').classList.add('open')}function closeImage(){document.getElementById('lightbox').classList.remove('open')}function move(n){index=Math.max(0,Math.min(history.length-1,index+n));render()}async function sendAnswer(){if(!boardOpen){alert('Host closed the prompt board');return}if(mode==='ai'){alert('Host is in AI mode');return}let q=history[index],v=document.getElementById('answer').value.trim();if(!v)return;let d=new Date().toISOString().split('.')[0]+'Z';await fetch('/send',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({kind:'answer',questionID:q?.id,text:v,createdAt:d})});document.getElementById('answer').value=''}setInterval(refresh,800);refresh()</script></body></html>
    """

    private static var companionWebPage: String {
        let chinese = AppLanguage.current == .chinese
        return #"""
        <!doctype html>
        <html lang="\#(chinese ? "zh-CN" : "en")">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\#(chinese ? "双机位助手" : "Companion Display")</title>
        <style>
        *{box-sizing:border-box}
        [hidden]{display:none!important}
        body{margin:0;background:#f5f7fc;color:#152038;font:16px -apple-system,BlinkMacSystemFont,sans-serif}
        main{max-width:920px;margin:auto;padding:18px}
        header{display:flex;justify-content:space-between;align-items:center;gap:10px}
        #status{color:#168755;background:#e8f8ef;border-radius:999px;padding:7px 12px;font-weight:700}
        .card{background:#fff;border:1px solid #e1e7f1;border-radius:22px;padding:22px;margin:16px 0;box-shadow:0 12px 36px #20345b12}
        .label{color:#71809a;font-size:12px;font-weight:800;letter-spacing:.08em;margin-bottom:10px}
        #question,#answer{font-size:18px;line-height:1.62;overflow-wrap:anywhere}
        #question{white-space:pre-wrap}
        .question-card{padding:12px 16px}
        #question{max-height:4.8em;overflow:auto;font-size:15px}
        .shots{display:flex;gap:8px;overflow-x:auto;scroll-snap-type:x proximity}
        .shots button{flex:none;padding:0;border:1px solid #e1e7f1;border-radius:8px;background:#f5f7fc;overflow:hidden;scroll-snap-align:start}
        .shots img{display:block;width:clamp(96px,25vw,168px);height:82px;object-fit:contain}
        dialog{border:0;border-radius:12px;max-width:94vw;padding:8px}
        dialog::backdrop{background:#000b}
        dialog img{display:block;max-width:90vw;max-height:85vh;object-fit:contain}
        .math-display{display:block;overflow-x:auto;padding:4px 0}
        #thinking summary{display:flex;align-items:center;gap:8px;cursor:pointer;font-size:16px;font-weight:600;list-style:none}
        #thinking summary::-webkit-details-marker{display:none}
        #thinking summary:after{content:"";width:7px;height:7px;border:solid currentColor;border-width:0 1.5px 1.5px 0;transform:rotate(45deg)}
        #thinking[open] summary:after{transform:rotate(225deg)}
        #thinking .wheel{width:18px;height:18px;color:#526782;animation:spin 1s steps(8) infinite}
        #thinking-progress{white-space:pre-wrap;overflow-wrap:anywhere;max-height:46vh;overflow:auto;font-family:ui-monospace,monospace;font-size:13px;font-weight:400;line-height:1.65;color:#71809a;margin:6px 0 0 26px}
        #thinking svg{display:block;width:100%;height:100%}
        .read-aloud-controls{position:sticky;top:0;z-index:4;display:flex;align-items:center;flex-wrap:wrap;gap:8px;padding:6px 0;margin:4px 0 12px;background:#fff;border-bottom:1px solid #e1e7f1}
        .read-aloud-controls button{min-height:36px;padding:5px 10px;border:1px solid #e1e7f1;border-radius:9px;background:#f4f7fc;color:#2e3036;font:inherit;font-size:13px;cursor:default}
        .question-translation{font-size:14px;line-height:1.45;color:#526782;margin-top:5px;overflow-wrap:anywhere}
        .translation-options{margin-top:8px;color:#526782;font-size:13px}
        .translation-options summary{width:fit-content;cursor:pointer}
        .translation-options>div{display:flex;align-items:end;flex-wrap:wrap;gap:8px;margin-top:8px}
        .translation-options label{display:grid;gap:3px}
        .translation-options select,.translation-options button{font:inherit;border:1px solid #e1e7f1;border-radius:7px;padding:5px;background:#f4f7fc;color:#152038}
        .translation-options button:disabled{opacity:.45}
        .read-aloud-controls button:disabled{opacity:.45}
        .read-aloud-controls svg{width:23px;height:23px;vertical-align:middle}
        .read-aloud-controls small{color:#56667e}
        .read-aloud-focus{padding:8px 10px;margin-bottom:8px;border-radius:8px;background:#fff0ad;color:#221d0b}
        ::highlight(spoken-answer-sentence){background:#fff0ad;color:#805000}
        #answer{touch-action:manipulation}
        @keyframes spin{to{transform:rotate(360deg)}}
        @media(prefers-reduced-motion:reduce){#thinking .wheel{animation:none}}
        .code-card{position:relative;margin:14px 0;border:1px solid #e4e4e4;border-radius:22px;background:white;overflow:hidden}
        .code-scroll{overflow-x:auto;padding:48px 18px 18px}
        .code-scroll pre{margin:0;width:max-content;min-width:100%;font:13px/21px ui-monospace,SFMono-Regular,Menlo,monospace;color:#222;white-space:pre;tab-size:4}
        .line-no{display:inline-block;width:28px;margin-right:16px;text-align:right;color:#757575;user-select:none;-webkit-user-select:none}
        .keyword{color:#ae332a}.string{color:#096a98}.number{color:#235da8}.comment{color:#686f79}
        .copy-code{position:absolute;right:14px;top:14px;width:34px;height:34px;border:0;border-radius:8px;background:#fffffff5;color:#62666e;font-size:20px}
        .copy-code svg{width:19px;height:19px;vertical-align:middle}
        .copy-code.copied{color:#168755}
        #answer :not(pre)>code{font-family:ui-monospace,monospace;background:#eef2f8;padding:2px 5px;border-radius:5px}
        .modes{display:grid;grid-template-columns:repeat(3,1fr);gap:9px}
        button{cursor:pointer}
        .modes button,#end{border:0;border-radius:13px;padding:13px;background:#edf2fb;color:#43516a;font-weight:700}
        .modes button[aria-pressed=true]{background:#326cff;color:#fff}
        .modes button:disabled,#end:disabled{opacity:.55}
        #end{width:100%;background:#feecef;color:#c83c4c}
        </style>
        </head>
        <body><main>
        <header><h2>\#(chinese ? "双机位助手" : "Companion Display")</h2><span id="status" role="status"></span></header>
        <section class="card question-card"><div class="label">\#(chinese ? "题目" : "QUESTION")</div>
        <div id="shots" class="shots" hidden></div><div id="question"></div><div id="question-translation" class="question-translation" lang="zh-CN" hidden></div>
        <details id="translation-options" class="translation-options" hidden><summary></summary><div>
        <label><span></span><select id="translation-source"></select></label>
        <label><span></span><select id="translation-target"></select></label>
        <button id="translation-apply" type="button"></button><small id="translation-status" role="status"></small>
        </div></details>
        </section>
        <section class="card"><div class="label">\#(chinese ? "回答" : "ANSWER")</div><details id="thinking" hidden open><summary><span class="wheel"><svg aria-hidden="true" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="M12 6.25L12 2"/><path opacity=".87" d="M16.066 7.934L19.071 4.929"/><path opacity=".75" d="M17.75 12L22 12"/><path opacity=".63" d="M16.066 16.066L19.071 19.071"/><path opacity=".51" d="M12 17.75L12 22"/><path opacity=".39" d="M7.934 16.066L4.929 19.071"/><path opacity=".27" d="M6.25 12L2 12"/><path opacity=".15" d="M7.934 7.934L4.929 4.929"/></svg></span><span>\#(chinese ? "正在思考" : "Thinking")</span></summary><div id="thinking-progress" role="status"></div></details><div id="answer"></div></section>
        <section class="card modes">
        <button id="muted">\#(chinese ? "静音" : "Muted")</button>
        <button id="system">\#(chinese ? "系统声音" : "System Audio")</button>
        <button id="microphone">\#(chinese ? "麦克风" : "Microphone")</button>
        </section>
        <button id="end">\#(chinese ? "结束面试" : "End Interview")</button>
        </main>
        <dialog id="image-preview"><img id="full-shot" alt=""></dialog>
        <script src="/companion/katex.js"></script>
        <script src="/companion/read-aloud.js"></script>
        <script>
        const zh = document.documentElement.lang === 'zh-CN';
        const get = id => document.getElementById(id);
        function bindTranslationOptions() {
          const options = get('translation-options');
          const source = get('translation-source'), target = get('translation-target');
          const apply = get('translation-apply'), status = get('translation-status');
          options.querySelector('summary').textContent = zh ? '问题翻译' : 'Question translation';
          source.previousElementSibling.textContent = zh ? '原语言' : 'Source language';
          target.previousElementSibling.textContent = zh ? '译成' : 'Target language';
          apply.textContent = zh ? '应用' : 'Apply';
          const languages = [
            ['auto','自动识别','Auto-detect'], ['en','英文','English'], ['zh-Hans','简体中文','Simplified Chinese'],
            ['zh-Hant','繁体中文','Traditional Chinese'], ['ja','日语','Japanese'], ['ko','韩语','Korean'],
            ['fr','法语','French'], ['de','德语','German'], ['es','西班牙语','Spanish']
          ];
          for (const [id, chinese, english] of languages) {
            if (['auto','en','zh-Hans'].includes(id)) source.add(new Option(zh ? chinese : english, id));
            if (id !== 'auto') target.add(new Option(zh ? chinese : english, id));
          }
          let dirty = false, submitting = false, saved = '';
          function updateButton() {
            apply.disabled = submitting || !dirty || source.value === target.value;
            status.textContent = source.value === target.value ? (zh ? '请选择不同的语言' : 'Choose two different languages') : '';
          }
          source.onchange = target.onchange = () => { dirty = true; updateButton(); };
          apply.onclick = async () => {
            submitting = true;
            const pair = source.value + ':' + target.value;
            updateButton();
            try {
              await command('translation:' + pair);
              saved = pair;
              dirty = false;
              options.open = false;
            } catch {
              status.textContent = zh ? '未能保存，请重试' : 'Could not save. Try again.';
            } finally {
              submitting = false;
              apply.disabled = !dirty || source.value === target.value;
            }
          };
          return state => {
            const from = state.translationSourceLanguage, to = state.translationTargetLanguage;
            options.hidden = !(state.hostBoardOpen && from && to);
            if (options.hidden) { dirty = false; options.open = false; saved = ''; return; }
            if (!dirty && !submitting && saved !== from + ':' + to) {
              source.value = from;
              target.value = to;
              saved = from + ':' + to;
              updateButton();
            }
          };
        }
        const updateTranslationOptions = bindTranslationOptions();
        const readAloud = window.createAnswerReadAloud?.(get('answer'), zh);
        const buttons = [...document.querySelectorAll('.modes button')];
        const escapeHTML = value => value.replace(/[&<>]/g, ch => ({'&':'&amp;','<':'&lt;','>':'&gt;'}[ch]));
        const COPY='<svg viewBox="0 0 24 24" fill="none"><path d="M3 7.5C3 4.9 4.9 3 7.5 3h3C13.1 3 15 4.9 15 7.5v3c0 2.6-1.9 4.5-4.5 4.5h-3C4.9 15 3 13.1 3 10.5zM9 13.5C9 10.9 10.9 9 13.5 9h3c2.6 0 4.5 1.9 4.5 4.5v3c0 2.6-1.9 4.5-4.5 4.5h-3C10.9 21 9 19.1 9 16.5z" stroke="currentColor" stroke-width="1.75" stroke-linejoin="round"/></svg>',OK='<svg viewBox="0 0 24 24" fill="none"><path d="M3 10.98C3 9.35 3.35 9 4.98 9h1.79c.9 0 1.06-.16 1.78-1.1l1.97-3.98c.16-.32.58-1.17 1.36-1.48.77-.32 1.66 0 2 .12 1.13.4 1.48 1.06 1.36 2.14l-.28 2.71C14.85 8.57 15.18 9 16.39 9h.38c3.87 0 4.46 1.21 3.9 4.62l-.51 3.08C19.7 19.42 18.99 20 16.25 20H4.98C3.35 20 3 19.65 3 18.02zM8 9v11" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"/></svg>';
        let lastAnswer, active = false, ended = false, pending = null, noticeUntil = 0;

        let currentImages = [];
        function showQuestion(state) {
          const urls = state.imageURLs || (state.imageURL ? [state.imageURL] : []);
          const gallery = get('shots'), question = get('question');
          if (urls.length !== currentImages.length || urls.some((url, i) => url !== currentImages[i])) {
            currentImages = urls;
            gallery.replaceChildren(...urls.map((url, i) => {
              const button = document.createElement('button');
              const image = document.createElement('img');
              image.alt = (zh ? '查看截图 ' : 'View screenshot ') + (i + 1);
              image.src = url;
              button.append(image);
              button.onclick = () => {
                get('full-shot').src = url;
                get('image-preview').showModal();
              };
              return button;
            }));
          }
          gallery.hidden = urls.length === 0;
          question.hidden = urls.length > 0;
          question.textContent = state.question || (zh ? '等待识别题目…' : 'Waiting for the question…');
          const translation = get('question-translation');
          translation.textContent = state.questionTranslation || '';
          translation.lang = state.translationTargetLanguage || '';
          translation.hidden = urls.length > 0 || !translation.textContent;
        }
        get('image-preview').onclick = () => get('image-preview').close();

        function renderProse(value) {
          const fragments = [];
          // Store inline code and formulas before applying Markdown formatting.
          const tokens = /`[^`\n]+`|\\\[([\s\S]+?)\\\]|\\\((.+?)\\\)|\$\$([\s\S]+?)\$\$|(?<![\\$])\$(?![\s$])([^$\n]+?)\$(?![\d$])|\\begin\{([A-Za-z]+\*?)\}[\s\S]*?\\end\{\5\}/g;
          const marked = value.replace(tokens, (raw, bracket, paren, dollarBlock, dollarInline, environment) => {
            const source = bracket ?? paren ?? dollarBlock ?? dollarInline ?? (environment ? raw : undefined);
            let html = '<code>' + escapeHTML(raw.slice(1, -1)) + '</code>';
            if (source !== undefined) {
              const displayMode = bracket !== undefined || dollarBlock !== undefined || !!environment;
              html = '<span class="formula-source">' + escapeHTML(raw) + '</span>';
              if (window.katex) {
                try {
                  const math = window.katex.renderToString(source, {output:'mathml', displayMode, throwOnError:true, trust:false, maxExpand:500});
                  html = displayMode ? '<span class="math-display">' + math + '</span>' : math;
                } catch {}
              }
            }
            const index = fragments.push(html) - 1;
            return '\u0001' + index + '\u0002';
          });
          return escapeHTML(marked)
            .replace(/\*\*([^*]+)\*\*/g,'<strong>        </strong>')
            .replace(/^### (.+)$/gm,'<h3>        </h3>')
            .replace(/^## (.+)$/gm,'<h2>        </h2>')
            .replace(/^# (.+)$/gm,'<h1>        </h1>')
            .replace(/^[-*] (.+)$/gm,'•         ')
            .replace(/\n{3,}/g,'\n\n').replace(/\n/g,'<br>')
            .replace(/\u0001(\d+)\u0002/g, (raw, i) => fragments[i] ?? raw);
        }

        function highlight(line) {
          const tokens = /("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')|(\/\/.*|#.*)|\b(class|def|func|return|if|else|elif|for|while|let|var|public|private|static|import|from|in|try|catch|throw|throws|new|const|int|double|float|bool|void|true|false|null|None|self|this)\b|\b(\d+(?:\.\d+)?)\b/g;
          let result = '', offset = 0;
          for (const match of line.matchAll(tokens)) {
            const style = match[1] ? 'string' : match[2] ? 'comment' : match[3] ? 'keyword' : 'number';
            result += escapeHTML(line.slice(offset, match.index)) + '<span class="' + style + '">' + escapeHTML(match[0]) + '</span>';
            offset = match.index + match[0].length;
          }
          return result + escapeHTML(line.slice(offset));
        }

        function renderAnswer(value, canRead) {
          if (value === lastAnswer) return;
          lastAnswer = value;
          const answer = get('answer');
          const positions = [...answer.querySelectorAll('.code-scroll')].map(el => [el.scrollLeft, el.scrollTop]);
          const fragment = document.createDocumentFragment();
          let prose = [], code = [], fence = null;
          function flushProse() {
            const div = document.createElement('div');
            div.innerHTML = renderProse(prose.join('\n'));
            if (prose.length) fragment.append(div);
            prose = [];
          }
          function flushCode() {
            const card = document.createElement('div');
            card.className = 'code-card';
            card.innerHTML = '<div class="code-scroll" tabindex="0"><pre></pre></div><button class="copy-code"></button>';
            card.querySelector('pre').innerHTML = code.map((line, i) =>
              '<span class="line-no" aria-hidden="true">' + (i+1) + '</span>' + highlight(line)).join('\n');
            const button = card.querySelector('button');
            const original = code.join('\n');
            button.innerHTML = COPY;
            button.setAttribute('aria-label', zh ? '复制代码' : 'Copy code');
            button.onclick = () => copyCode(original, button);
            fragment.append(card);
            code = [];
          }
          for (const line of value.replace(/\r\n?/g, '\n').split('\n')) {
            const marker = line.trimStart().match(/^(```+|~~~+)(.*)$/);
            if (!fence && marker) {
              flushProse();
              fence = marker[1];
            } else if (fence && marker && marker[1][0] === fence[0] &&
                       marker[1].length >= fence.length && !marker[2].trim()) {
              flushCode();
              fence = null;
            } else {
              (fence ? code : prose).push(line);
            }
          }
          if (fence) flushCode(); else flushProse();
          answer.replaceChildren(fragment);
          readAloud?.update(canRead);
          answer.querySelectorAll('.code-scroll').forEach((el, i) => {
            if (positions[i]) [el.scrollLeft, el.scrollTop] = positions[i];
          });
        }

        async function copyCode(value, button) {
          let copied = false;
          if (navigator.clipboard && window.isSecureContext) {
            try { await navigator.clipboard.writeText(value); copied = true; } catch {}
          } else {
            const field = document.createElement('textarea');
            field.value = value;
            field.style.cssText = 'position:fixed;left:0;top:0;opacity:0;font-size:16px';
            field.readOnly = true;
            document.body.append(field);
            field.select();
            field.setSelectionRange(0, value.length);
            try { copied = document.execCommand('copy'); } catch {}
            field.remove();
          }
          if (!copied) return;
          button.innerHTML = OK;
          button.classList.add('copied');
          setTimeout(() => { button.innerHTML = COPY; button.classList.remove('copied'); }, 1600);
        }

        const setStatus = value => { get('status').textContent = value; };
        function drawControls(mode) {
          buttons.forEach(button => {
            button.disabled = !active || pending !== null || ended;
            button.setAttribute('aria-pressed', String(button.id === (pending || mode)));
          });
          get('end').disabled = !active || ended;
        }

        async function command(text) {
          const response = await fetch('/send', {
            method:'POST', headers:{'Content-Type':'application/json'},
            body:JSON.stringify({kind:'command',text})
          });
          if (!response.ok) throw Error(response.status);
        }

        async function refresh() {
          if (ended) return;
          try {
            const response = await fetch('/state', {cache:'no-store'});
            if (!response.ok) throw Error(response.status);
            const state = await response.json();
            if (ended) return;
            active = state.hostBoardOpen === true;
            showQuestion(state);
            updateTranslationOptions(state);
            const thinking = get('thinking');
            if (state.isThinking && thinking.hidden) {
              thinking.open = true;
              thinking.dataset.started = Date.now();
            }
            thinking.hidden = !state.isThinking;
            if (state.isThinking) {
              const seconds = Math.floor((Date.now() - Number(thinking.dataset.started)) / 1000);
              const line = state.verificationProgress || (zh ? '正在准备回答' : 'Preparing answer');
              get('thinking-progress').textContent = line + ' · ' + seconds + (zh ? ' 秒' : 's');
            }
            renderAnswer(state.isThinking ? '' : (state.text || (zh ? '等待 AI 回答…' : 'Waiting for the AI answer…')), active && !state.isThinking && !!state.text);
            const mode = state.audioMode || 'muted';
            if (pending === mode && !state.audioSwitching) { pending = null; noticeUntil = 0; }
            if (pending && Date.now() > noticeUntil) {
              pending = null;
              noticeUntil = Date.now() + 3000;
              setStatus(zh ? '音频切换未完成，请检查电脑权限' : 'Audio did not switch. Check permissions on the computer.');
            }
            drawControls(mode);
            if (pending) setStatus(zh ? '正在切换音频…' : 'Switching audio…');
            else if (Date.now() >= noticeUntil) setStatus(active ? (zh ? '正在面试中' : 'Interview in progress') :
              (zh ? '等待电脑开始面试…' : 'Waiting for the computer to start…'));
          } catch {
            active = false;
            readAloud?.stop();
            drawControls('muted');
            if (!ended) setStatus(zh ? '连接已断开' : 'Offline');
          } finally {
            if (!ended) setTimeout(refresh, 500);
          }
        }
        buttons.forEach(button => button.onclick = async () => {
          pending = button.id;
          noticeUntil = Date.now() + 15000;
          drawControls(button.id);
          try { await command('audio:' + button.id); }
          catch {
            pending = null;
            noticeUntil = Date.now() + 3000;
            setStatus(zh ? '音频切换失败，请重试' : 'Audio switch failed. Try again.');
          }
        });
        get('end').onclick = async () => {
          try {
            await command('session:exit');
            ended = true;
              readAloud?.stop();
            drawControls('muted');
            setStatus(zh ? '面试已结束' : 'Interview ended');
          } catch { setStatus(zh ? '结束失败，请重试' : 'Could not end the interview. Try again.'); }
        };
        drawControls('muted');
        refresh();
        </script></body></html>
        """#
    }

    private static var controllerWebPage: String {
        guard AppLanguage.current == .chinese else { return controllerWebPageEnglish }
        return controllerWebPageEnglish
            .replacingOccurrences(of: "<html>", with: "<html lang=\"zh-CN\">")
            .replacingOccurrences(of: "Director Mode", with: "导演模式")
            .replacingOccurrences(of: "Connecting…", with: "连接中…")
            .replacingOccurrences(of: ">Question<", with: ">当前问题<")
            .replacingOccurrences(of: "Send Markdown content…", with: "输入要发送到提示板的 Markdown 内容…")
            .replacingOccurrences(of: "Markdown supported", with: "支持 Markdown")
            .replacingOccurrences(of: ">Send<", with: ">发送<")
            .replacingOccurrences(of: "Host opened the prompt board · AI mode", with: "Host 已打开提示板 · AI 模式")
            .replacingOccurrences(of: "Host opened the prompt board · Director mode", with: "Host 已打开提示板 · 导演模式")
            .replacingOccurrences(of: "Host closed the prompt board", with: "Host 已关闭提示板")
            .replacingOccurrences(of: "Disconnected", with: "连接已断开")
            .replacingOccurrences(of: "Host is in AI mode", with: "Host 当前处于 AI 模式")
    }
}

private extension JSONEncoder {
    static var director: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

private extension JSONDecoder {
    static var director: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

enum LocalNetworkInfo {
    struct Address: Identifiable {
        let interface: String
        let ip: String
        var id: String { "\(interface)-\(ip)" }
    }

    static func preferredIPAddress() -> String {
        wifiIPAddress() ?? "未检测到 Wi-Fi IP"
    }

    static func wifiIPAddress() -> String? {
        let addresses = allAddresses()
        if let wifi = addresses.first(where: {
            ($0.interface == "en0" || $0.interface == "en1") && $0.ip.isUsableLANIPv4
        }) {
            return wifi.ip
        }
        return addresses.first(where: {
            !$0.interface.hasPrefix("utun") &&
            !$0.interface.hasPrefix("awdl") &&
            !$0.interface.hasPrefix("llw") &&
            !$0.interface.hasPrefix("bridge") &&
            $0.ip.isUsableLANIPv4
        })?.ip
    }

    static func allIPAddresses() -> [String] {
        allAddresses().map(\.ip)
    }

    static func allAddresses() -> [Address] {
        var addresses: [Address] = []
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return [] }
        defer { freeifaddrs(interfaces) }

        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            let name = String(cString: interface.ifa_name)
            let flags = Int32(interface.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_RUNNING) != 0,
                  (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(addr, socklen_t(addr.pointee.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST)
            if result == 0 {
                if let end = hostname.firstIndex(of: 0) {
                    let ip = String(decoding: hostname[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    addresses.append(Address(interface: name, ip: ip))
                }
            }
        }
        return addresses
    }
}

extension String {
    var sanitizedIPAddressInput: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "，,.;； "))
    }

    fileprivate var isUsableLANIPv4: Bool {
        // Some company and hotspot networks use non-RFC1918 ranges. An address
        // assigned to an active physical interface is usable unless it is a
        // loopback, unspecified, multicast, or self-assigned address.
        guard let first = split(separator: ".").first.flatMap({ Int($0) }) else { return false }
        return first != 0 && first != 127 && first < 224 && !hasPrefix("169.254.")
    }
}

#if os(macOS)
/// One remote-control viewer connected over WebSocket. Input arrives as JSON text messages and
/// is applied in order on the main actor; screen frames are pushed as binary messages from a
/// background task as soon as a new frame exists (no polling round trips), which is what keeps
/// clicks and pointer movement responsive.
/// Carries a value the compiler cannot prove Sendable (NWConnection is thread-safe) into a task.
struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

@MainActor
final class RemoteWebSocketSession {
    let id = UUID().uuidString
    private let connection: NWConnection
    private weak var server: TCPLineServer?
    private let streamer: MacScreenStreamer
    private var buffer = Data()
    private var fragments = Data()
    private var fragmentOpcode: UInt8 = 0
    private var frameTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    private var reportedError = false
    private var isClosed = false

    init(connection: NWConnection, server: TCPLineServer, streamer: MacScreenStreamer) {
        self.connection = connection
        self.server = server
        self.streamer = streamer
    }

    func start(leftover: Data) {
        buffer = leftover
        processFrames()
        receive()
        sendStatus()
        statusTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !self.isClosed else { return }
                self.sendStatus()
            }
        }
        let connection = UncheckedSendableBox(self.connection)
        let streamer = self.streamer
        frameTask = Task.detached(priority: .userInitiated) { [weak self] in
            var sequence = -1
            var lastSent = ContinuousClock.now
            while !Task.isCancelled {
                let payload: Data
                if let frame = streamer.jpeg(after: sequence) {
                    sequence = frame.sequence
                    payload = frame.data
                } else {
                    // No new stream frame: either nothing changed on screen, or the stream is not
                    // running. Send a screenshot then (soon at first, then every 2 s) so the page
                    // is never left black and a stale pointer in an old frame gets replaced.
                    let limit: Duration = sequence < 0 ? .milliseconds(600) : .seconds(2)
                    guard ContinuousClock.now - lastSent > limit else {
                        try? await Task.sleep(for: .milliseconds(8))
                        continue
                    }
                    lastSent = ContinuousClock.now
                    guard let self else { return }
                    guard let screenshot = await self.keyframe() else { continue }
                    payload = screenshot
                }
                lastSent = ContinuousClock.now
                let message = WebSocketCodec.encode(opcode: 0x2, payload: payload)
                // Waiting for each frame to be sent keeps at most one frame in flight, so a slow
                // network drops frames instead of building up delay.
                let sent = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    connection.value.send(content: message, completion: .contentProcessed { error in
                        continuation.resume(returning: error == nil)
                    })
                }
                if !sent { return }
            }
        }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        frameTask?.cancel()
        statusTask?.cancel()
        connection.send(content: WebSocketCodec.encode(opcode: 0x8, payload: Data()), completion: .contentProcessed { [connection] _ in
            connection.cancel()
        })
        server?.remoteSessionClosed(id)
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, !self.isClosed else { return }
                if let data, !data.isEmpty {
                    self.buffer.append(data)
                    self.processFrames()
                }
                if isComplete || error != nil {
                    self.close()
                } else if !self.isClosed {
                    self.receive()
                }
            }
        }
    }

    private func processFrames() {
        while !isClosed, let frame = WebSocketCodec.parse(&buffer) {
            switch frame.opcode {
            case 0x0:
                fragments.append(frame.payload)
                if frame.fin {
                    handleMessage(opcode: fragmentOpcode, payload: fragments)
                    fragments = Data()
                }
            case 0x1, 0x2:
                if frame.fin {
                    handleMessage(opcode: frame.opcode, payload: frame.payload)
                } else {
                    fragmentOpcode = frame.opcode
                    fragments = frame.payload
                }
            case 0x8:
                close()
            case 0x9:
                sendFrame(opcode: 0xA, payload: frame.payload)
            default:
                break
            }
        }
    }

    private func handleMessage(opcode: UInt8, payload: Data) {
        guard opcode == 0x1, let server else { return }
        guard let commands = try? RemoteInputCommand.decodeBatch(from: payload), !commands.isEmpty else {
            sendJSON(["type": "error", "error": RemoteInputError.invalidCommand.rawValue])
            reportedError = true
            return
        }
        let result = server.applyRemoteInput(commands, viewerID: id)
        if let error = result.error {
            sendJSON(["type": "error", "error": error.rawValue, "processed": result.processed])
            reportedError = true
        } else if reportedError {
            sendJSON(["type": "ok"])
            reportedError = false
        }
    }

    private var reportedCaptureError = false

    /// A one-off screenshot, used when the stream has no new frame. Capture problems (such as a
    /// missing Screen Recording permission) are reported to the page instead of a black picture.
    func keyframe() async -> Data? {
        guard let server, !isClosed else { return nil }
        server.ensureRemoteStreaming()
        do {
            let jpeg = try await server.remoteKeyframe()
            if reportedCaptureError {
                reportedCaptureError = false
                sendJSON(["type": "ok"])
            }
            return jpeg
        } catch {
            let code = (error as? RemoteDesktopError)?.code ?? "capture_failed"
            NSLog("[RemoteDesktop] keyframe failed: %@", error.localizedDescription)
            reportedCaptureError = true
            sendJSON(["type": "error", "error": code])
            return nil
        }
    }

    private func sendStatus() {
        guard let server else { return }
        sendJSON(server.remoteStatus())
    }

    private func sendJSON(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        sendFrame(opcode: 0x1, payload: data)
    }

    private func sendFrame(opcode: UInt8, payload: Data) {
        guard !isClosed else { return }
        connection.send(content: WebSocketCodec.encode(opcode: opcode, payload: payload), completion: .contentProcessed { _ in })
    }
}
#endif
