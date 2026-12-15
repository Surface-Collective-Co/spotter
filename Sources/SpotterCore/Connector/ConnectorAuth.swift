import CryptoKit
import Foundation

/// One Claude account that signed in to this Spotter. Only hashes of its refresh keys are kept.
public struct ConnectorGrant: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var refreshHash: String
    /// The refresh key before the last rotation, still accepted once in case Claude never saw the new one.
    public var previousRefreshHash: String?
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String = "Claude", refreshHash: String, previousRefreshHash: String? = nil,
                createdAt: Date = Date()) {
        self.id = id; self.name = name; self.refreshHash = refreshHash
        self.previousRefreshHash = previousRefreshHash; self.createdAt = createdAt
    }
}

extension ConnectorGrant {
    enum CodingKeys: String, CodingKey { case id, name, refreshHash, previousRefreshHash, createdAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
                  name: try c.decodeIfPresent(String.self, forKey: .name) ?? "Claude",
                  refreshHash: try c.decodeIfPresent(String.self, forKey: .refreshHash) ?? "",
                  previousRefreshHash: try c.decodeIfPresent(String.self, forKey: .previousRefreshHash),
                  createdAt: (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date())
    }
}

/// Where this Spotter is reached from, worked out per request: through the relay
/// (https://…/s/<site>) or directly (http://<mac>:<port>).
public struct ConnectorAddress: Equatable, Sendable {
    /// e.g. https://relay.example.org/s/abc123
    public var base: String

    public init(base: String) {
        self.base = base.hasSuffix("/") ? String(base.dropLast()) : base
    }

    public static func of(_ request: HTTPRequest) -> ConnectorAddress? {
        if let b = request.headers[RelayWire.publicBaseHeader], !b.isEmpty { return ConnectorAddress(base: b) }
        guard let host = request.headers["host"], !host.isEmpty,
              host.allSatisfy({ $0.isLetter || $0.isNumber || ".:-[]".contains($0) }) else { return nil }
        return ConnectorAddress(base: "http://" + host)
    }

    public var mcpURL: String { base + "/mcp" }

    private var split: (origin: String, path: String) {
        guard let url = URL(string: base), let scheme = url.scheme, let host = url.host else { return (base, "") }
        let port = url.port.map { ":\($0)" } ?? ""
        let h = host.contains(":") ? "[\(host)]" : host
        return ("\(scheme)://\(h)\(port)", url.path == "/" ? "" : url.path)
    }

    /// RFC 9728: the metadata for https://host/s/abc/mcp lives at https://host/.well-known/oauth-protected-resource/s/abc/mcp.
    public var protectedResourceMetadataURL: String {
        let (origin, path) = split
        return origin + "/.well-known/oauth-protected-resource" + path + "/mcp"
    }

    public var protectedResourceMetadata: [String: Any] {
        ["resource": mcpURL, "authorization_servers": [base], "scopes_supported": ["spotter"],
         "bearer_methods_supported": ["header"], "resource_name": "Spotter"]
    }

    public var authorizationServerMetadata: [String: Any] {
        ["issuer": base,
         "authorization_endpoint": base + "/oauth/authorize",
         "token_endpoint": base + "/oauth/token",
         "registration_endpoint": base + "/oauth/register",
         "response_types_supported": ["code"],
         "grant_types_supported": ["authorization_code", "refresh_token"],
         "code_challenge_methods_supported": ["S256"],
         "token_endpoint_auth_methods_supported": ["none"],
         "scopes_supported": ["spotter"]]
    }
}

/// Sign-in for Claude connectors (OAuth 2.1 with PKCE). The person connecting proves they may
/// use this Spotter by typing a short code from the Mac or a paired phone.
public struct ConnectorAuth: Sendable {
    struct AuthCode: Sendable {
        var clientID: String
        var redirectURI: String
        var challenge: String
        var expiresAt: Double
    }

    public var connectCodes = PairingDesk()
    private var authCodes: [String: AuthCode] = [:]
    /// access key hash → (grant, expiry)
    private var accessKeys: [String: (grant: UUID, expiresAt: Double)] = [:]
    public static let accessLifetime: Double = 3600
    public static let authCodeLifetime: Double = 300

    public init() {}

    // MARK: Redirects

    /// Only Claude's own callback, and loopback (Claude Code), may receive a sign-in code.
    public static func allowedRedirect(_ uri: String) -> Bool {
        if uri == "https://claude.ai/api/mcp/auth_callback" || uri == "https://claude.com/api/mcp/auth_callback" { return true }
        guard let url = URL(string: uri), url.scheme == "http", url.fragment == nil,
              let host = url.host, ["localhost", "127.0.0.1", "::1"].contains(host) else { return false }
        return true
    }

    // MARK: Registration (stateless: the redirect address is what's checked)

    public static func register(_ body: Data) -> HTTPResponse {
        guard let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let uris = obj["redirect_uris"] as? [String], !uris.isEmpty else {
            return .json(400, ["error": "invalid_client_metadata", "error_description": "redirect_uris is required"])
        }
        guard uris.allSatisfy(allowedRedirect) else {
            return .json(400, ["error": "invalid_redirect_uri", "error_description": "Spotter only signs in Claude."])
        }
        var out: [String: Any] = [
            "client_id": "spotter-" + PairingDesk.newKey().prefix(22),
            "client_id_issued_at": Int(Date().timeIntervalSince1970),
            "redirect_uris": uris,
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "none",
        ]
        if let name = obj["client_name"] as? String { out["client_name"] = name }
        return .json(201, out)
    }

    // MARK: Authorize

    public enum AuthorizeProblem: Error, Equatable {
        /// Can't send the person back to Claude; show the message on the page.
        case badRequest(String)
        /// Ask for the code again with this message.
        case retry(String)
    }

