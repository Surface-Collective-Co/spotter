import CryptoKit
import Foundation

public enum VideoCodec: String, Codable, Sendable { case h264, h265 }

/// The video part of a camera's SDP description.
public struct SDPVideo: Equatable, Sendable {
    public var codec: VideoCodec
    public var payloadType: Int
    public var control: String?
    /// H.264: [SPS, PPS]. H.265: [VPS, SPS, PPS]. May be empty when the camera sends them in-band.
    public var parameterSets: [[UInt8]]

    public static func parse(_ sdp: String) -> SDPVideo? {
        var inVideo = false
        var pt: Int?
        var codec: VideoCodec?
        var control: String?
        var fmtp: String?
        for raw in sdp.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("m=") {
                if inVideo, codec != nil { break }  // finished the first usable video section
                inVideo = line.hasPrefix("m=video")
                if inVideo {
                    let parts = line.split(separator: " ")
                    pt = parts.count > 3 ? Int(parts[3]) : nil
                }
                continue
            }
            guard inVideo else { continue }
            if line.hasPrefix("a=rtpmap:") {
                let body = line.dropFirst("a=rtpmap:".count)
                let parts = body.split(separator: " ", maxSplits: 1)
                let name = parts.count > 1 ? parts[1].uppercased() : ""
                if name.hasPrefix("H264") { codec = .h264; pt = Int(parts[0]) ?? pt }
                if name.hasPrefix("H265") || name.hasPrefix("HEVC") { codec = .h265; pt = Int(parts[0]) ?? pt }
            } else if line.hasPrefix("a=fmtp:") {
                fmtp = String(line.dropFirst("a=fmtp:".count))
            } else if line.hasPrefix("a=control:") {
                control = String(line.dropFirst("a=control:".count))
            }
        }
        guard let codec, let pt else { return nil }
        var sets: [[UInt8]] = []
        if let fmtp {
            let params = Self.fmtpParameters(fmtp)
            switch codec {
            case .h264:
                if let s = params["sprop-parameter-sets"] {
                    sets = s.split(separator: ",").compactMap { Data(base64Encoded: Self.padBase64(String($0))).map { [UInt8]($0) } }
                }
            case .h265:
                for key in ["sprop-vps", "sprop-sps", "sprop-pps"] {
                    if let v = params[key], let d = Data(base64Encoded: Self.padBase64(v)) { sets.append([UInt8](d)) }
                }
            }
        }
        return SDPVideo(codec: codec, payloadType: pt, control: control, parameterSets: sets)
    }

    static func fmtpParameters(_ fmtp: String) -> [String: String] {
        // "96 packetization-mode=1;profile-level-id=...;sprop-parameter-sets=Z0..,aM.."
        let afterPT = fmtp.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) ?? fmtp
        var out: [String: String] = [:]
        for pair in afterPT.split(separator: ";") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            out[kv[0].trimmingCharacters(in: .whitespaces).lowercased()] = kv[1].trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    static func padBase64(_ s: String) -> String {
        let r = s.count % 4
        return r == 0 ? s : s + String(repeating: "=", count: 4 - r)
    }
}

/// An RTSP URL split into the parts the client needs, with any user:password removed.
public struct RTSPURL: Equatable, Sendable {
    public var host: String
    public var port: UInt16
    /// The URL to put in requests (no credentials).
    public var requestURL: String
    public var user: String?
    public var password: String?

    public init?(_ string: String, user: String? = nil, password: String? = nil) {
        guard var comps = URLComponents(string: string), comps.scheme?.lowercased() == "rtsp", let host = comps.host, !host.isEmpty else { return nil }
        self.host = host
        self.port = UInt16(comps.port ?? 554)
        self.user = comps.user.flatMap { $0.removingPercentEncoding } ?? user
        self.password = comps.password.flatMap { $0.removingPercentEncoding } ?? password
        comps.user = nil
        comps.password = nil
        guard let clean = comps.string else { return nil }
        self.requestURL = clean
    }

    /// Resolves an SDP `a=control` value against the base URL.
    public static func resolve(control: String?, base: String) -> String {
        guard let control, !control.isEmpty, control != "*" else { return base }
        if control.lowercased().hasPrefix("rtsp://") { return control }
        return base.hasSuffix("/") ? base + control : base + "/" + control
    }
}

/// HTTP-style Basic and Digest authentication, as RTSP cameras use it.
public struct RTSPAuth: Sendable {
    public enum Scheme: Sendable, Equatable { case basic, digest(realm: String, nonce: String, qop: String?, opaque: String?) }
    public let scheme: Scheme
    public let user: String
    public let password: String
    private var nonceCount = 0

