import Foundation
import Network

public enum RTSPError: Error, LocalizedError, Equatable {
    case badURL
    case cannotConnect(String)
    case status(Int, String)
    case needsPassword
    case noVideo
    case timeout
    case closed

    public var errorDescription: String? {
        switch self {
        case .badURL: return "That video address doesn't look right."
        case .cannotConnect(let s): return "Couldn't connect to the camera's video (\(s))."
        case .status(let c, let r): return "The camera refused the video request (\(c) \(r))."
        case .needsPassword: return "The camera wants a different username or password for video."
        case .noVideo: return "The camera's stream has no H.264 or H.265 video."
        case .timeout: return "The camera stopped answering."
        case .closed: return "The video connection closed."
        }
    }
}

/// A small RTSP client: DESCRIBE, SETUP (RTP over the same TCP connection), PLAY,
/// then hands out access units. One instance plays one stream once; make a new one
/// to reconnect.
public final class RTSPClient: @unchecked Sendable {
    public let url: RTSPURL
    public var onAccessUnit: ((AccessUnit, SDPVideo) -> Void)?
    public var onClose: ((Error?) -> Void)?
    public private(set) var video: SDPVideo?

    private let queue = DispatchQueue(label: "spotter.rtsp")
    private var connection: NWConnection?
    private var parser = RTSPStreamParser()
    private var cseq = 0
    private var waiting: [Int: CheckedContinuation<RTSPResponse, Error>] = [:]
    private var auth: RTSPAuth?
    private var session: String?
    private var depacketizer: RTPDepacketizer?
    private var keepAlive: DispatchSourceTimer?
    private var closed = false
    private let userAgent = "Spotter/1.0"

    public init(url: RTSPURL) { self.url = url }

    /// Connects and asks for the stream description only (used to find the right address).
    public func describeOnly(timeout: TimeInterval = 3) async throws -> SDPVideo {
        defer { stop() }
        try await connect(timeout: timeout)
        let r = try await request("DESCRIBE", url.requestURL, headers: ["Accept": "application/sdp"], timeout: timeout)
        guard let v = SDPVideo.parse(String(decoding: r.body, as: UTF8.self)) else { throw RTSPError.noVideo }
        return v
    }