    /// Checks the request Claude sent the person's browser with.
    public static func validate(_ p: [String: String]) -> AuthorizeProblem? {
        guard p["response_type"] == "code" else { return .badRequest("Claude asked in a way Spotter doesn't support.") }
        guard let r = p["redirect_uri"], allowedRedirect(r) else { return .badRequest("Only Claude can connect to Spotter.") }
        guard let c = p["client_id"], !c.isEmpty else { return .badRequest("Claude didn't say who it is.") }
        guard p["code_challenge_method"] == "S256", let ch = p["code_challenge"], ch.count >= 43 else {
            return .badRequest("Claude's sign-in request is missing its safety check.")
        }
        return nil
    }

    /// The person typed a connect code: on success, the address to send their browser back to Claude.
    public mutating func approve(_ p: [String: String], code: String, issuer: String, now: Double) -> Result<String, AuthorizeProblem> {
        if let problem = Self.validate(p) { return .failure(problem) }
        switch connectCodes.use(code, now: now) {
        case .ok: break
        case .wrongCode: return .failure(.retry("That code isn't right. Check it and try again."))
        case .noCodeOpen: return .failure(.retry("There's no code waiting. Get a new one from the Spotter Mac or your paired phone."))
        case .tooManyTries: return .failure(.retry("Too many wrong codes. Get a new code and try again."))
        }
        let authCode = PairingDesk.newKey()
        authCodes = authCodes.filter { $0.value.expiresAt > now }
        authCodes[PairingDesk.hash(authCode)] = AuthCode(clientID: p["client_id"]!, redirectURI: p["redirect_uri"]!,
                                                         challenge: p["code_challenge"]!, expiresAt: now + Self.authCodeLifetime)
        var c = URLComponents(string: p["redirect_uri"]!)!
        c.queryItems = (c.queryItems ?? []) + [URLQueryItem(name: "code", value: authCode)]
            + (p["state"].map { [URLQueryItem(name: "state", value: $0)] } ?? [])
            + [URLQueryItem(name: "iss", value: issuer)]
        return .success(c.url!.absoluteString)
    }

    // MARK: Token

    public static func s256(_ verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func form(_ body: Data) -> [String: String] {
        var out: [String: String] = [:]
        for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            out[HTTPRequestParser.decode(String(kv[0]))] = kv.count == 2 ? HTTPRequestParser.decode(String(kv[1])) : ""
        }
        return out
    }

    private static func oauthError(_ code: String, _ text: String) -> HTTPResponse {
        .json(400, ["error": code, "error_description": text])
    }

    /// The token endpoint. `grants` is the saved list; it changes when someone signs in or a key rotates.
    public mutating func token(_ f: [String: String], grants: inout [ConnectorGrant], now: Double) -> HTTPResponse {
        switch f["grant_type"] {
        case "authorization_code":
            guard let code = f["code"], let entry = authCodes.removeValue(forKey: PairingDesk.hash(code)),
                  entry.expiresAt > now else { return Self.oauthError("invalid_grant", "That sign-in has expired. Connect again.") }
            guard f["redirect_uri"] == nil || f["redirect_uri"] == entry.redirectURI,
                  f["client_id"] == nil || f["client_id"] == entry.clientID else {
                return Self.oauthError("invalid_grant", "The sign-in doesn't match.")
            }
            guard let verifier = f["code_verifier"], Self.s256(verifier) == entry.challenge else {
                return Self.oauthError("invalid_grant", "The sign-in safety check failed.")
            }
            let refresh = PairingDesk.newKey()
            let grant = ConnectorGrant(refreshHash: PairingDesk.hash(refresh), createdAt: Date())
            grants.append(grant)
            return issue(grant: grant.id, refresh: refresh, now: now)
        case "refresh_token":
            guard let rt = f["refresh_token"] else { return Self.oauthError("invalid_request", "refresh_token is missing") }
            let h = PairingDesk.hash(rt)
            guard let i = grants.firstIndex(where: { $0.refreshHash == h || ($0.previousRefreshHash.map { $0 == h } ?? false) }) else {
                return Self.oauthError("invalid_grant", "This connection was removed. Connect again.")
            }
            if grants[i].previousRefreshHash == h {
                // The old key came back: Claude never got the newer one. Its newer one is now dropped.
                grants[i].previousRefreshHash = nil
            } else {
                grants[i].previousRefreshHash = grants[i].refreshHash
            }
            let refresh = PairingDesk.newKey()
            grants[i].refreshHash = PairingDesk.hash(refresh)
            return issue(grant: grants[i].id, refresh: refresh, now: now)
        default:
            return .json(400, ["error": "unsupported_grant_type"])
        }
    }

    private mutating func issue(grant: UUID, refresh: String, now: Double) -> HTTPResponse {
        let access = PairingDesk.newKey()
        accessKeys = accessKeys.filter { $0.value.expiresAt > now }
        accessKeys[PairingDesk.hash(access)] = (grant, now + Self.accessLifetime)
        return .json(200, ["access_token": access, "token_type": "Bearer", "expires_in": Int(Self.accessLifetime),
                           "refresh_token": refresh, "scope": "spotter"])
    }

    /// Which connection an access key belongs to, if it's current and the connection still exists.
    public func grant(for accessKey: String?, grants: [ConnectorGrant], now: Double) -> ConnectorGrant? {
        guard let key = accessKey, let entry = accessKeys[PairingDesk.hash(key)], entry.expiresAt > now else { return nil }
        return grants.first { $0.id == entry.grant }
    }

    public mutating func forget(grant: UUID) {
        accessKeys = accessKeys.filter { $0.value.grant != grant }
    }
}
