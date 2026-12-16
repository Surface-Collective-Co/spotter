import Foundation

/// Why a Canon camera didn't do what it was asked.
public enum CanonError: Error, Equatable, LocalizedError {
    case noAnswer
    case needsLogin
    /// A web page answered, but not a camera that speaks Canon's protocol.
    case notCanon
    case camera(Int)

    public var errorDescription: String? {
        switch self {
        case .noAnswer: return "The camera didn't answer."
        case .needsLogin: return "The camera wants a username and password (or a different one)."
        case .notCanon: return "Something answered at that address, but it isn't a Canon PTZ camera."
        case .camera(let status):
            switch status {
            case 301, 507: return "This login isn't allowed to control the camera. Allow camera control for it on the camera's web page."
            case 303: return "The camera says it can't be moved right now."
            case 503, 508: return "Too many things are connected to the camera."
            case 509, 510, 511: return "The camera is in standby. Turn it on first."
            default: return "The camera refused the command (\(status))."
            }
        }
    }
}

/// What a Canon camera says about its head and lens. Angles are in hundredths of a degree; zoom is
/// the width of the picture as an angle, so a bigger number is wider.
struct CanonStatus: Equatable, Sendable {
    var pan = 0, tilt = 0, zoom = 0
    var panRange = -17000...17000
    var tiltRange = -3000...9000
    /// Pan and tilt speeds, in hundredths of a degree per second.
    var panSpeeds = 20...10000
    var tiltSpeeds = 20...10000
    /// The picture's width all the way out, and all the way in on the lens alone.
    var widest = 7300
    var tightest = 570
    var zoomSpeeds = 0...15

    /// A CR-N500, from Canon's protocol document.
    static let usual = CanonStatus()
    private init() {}

    /// Reads the camera's `name:=value` (or `name==value`) lines. Nil when the position is missing.
    init?(_ text: String) {
        var values: [String: Int] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let name = line[..<eq].trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            let value = line[line.index(after: eq)...].trimmingCharacters(in: CharacterSet(charactersIn: "= \r"))
            if let n = Int(value) { values[name] = n }
        }
        guard let pan = values["c.1.pan"], let tilt = values["c.1.tilt"], let zoom = values["c.1.zoom"] else { return nil }
        self.pan = pan; self.tilt = tilt; self.zoom = zoom
        func range(_ low: String, _ high: String, _ fallback: ClosedRange<Int>) -> ClosedRange<Int> {
            let a = values[low] ?? fallback.lowerBound, b = values[high] ?? fallback.upperBound
            return a < b ? a...b : fallback
        }
        panRange = range("c.1.pan.min", "c.1.pan.max", panRange)
        tiltRange = range("c.1.tilt.min", "c.1.tilt.max", tiltRange)
        panSpeeds = range("c.1.pan.speed.min", "c.1.pan.speed.max", panSpeeds)
        tiltSpeeds = range("c.1.tilt.speed.min", "c.1.tilt.speed.max", tiltSpeeds)
        zoomSpeeds = range("c.1.zoom.speed.min", "c.1.zoom.speed.max", zoomSpeeds)
        let zoomRange = range("c.1.zoom.min", "c.1.zoom.max", tightest...widest)
        widest = zoomRange.upperBound
        // With digital zoom on, `min` goes past the lens; `d` is where the lens itself ends.
        tightest = max(zoomRange.lowerBound, values["c.1.zoom.d"] ?? zoomRange.lowerBound)
        if tightest >= widest { tightest = zoomRange.lowerBound }
    }

    // MARK: Spotter's units

    /// Spotter's zoom scale (0 = widest, growing with the logarithm of magnification, 16384 = 25x),
    /// so the rest of Spotter's lens maths is right for these cameras as it is.
    private static let logRange = log(25.0)

    func spotterZoom(_ angle: Int) -> Int {
        let a = Double(max(1, min(widest, angle)))
        let magnification = Self.halfTangent(Double(widest)) / Self.halfTangent(a)
        return max(0, min(Visca.zoomMax, Int((log(magnification) / Self.logRange * Double(Visca.zoomMax)).rounded())))
    }

    func cameraZoom(_ zoom: Int) -> Int {
        let z = Double(max(0, min(Visca.zoomMax, zoom))) / Double(Visca.zoomMax)
        let t = Self.halfTangent(Double(widest)) / exp(Self.logRange * z)
        let angle = Int((2 * atan(t) * 180 / .pi * 100).rounded())
        return max(tightest, min(widest, angle))
    }

    private static func halfTangent(_ hundredths: Double) -> Double { tan(hundredths / 100 / 2 * .pi / 180) }

    var position: PTZPosition {
        PTZPosition(pan: Self.units(pan), tilt: Self.units(tilt), zoom: spotterZoom(zoom))
    }

    /// Hundredths of a degree to Spotter's pan/tilt units, and back.
    static func units(_ hundredths: Int) -> Int { Int((Double(hundredths) * Visca.unitsPerDegree / 100).rounded()) }
    static func hundredths(_ units: Double) -> Int { Int((units * 100 / Visca.unitsPerDegree).rounded()) }
}