    public init?(challenge: String, user: String, password: String) {
        let trimmed = challenge.trimmingCharacters(in: .whitespaces)
        if trimmed.lowercased().hasPrefix("digest") {
            let p = Self.params(String(trimmed.dropFirst(6)))
            guard let realm = p["realm"], let nonce = p["nonce"] else { return nil }
            let qop = p["qop"].flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.contains("auth") ? "auth" : nil }
            scheme = .digest(realm: realm, nonce: nonce, qop: qop, opaque: p["opaque"])
        } else if trimmed.lowercased().hasPrefix("basic") {
            scheme = .basic
        } else {
            return nil
        }
        self.user = user
        self.password = password
    }

    public mutating func header(method: String, uri: String, cnonce: String = String(UInt32.random(in: 0...UInt32.max), radix: 16)) -> String {
        switch scheme {
        case .basic:
            return "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
        case .digest(let realm, let nonce, let qop, let opaque):
            let ha1 = Self.md5("\(user):\(realm):\(password)")
            let ha2 = Self.md5("\(method):\(uri)")
            var h = "Digest username=\"\(user)\", realm=\"\(realm)\", nonce=\"\(nonce)\", uri=\"\(uri)\""
            if let qop {
                nonceCount += 1
                let nc = String(format: "%08x", nonceCount)
                let response = Self.md5("\(ha1):\(nonce):\(nc):\(cnonce):\(qop):\(ha2)")
                h += ", qop=\(qop), nc=\(nc), cnonce=\"\(cnonce)\", response=\"\(response)\""
            } else {
                h += ", response=\"\(Self.md5("\(ha1):\(nonce):\(ha2)"))\""
            }
            if let opaque { h += ", opaque=\"\(opaque)\"" }
            return h
        }
    }

    static func md5(_ s: String) -> String {
        Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func params(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        var i = s.startIndex
        while i < s.endIndex {
            while i < s.endIndex, s[i] == " " || s[i] == "," { i = s.index(after: i) }
            guard let eq = s[i...].firstIndex(of: "=") else { break }
            let key = s[i..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            var j = s.index(after: eq)
            var value = ""
            if j < s.endIndex, s[j] == "\"" {
                j = s.index(after: j)
                let end = s[j...].firstIndex(of: "\"") ?? s.endIndex
                value = String(s[j..<end])
                i = end < s.endIndex ? s.index(after: end) : end
            } else {
                let end = s[j...].firstIndex(of: ",") ?? s.endIndex
                value = s[j..<end].trimmingCharacters(in: .whitespaces)
                i = end
            }
            out[key] = value
        }
        return out
    }
}

/// A parsed RTSP response.
public struct RTSPResponse: Sendable {
    public var status: Int
    public var reason: String
    public var headers: [String: String]  // lower-cased names
    public var body: Data

    public var cseq: Int? { headers["cseq"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } }
}

/// Splits the TCP stream from an RTSP server into RTSP responses and interleaved RTP packets.
public struct RTSPStreamParser {
    public enum Item { case response(RTSPResponse), interleaved(channel: UInt8, payload: [UInt8]) }
    private var buffer: [UInt8] = []

    public init() {}

    public mutating func push(_ bytes: [UInt8]) -> [Item] {
        buffer += bytes
        var out: [Item] = []
        while !buffer.isEmpty {
            if buffer[0] == 0x24 {  // '$'
                guard buffer.count >= 4 else { break }
                let len = Int(buffer[2]) << 8 | Int(buffer[3])
                guard buffer.count >= 4 + len else { break }
                out.append(.interleaved(channel: buffer[1], payload: Array(buffer[4..<(4 + len)])))
                buffer.removeFirst(4 + len)
            } else if buffer.starts(with: Array("RTSP/".utf8)) {
                guard let end = Self.headerEnd(buffer) else { break }
                let head = String(decoding: buffer[0..<end], as: UTF8.self)
                var lines = head.components(separatedBy: "\r\n")
                let statusLine = lines.removeFirst().split(separator: " ", maxSplits: 2)
                var headers: [String: String] = [:]
                for l in lines where !l.isEmpty {
                    guard let c = l.firstIndex(of: ":") else { continue }
                    headers[l[..<c].lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
                }
                let bodyLen = Int(headers["content-length"] ?? "0") ?? 0
                let total = end + 4 + bodyLen
                guard buffer.count >= total else { break }
                let status = statusLine.count > 1 ? Int(statusLine[1]) ?? 0 : 0
                let reason = statusLine.count > 2 ? String(statusLine[2]) : ""
                out.append(.response(RTSPResponse(status: status, reason: reason, headers: headers,
                                                  body: Data(buffer[(end + 4)..<total]))))
                buffer.removeFirst(total)
            } else if buffer.count < 5 && Array("RTSP/".utf8).starts(with: buffer) {
                break  // the start of a response; wait for the rest
            } else {
                // Out of step (or a server request we don't handle): skip to the next marker.
                let next = buffer.dropFirst().firstIndex { $0 == 0x24 || $0 == 0x52 }  // '$' or 'R'
                if let next { buffer.removeFirst(next) } else { buffer.removeAll() }
            }
        }
        return out
    }

    static func headerEnd(_ b: [UInt8]) -> Int? {
        guard b.count >= 4 else { return nil }
        for i in 0...(b.count - 4) where b[i] == 13 && b[i + 1] == 10 && b[i + 2] == 13 && b[i + 3] == 10 { return i }
        return nil
    }
}
