import Foundation

/// One request handed over by the relay, and the answer sent back.
public struct RelayWire: Codable, Equatable, Sendable {
    public var id: String
    public var method: String
    public var path: String
    public var query: String
    public var headers: [String: String]
    /// Base64.
    public var body: String

    public init(id: String, method: String, path: String, query: String = "", headers: [String: String] = [:], body: String = "") {
        self.id = id; self.method = method; self.path = path; self.query = query; self.headers = headers; self.body = body
    }

    /// Header set only by this Mac's tunnel (never taken from the internet): the public address
    /// requests came in on, so sign-in pages and links point back through the relay.
    public static let publicBaseHeader = "x-spotter-public-base"

    public func request(publicBase: String) -> HTTPRequest {
        var hs: [String: String] = [:]
        for (k, v) in headers where !k.lowercased().hasPrefix("x-spotter-") { hs[k.lowercased()] = v }
        hs[Self.publicBaseHeader] = publicBase
        var q: [String: String] = [:]
        for pair in query.split(separator: "&") where !pair.isEmpty {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            q[HTTPRequestParser.decode(String(kv[0]))] = kv.count == 2 ? HTTPRequestParser.decode(String(kv[1])) : ""
        }
        return HTTPRequest(method: method, path: path.isEmpty ? "/" : path, query: q, headers: hs,
                           body: Data(base64Encoded: body) ?? Data())
    }

    public static func answer(_ r: HTTPResponse) -> [String: Any] {
        var hs: [String: String] = [:]
        for (k, v) in r.headers { hs[k.lowercased()] = v }
        return ["status": r.status, "headers": hs, "body": r.body.base64EncodedString()]
    }
}

/// Keeps a few "anything for me?" requests open to the relay and answers what comes back.
/// The Mac only ever connects out, so the church network needs no changes.
public final class RelayTunnel: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case connecting
        case connected
        case problem(String)
    }

    public let relay: URL
    public let site: String
    private let secret: String
    public var handler: HTTPServer.Handler = { _ in .notFound }
    public var onStateChange: (@Sendable (State) -> Void)?
    private let session: URLSession
    private var tasks: [Task<Void, Never>] = []
    private let lock = NSLock()
    private var state: State = .connecting
    private var failures = 0
    public static let pollers = 6

    public var publicBase: String { Self.publicBase(relay: relay, site: site) }

    public static func publicBase(relay: URL, site: String) -> String {
        relay.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/s/" + site
    }

    public init(relay: URL, site: String, secret: String) {
        self.relay = relay; self.site = site; self.secret = secret
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 40
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = Self.pollers + 4
        session = URLSession(configuration: config)
    }

    /// Asks the relay for a new site. The secret goes to the Keychain; the site id to settings.
    public static func register(relay: URL) async throws -> (site: String, secret: String) {
        var req = URLRequest(url: relay.appendingPathComponent("relay/register"))
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let site = obj["site"] as? String, let secret = obj["secret"] as? String else {
            throw URLError(.badServerResponse)
        }
        return (site, secret)
    }

    public func start() {
        stop()
        set(.connecting)
        tasks = (0..<Self.pollers).map { n in
            Task.detached(priority: .userInitiated) { [weak self] in
                // Stagger the first polls a little.
                try? await Task.sleep(nanoseconds: UInt64(n) * 150_000_000)
                await self?.poll()
            }
        }
    }

    public func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
    }

    private func set(_ s: State) {
        let changed: Bool = lock.withLock {
            guard state != s else { return false }
            state = s
            return true
        }
        if changed { onStateChange?(s) }
    }

    private func url(_ path: String, id: String? = nil) -> URL {
        var c = URLComponents(url: relay.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "site", value: site)] + (id.map { [URLQueryItem(name: "id", value: $0)] } ?? [])
        return c.url!
    }

    private func poll() async {
        while !Task.isCancelled {
            var req = URLRequest(url: url("relay/next"))
            req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
            req.timeoutInterval = 40
            do {
                let (data, response) = try await session.data(for: req)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 401 {
                    set(.problem("The relay doesn't recognise this Mac. Turn “Use from anywhere” off and on again."))
                    try await Task.sleep(nanoseconds: 60_000_000_000)
                    continue
                }
                guard status == 200 || status == 204 else { throw URLError(.badServerResponse) }
                lock.withLock { failures = 0 }
                set(.connected)
                guard status == 200, let wire = try? JSONDecoder().decode(RelayWire.self, from: data) else { continue }
                // Answer in the background so this poller goes straight back to waiting.
                let handler = self.handler
                let base = publicBase
                Task.detached { [weak self] in
                    let response = await handler(wire.request(publicBase: base))
                    await self?.reply(wire.id, response)
                }
            } catch {
                if Task.isCancelled { return }
                let n: Int = lock.withLock { failures += 1; return failures }
                if n >= Self.pollers { set(.problem("Can't reach \(relay.host ?? "the relay"). Check this Mac's internet connection.")) }
                let wait = min(30.0, pow(2.0, Double(min(n, 5))) / 2)
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
    }

    private func reply(_ id: String, _ response: HTTPResponse) async {
        var req = URLRequest(url: url("relay/reply", id: id))
        req.httpMethod = "POST"
        req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: RelayWire.answer(response))
        req.timeoutInterval = 30
        _ = try? await session.data(for: req)
    }
}