/// Talks Canon's XC protocol to one camera: short web requests, one at a time and in order.
public actor CanonClient {
    public let host: String
    public let port: UInt16
    private let user: String?
    private let password: String
    private let session: URLSession
    private var auth: RTSPAuth?
    private var known: CanonStatus?
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var lastSentAt = -Double.infinity
    /// Canon asks for at least this long between control requests.
    static let gap = 0.03

    public init(host: String, port: UInt16 = 80, user: String? = nil, password: String = "", timeout: TimeInterval = 1) {
        self.host = host
        self.port = port
        self.user = user
        self.password = password
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = timeout
        c.timeoutIntervalForResource = timeout * 2
        c.httpMaximumConnectionsPerHost = 1
        c.urlCredentialStorage = nil
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.connectionProxyDictionary = [:]
        session = URLSession(configuration: c)
    }

    deinit { session.invalidateAndCancel() }

    /// Asks the camera to do something. `items` go out in the order given.
    func control(_ items: [(String, String)]) async throws {
        _ = try await request("control.cgi", items)
    }

    /// Where the camera points now, with the limits of its head and lens.
    @discardableResult
    func status() async throws -> CanonStatus {
        let text = try await request("info.cgi", [("item", "c.1.pan,c.1.tilt,c.1.zoom")])
        guard let s = CanonStatus(text) else { throw CanonError.notCanon }
        known = s
        return s
    }

    /// The camera's answer about these items, as it comes.
    func info(_ items: String) async throws -> String { try await request("info.cgi", [("item", items)]) }

    /// The camera's limits, asked for once.
    func limits() async throws -> CanonStatus {
        if let known { return known }
        return try await status()
    }

    // MARK: - Requests

    private func request(_ page: String, _ items: [(String, String)]) async throws -> String {
        await acquire()
        defer { release() }
        let wait = lastSentAt + Self.gap - ProcessInfo.processInfo.systemUptime
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        defer { lastSentAt = ProcessInfo.processInfo.systemUptime }

        let path = "/-wvhttp-01-/\(page)?" + items.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        var (body, response) = try await fetch(path)
        if response.statusCode == 401 {
            // Either the first request, or the camera has moved on to a new sign-in challenge.
            guard let user, let challenge = RTSPClient.pickChallenge(response.value(forHTTPHeaderField: "WWW-Authenticate")),
                  let a = RTSPAuth(challenge: challenge, user: user, password: password) else { throw CanonError.needsLogin }
            auth = a
            (body, response) = try await fetch(path)
            if response.statusCode == 401 { auth = nil; throw CanonError.needsLogin }
        }
        // Refusals come back as a normal page with the reason in this header.
        guard response.statusCode == 200, let text = response.value(forHTTPHeaderField: "livescope-status"),
              let status = Int(text.prefix { $0.isNumber }) else { throw CanonError.notCanon }
        guard status == 0 else { throw CanonError.camera(status) }
        return String(decoding: body, as: UTF8.self)
    }

    private func fetch(_ path: String) async throws -> (Data, HTTPURLResponse) {
        let address = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        guard let url = URL(string: "http://\(address):\(port)\(path)") else { throw CanonError.noAnswer }
        var r = URLRequest(url: url)
        if var a = auth {
            r.setValue(a.header(method: "GET", uri: path), forHTTPHeaderField: "Authorization")
            auth = a
        }
        do {
            let (data, response) = try await session.data(for: r)
            guard let http = response as? HTTPURLResponse else { throw CanonError.noAnswer }
            return (data, http)
        } catch {
            throw CanonError.noAnswer
        }
    }

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}
