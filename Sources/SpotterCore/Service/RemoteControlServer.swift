import Foundation
import Network

public enum RemoteCommand: Equatable, Sendable {
    case status
    case setMode(ServiceMode)
    case pauseCamera(String, Bool)
    case releaseCamera(String)
    case recallShot(camera: String, shot: String)
    case playMove(camera: String, move: String)
    case stopCamera(String)
    case take(String)
    case cut
    case auto
    case fadeToBlack
    case autoSwitch(Bool)
    case key(Int, Bool?)
    /// Put the lyrics key's settings back the way they should be.
    case fixLyrics
    /// Learn mode's whole-service switch.
    case learn(Bool)
    case record(Bool)
    /// Go live, or end the stream.
    case stream(Bool)
}

/// Pure HTTP path parser for Stream Deck / Bitfocus Companion / shortcut triggers.
public enum RemoteControlRouter {
    /// True when the request carries headers only web browsers send (a page's script or link).
    public static func cameFromBrowser<S: Sequence>(headerLines: S) -> Bool where S.Element == String {
        for line in headerLines {
            let name = line.split(separator: ":", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            if name == "origin" || name == "referer" || name.hasPrefix("sec-fetch-") { return true }
        }
        return false
    }

    public static func parse(requestLine: String) -> RemoteCommand? {
        let tokens = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard tokens.count >= 2 else { return nil }
        let method = tokens[0].uppercased()
        guard method == "GET" || method == "POST" else { return nil }
        let rawPath = String(tokens[1].split(separator: "?", maxSplits: 1).first ?? "")
        let parts = rawPath.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }

        if parts.isEmpty || (parts.count == 1 && parts[0] == "status") {
            return .status
        }
        if parts.count == 2 && parts[0] == "mode", let mode = ServiceMode(rawValue: parts[1].lowercased()) {
            return .setMode(mode)
        }
        if parts.count >= 3 && parts[0] == "camera" {
            let cam = parts[1]
            switch parts[2].lowercased() {
            case "pause" where parts.count == 3: return .pauseCamera(cam, true)
            case "resume" where parts.count == 3: return .pauseCamera(cam, false)
            case "release" where parts.count == 3: return .releaseCamera(cam)
            case "shot" where parts.count == 4: return .recallShot(camera: cam, shot: parts[3])
            case "move" where parts.count == 4: return .playMove(camera: cam, move: parts[3])
            case "stop" where parts.count == 3: return .stopCamera(cam)
            default: return nil
            }
        }
        if parts.count >= 2 && parts[0] == "switcher" {
            switch parts[1].lowercased() {
            case "take" where parts.count == 3: return .take(parts[2])
            case "cut" where parts.count == 2: return .cut
            case "auto" where parts.count == 2: return .auto
            case "ftb" where parts.count == 2: return .fadeToBlack
            default: return nil
            }
        }
        if parts.count == 2 && parts[0] == "learn" {
            switch parts[1].lowercased() {
            case "on": return .learn(true)
            case "off": return .learn(false)
            default: return nil
            }
        }
        if parts.count == 2 && (parts[0] == "record" || parts[0] == "stream") {
            let record = parts[0] == "record"
            switch parts[1].lowercased() {
            case "start": return record ? .record(true) : .stream(true)
            case "stop": return record ? .record(false) : .stream(false)
            default: return nil
            }
        }
        if parts.count == 2 && parts[0] == "auto-switch" {
            switch parts[1].lowercased() {
            case "on": return .autoSwitch(true)
            case "off": return .autoSwitch(false)
            default: return nil
            }
        }
        if parts.count == 2 && parts[0] == "lyrics" && parts[1].lowercased() == "fix" { return .fixLyrics }
        if parts.count == 3 && parts[0] == "key", let k = Int(parts[1]), SwitcherMake.atem.keys.contains(k) {
            switch parts[2].lowercased() {
            case "on": return .key(k, true)
            case "off": return .key(k, false)
            case "toggle": return .key(k, nil)
            default: return nil
            }
        }
        return nil
    }
}

/// Lightweight local HTTP server so Stream Deck, Bitfocus Companion, or curl can
/// trigger Spotter modes, camera pauses, saved shots, and switcher takes.
public final class RemoteControlServer: @unchecked Sendable {
    public let port: UInt16
    public var onCommand: (@Sendable (RemoteCommand) async -> (ok: Bool, json: String))?
    public private(set) var problem: String?
    /// Called on a background queue when the listener starts or fails.
    public var onProblemChange: (@Sendable (String?) -> Void)?

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "spotter.remotecontrol")

    public init(port: UInt16 = 52391) {
        self.port = port
    }

    public func start() {
        stop()
        guard let p = NWEndpoint.Port(rawValue: port) else {
            problem = "Invalid remote control port \(port)."
            return
        }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: p)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            // Errors such as "port already in use" arrive here, after start() has returned.
            l.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .failed(let error), .waiting(let error):
                    self.report("Couldn't start remote control on port \(self.port): \(error.localizedDescription)")
                case .ready:
                    self.report(nil)
                default: break
                }
            }
            l.start(queue: queue)
            listener = l
            problem = nil
        } catch {
            problem = "Couldn't start remote control on port \(port): \(error.localizedDescription)"
        }
    }

    private func report(_ message: String?) {
        problem = message
        onProblemChange?(message)
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        // Drop connections that never send a request.
        queue.asyncAfter(deadline: .now() + 10) { [weak c] in
            if let c, c.state != .cancelled { c.cancel() }
        }
        let deadline = DispatchWorkItem { c.cancel() }
        queue.asyncAfter(deadline: .now() + 5, execute: deadline)
        receiveHeaders(c, buffered: Data(), deadline: deadline)
    }

    private func receiveHeaders(_ c: NWConnection, buffered: Data, deadline: DispatchWorkItem) {
        let limit = 16_384
        c.receive(minimumIncompleteLength: 1, maximumLength: limit - buffered.count) { [weak self] data, _, done, error in
            guard let self, error == nil, let data else { deadline.cancel(); c.cancel(); return }
            let request = buffered + data
            guard let end = request.range(of: Data("\r\n\r\n".utf8))?.lowerBound else {
                if request.count >= limit {
                    deadline.cancel()
                    self.reply(c, status: "431 Request Header Fields Too Large", body: "{\"ok\":false}")
                } else if done {
                    deadline.cancel()
                    c.cancel()
                } else {
                    self.receiveHeaders(c, buffered: request, deadline: deadline)
                }
                return
            }
            deadline.cancel()
            let text = String(decoding: request.prefix(upTo: end), as: UTF8.self)
            let lines = text.split(whereSeparator: \.isNewline).map(String.init)
            let firstLine = lines.first ?? ""
            // A web page open on any computer could otherwise fade the program to black.
            // Stream Deck, Companion, DashBoard and curl don't send these browser headers.
            if RemoteControlRouter.cameFromBrowser(headerLines: lines.dropFirst()) {
                self.reply(c, status: "403 Forbidden", body: "{\"ok\":false,\"error\":\"browsers can't control Spotter\"}")
                return
            }
            guard let cmd = RemoteControlRouter.parse(requestLine: firstLine) else {
                self.reply(c, status: "404 Not Found", body: "{\"ok\":false,\"error\":\"unknown route\"}")
                return
            }
            Task {
                let (ok, json) = await self.onCommand?(cmd) ?? (false, "{\"ok\":false}")
                self.reply(c, status: ok ? "200 OK" : "400 Bad Request", body: json)
            }
        }
    }

    private func reply(_ c: NWConnection, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var out = Data(header.utf8)
        out.append(bodyData)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }
}