    /// Connects, starts playing and keeps going until `stop()` or the connection drops.
    public func play(timeout: TimeInterval = 5) async throws {
        try await connect(timeout: timeout)
        let d = try await request("DESCRIBE", url.requestURL, headers: ["Accept": "application/sdp"], timeout: timeout)
        guard let v = SDPVideo.parse(String(decoding: d.body, as: UTF8.self)) else { throw RTSPError.noVideo }
        let base = d.headers["content-base"] ?? d.headers["content-location"] ?? url.requestURL
        let trackURL = RTSPURL.resolve(control: v.control, base: base)
        queue.sync {
            video = v
            depacketizer = RTPDepacketizer(codec: v.codec)
        }
        let s = try await request("SETUP", trackURL, headers: ["Transport": "RTP/AVP/TCP;unicast;interleaved=0-1"], timeout: timeout)
        guard let sessionHeader = s.headers["session"] else { throw RTSPError.status(s.status, "no session") }
        let parts = sessionHeader.split(separator: ";")
        let sessionID = String(parts[0])
        var timeoutSeconds = 60
        if let t = parts.dropFirst().first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("timeout=") }),
           let val = t.split(separator: "=").dropFirst().first {
            timeoutSeconds = Int(val.trimmingCharacters(in: .whitespaces)) ?? 60
        }
        queue.sync { session = sessionID }
        let playURL = base.hasSuffix("/") ? String(base.dropLast()) : base
        _ = try await request("PLAY", playURL, headers: ["Range": "npt=0.000-"], timeout: timeout)
        startKeepAlive(every: max(5, Double(timeoutSeconds) * 0.5), url: playURL)
    }

    public func stop() {
        queue.async { [self] in
            guard !closed else { return }
            closed = true
            keepAlive?.cancel()
            keepAlive = nil
            if let session, let c = connection {
                cseq += 1
                let teardown = "TEARDOWN \(url.requestURL) RTSP/1.0\r\nCSeq: \(cseq)\r\nSession: \(session)\r\nUser-Agent: \(userAgent)\r\n\r\n"
                c.send(content: Data(teardown.utf8), completion: .contentProcessed { _ in c.cancel() })
            } else {
                connection?.cancel()
            }
            failWaiting(RTSPError.closed)
        }
    }

    // MARK: - Connection

    private func connect(timeout: TimeInterval) async throws {
        guard let port = NWEndpoint.Port(rawValue: url.port) else { throw RTSPError.badURL }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = Int(max(1, timeout))
        let c = NWConnection(host: NWEndpoint.Host(url.host), port: port, using: NWParameters(tls: nil, tcp: tcp))
        queue.sync { connection = c }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let once = OnceFlag()
            c.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if once.take() { cont.resume() }
                case .failed(let e):
                    if once.take() { cont.resume(throwing: RTSPError.cannotConnect(e.localizedDescription)) }
                    self?.finish(e)
                case .waiting(let e):
                    if once.take() { cont.resume(throwing: RTSPError.cannotConnect(e.localizedDescription)) }
                    c.cancel()
                case .cancelled:
                    if once.take() { cont.resume(throwing: RTSPError.closed) }
                    self?.finish(nil)
                default: break
                }
            }
            c.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                if once.take() { cont.resume(throwing: RTSPError.cannotConnect("timed out")); c.cancel() }
            }
        }
        receive(c)
    }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.handle([UInt8](data)) }
            if done || error != nil {
                c.cancel()
                self.finish(error)
            } else {
                self.receive(c)
            }
        }
    }

    /// Runs on `queue`.
    private func handle(_ bytes: [UInt8]) {
        for item in parser.push(bytes) {
            switch item {
            case .response(let r):
                if let n = r.cseq, let cont = waiting.removeValue(forKey: n) { cont.resume(returning: r) }
            case .interleaved(let channel, let payload):
                guard channel == 0, let v = video, let packet = RTPPacket(payload) else { continue }
                guard packet.payloadType == v.payloadType else { continue }
                if let units = depacketizer?.push(packet) {
                    for u in units { onAccessUnit?(u, v) }
                }
            }
        }
    }

    private func finish(_ error: Error?) {
        let wasClosed = closed
        closed = true
        keepAlive?.cancel()
        keepAlive = nil
        failWaiting(error ?? RTSPError.closed)
        if !wasClosed { onClose?(error) }
    }

    private func failWaiting(_ error: Error) {
        let all = waiting
        waiting.removeAll()
        for (_, c) in all { c.resume(throwing: error) }
    }

    // MARK: - Requests

    private func request(_ method: String, _ uri: String, headers: [String: String], timeout: TimeInterval) async throws -> RTSPResponse {
        var r = try await send(method, uri, headers: headers, timeout: timeout)
        if r.status == 401 {
            guard let user = url.user, let pass = url.password,
                  let challenge = Self.pickChallenge(r.headers["www-authenticate"]),
                  let a = RTSPAuth(challenge: challenge, user: user, password: pass) else { throw RTSPError.needsPassword }
            queue.sync { auth = a }
            r = try await send(method, uri, headers: headers, timeout: timeout)
            if r.status == 401 { throw RTSPError.needsPassword }
        }
        guard (200..<300).contains(r.status) else { throw RTSPError.status(r.status, r.reason) }
        return r
    }

    /// Prefer Digest when a camera offers several schemes (headers are joined with commas).
    static func pickChallenge(_ header: String?) -> String? {
        guard let header else { return nil }
        if let range = header.range(of: "Digest", options: .caseInsensitive) { return String(header[range.lowerBound...]) }
        return header
    }

    private func send(_ method: String, _ uri: String, headers: [String: String], timeout: TimeInterval) async throws -> RTSPResponse {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<RTSPResponse, Error>) in
            queue.async { [self] in
                guard let c = connection, !closed else { cont.resume(throwing: RTSPError.closed); return }
                cseq += 1
                let n = cseq
                var text = "\(method) \(uri) RTSP/1.0\r\nCSeq: \(n)\r\nUser-Agent: \(userAgent)\r\n"
                if let session { text += "Session: \(session)\r\n" }
                if var a = auth {
                    text += "Authorization: \(a.header(method: method, uri: uri))\r\n"
                    auth = a
                }
                for (k, v) in headers { text += "\(k): \(v)\r\n" }
                text += "\r\n"
                waiting[n] = cont
                c.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
                queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                    if let cont = self?.waiting.removeValue(forKey: n) { cont.resume(throwing: RTSPError.timeout) }
                }
            }
        }
    }

    private func startKeepAlive(every seconds: Double, url playURL: String) {
        queue.async { [self] in
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + seconds, repeating: seconds)
            t.setEventHandler { [weak self] in
                guard let self else { return }
                Task { _ = try? await self.send("GET_PARAMETER", playURL, headers: [:], timeout: 5) }
            }
            t.resume()
            keepAlive = t
        }
    }
}
