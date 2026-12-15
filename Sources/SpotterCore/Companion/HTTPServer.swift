import Foundation
import Network

/// One HTTP request, as the phone companion (and later the relay) hands it to Spotter.
public struct HTTPRequest: Sendable, Equatable {
    public var method: String
    /// The path without the query, percent-decoding left to the router.
    public var path: String
    public var query: [String: String]
    /// Header names are lower-cased.
    public var headers: [String: String]
    public var body: Data

    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:],
                body: Data = Data()) {
        self.method = method.uppercased(); self.path = path; self.query = query
        self.headers = headers; self.body = body
    }

    /// The bearer token from `Authorization: Bearer …`, if any.
    public var bearerToken: String? {
        guard let value = headers["authorization"] else { return nil }
        let parts = value.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        let token = parts[1].trimmingCharacters(in: .whitespaces)
        return token.isEmpty ? nil : token
    }
}

public struct HTTPResponse: Sendable, Equatable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status; self.headers = headers; self.body = body
    }

    public static func json(_ status: Int, _ object: Any) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8",
                                                      "Cache-Control": "no-store"], body: data)
    }

    public static func encoded<T: Encodable>(_ status: Int, _ value: T) -> HTTPResponse {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let data = (try? enc.encode(value)) ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8",
                                                      "Cache-Control": "no-store"], body: data)
    }

    public static func error(_ status: Int, _ message: String) -> HTTPResponse {
        json(status, ["ok": false, "error": message])
    }

    public static func html(_ text: String) -> HTTPResponse {
        HTTPResponse(status: 200, headers: ["Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-cache"],
                     body: Data(text.utf8))
    }

    public static let notFound = HTTPResponse.error(404, "not found")

    public static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 201: return "Created"
        case 204: return "No Content"
        case 302: return "Found"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 409: return "Conflict"
        case 413: return "Payload Too Large"
        case 429: return "Too Many Requests"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        case 503: return "Service Unavailable"
        default: return "Status"
        }
    }

    /// The bytes sent on the wire (the connection closes after each response).
    public func serialized() -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        var all = headers
        all["Content-Length"] = String(body.count)
        all["Connection"] = "close"
        all["X-Content-Type-Options"] = "nosniff"
        // No other web page may show Spotter inside itself (and trick someone into tapping its buttons).
        all["X-Frame-Options"] = "DENY"
        all["Content-Security-Policy"] = "frame-ancestors 'none'"
        for key in all.keys.sorted() { head += "\(key): \(all[key]!)\r\n" }
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(body)
        return out
    }
}

/// Reads a request out of the bytes received so far.
public enum HTTPRequestParser {
    public enum Result: Equatable {
        case incomplete
        case request(HTTPRequest)
        case tooLarge
        case bad
    }

    public static let maxHeaderBytes = 16_384
    public static let maxBodyBytes = 256 * 1024

    public static func parse(_ data: Data) -> Result {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count >= maxHeaderBytes ? .tooLarge : .incomplete
        }
        let text = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = text.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return .bad }
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard first.count >= 2 else { return .bad }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0 else { return .bad }
        guard length <= maxBodyBytes else { return .tooLarge }
        let bodyStart = end.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return .incomplete }
        let body = Data(data[bodyStart..<(bodyStart + length)])
        let target = String(first[1])
        let pieces = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(pieces.first ?? "/")
        var query: [String: String] = [:]
        if pieces.count == 2 {
            for pair in pieces[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let key = decode(String(kv[0]))
                query[key] = kv.count == 2 ? decode(String(kv[1])) : ""
            }
        }
        return .request(HTTPRequest(method: String(first[0]), path: path.isEmpty ? "/" : path, query: query,
                                    headers: headers, body: body))
    }

    static func decode(_ s: String) -> String {
        s.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? s
    }
}

/// A small HTTP/1.1 server on all of this Mac's network addresses: one request per connection.
public final class HTTPServer: @unchecked Sendable {
    public typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    public let port: UInt16
    public var handler: Handler = { _ in .notFound }
    public private(set) var problem: String?
    /// Called on a background queue when the listener starts or fails.
    public var onProblemChange: (@Sendable (String?) -> Void)?
    private let label: String
    private var listener: NWListener?
    private let queue: DispatchQueue

    public init(port: UInt16, label: String) {
        self.port = port
        self.label = label
        queue = DispatchQueue(label: "spotter.http.\(port)")
    }

    public func start() {
        stop()
        guard let p = NWEndpoint.Port(rawValue: port), port != 0 else {
            report("\(label): \(port) isn't a usable port.")
            return
        }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: p)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .failed(let error), .waiting(let error):
                    self.report("\(self.label) couldn't start on port \(self.port): \(error.localizedDescription)")
                case .ready:
                    self.report(nil)
                default: break
                }
            }
            l.start(queue: queue)
            listener = l
        } catch {
            report("\(label) couldn't start on port \(port): \(error.localizedDescription)")
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func report(_ message: String?) {
        problem = message
        onProblemChange?(message)
    }

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        // Drop connections that never finish sending a request.
        let deadline = DispatchWorkItem { c.cancel() }
        queue.asyncAfter(deadline: .now() + 15, execute: deadline)
        receive(c, buffered: Data(), deadline: deadline)
    }

    private func receive(_ c: NWConnection, buffered: Data, deadline: DispatchWorkItem) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
            guard let self, error == nil else { deadline.cancel(); c.cancel(); return }
            let received = buffered + (data ?? Data())
            switch HTTPRequestParser.parse(received) {
            case .incomplete:
                if done { deadline.cancel(); c.cancel() } else { self.receive(c, buffered: received, deadline: deadline) }
            case .tooLarge:
                deadline.cancel()
                self.send(c, .error(413, "request too large"))
            case .bad:
                deadline.cancel()
                self.send(c, .error(400, "bad request"))
            case .request(let request):
                deadline.cancel()
                let handler = self.handler
                Task {
                    let response = await handler(request)
                    self.send(c, response)
                }
            }
        }
    }

    private func send(_ c: NWConnection, _ response: HTTPResponse) {
        c.send(content: response.serialized(), completion: .contentProcessed { _ in c.cancel() })
    }
}
