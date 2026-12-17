import Foundation

/// Why a Blackmagic camera didn't do what it was asked.
public enum BlackmagicError: Error, Equatable, LocalizedError {
    case noAnswer
    /// Something is there, but the camera's web media manager is off or only takes secure connections.
    case webManagerOff
    case notACamera
    /// It doesn't have this setting.
    case notOffered
    case refused

    public var errorDescription: String? {
        switch self {
        case .noAnswer: return "The camera didn't answer."
        case .webManagerOff: return "The camera's web media manager is off, or set to secure only. Turn it on in Blackmagic Camera Setup, under Network Access."
        case .notACamera: return "Something answered at that address, but it isn't a Blackmagic camera with web control."
        case .notOffered: return "This camera doesn't have that setting."
        case .refused: return "The camera wouldn't take that change right now."
        }
    }
}

/// Talks to a Blackmagic camera's own web control: short requests, one at a time and in order.
public actor BlackmagicClient {
    public let host: String
    public let port: UInt16
    private let session: URLSession
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(host: String, port: UInt16 = 80, timeout: TimeInterval = 2) {
        self.host = host
        self.port = port
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = timeout
        c.timeoutIntervalForResource = timeout * 2
        c.httpMaximumConnectionsPerHost = 1
        c.urlCredentialStorage = nil
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.connectionProxyDictionary = [:]
        session = URLSession(configuration: c, delegate: StayPut(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    /// A camera that only takes secure connections sends every request elsewhere. Following it only
    /// ends at a certificate nobody can check, so say what's going on instead.
    private final class StayPut: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    func get(_ path: String) async throws -> [String: Any] {
        let data = try await request("GET", path, nil)
        guard let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw BlackmagicError.notACamera }
        return values
    }

    /// The same, or nil for something this model or its software doesn't have.
    func ask(_ path: String) async throws -> [String: Any]? {
        do { return try await get(path) } catch BlackmagicError.notOffered { return nil } catch BlackmagicError.refused { return nil }
    }

    func put(_ path: String, _ values: [String: Any] = [:]) async throws {
        _ = try await request("PUT", path, values.isEmpty ? nil : try JSONSerialization.data(withJSONObject: values))
    }

    private func request(_ method: String, _ path: String, _ body: Data?) async throws -> Data {
        await acquire()
        defer { release() }
        let address = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        guard let url = URL(string: "http://\(address):\(port)/control/api/v1\(path)") else { throw BlackmagicError.noAnswer }
        var r = URLRequest(url: url)
        r.httpMethod = method
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        guard let (data, response) = try? await session.data(for: r), let http = response as? HTTPURLResponse else { throw BlackmagicError.noAnswer }
        switch http.statusCode {
        case 200...299: return data
        case 300...399: throw BlackmagicError.webManagerOff
        case 404, 405, 501: throw BlackmagicError.notOffered
        default: throw BlackmagicError.refused
        }
    }

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    /// Whether a Blackmagic camera answers here. Their recorders and streaming boxes answer the same
    /// way, so it's asked about its lens. Changes nothing.
    public static func isCamera(host: String, port: UInt16 = 80, timeout: TimeInterval = 1.5) async -> Bool {
        (try? await BlackmagicClient(host: host, port: port, timeout: timeout).get("/lens/iris"))?["apertureStop"] != nil
    }
}

/// Asks one address whether a Blackmagic camera is there.
public protocol BlackmagicCameraProber: Sendable {
    func isBlackmagicCamera(host: String, timeoutMs: Int) async -> Bool
}

public struct HTTPBlackmagicCameraProber: BlackmagicCameraProber {
    public init() {}
    public func isBlackmagicCamera(host: String, timeoutMs: Int) async -> Bool {
        await BlackmagicClient.isCamera(host: host, timeout: Double(max(1000, timeoutMs)) / 1000)
    }
}
