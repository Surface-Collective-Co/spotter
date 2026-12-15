import CryptoKit
import Foundation

/// A phone that was paired with this Spotter. Only a hash of its key is kept.
public struct PairedDevice: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var keyHash: String
    public var pairedAt: Date

    public init(id: UUID = UUID(), name: String, keyHash: String, pairedAt: Date = Date()) {
        self.id = id; self.name = name; self.keyHash = keyHash; self.pairedAt = pairedAt
    }
}

extension PairedDevice {
    enum CodingKeys: String, CodingKey { case id, name, keyHash, pairedAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
                  name: try c.decodeIfPresent(String.self, forKey: .name) ?? "Phone",
                  keyHash: try c.decodeIfPresent(String.self, forKey: .keyHash) ?? "",
                  pairedAt: (try? c.decodeIfPresent(Date.self, forKey: .pairedAt)) ?? Date())
    }
}

/// Phone companion settings.
public struct CompanionConfig: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var port: Int
    public var devices: [PairedDevice]
    /// Reach this Spotter from anywhere through the relay (phones off the church network, Claude).
    public var anywhere: Bool
    /// The relay this Mac reaches out through (a small server you run: relay/relay.mjs). Empty until set.
    public var relayURL: String
    /// This Mac's site on the relay (its secret is in the Keychain).
    public var siteID: String
    /// Claude connections (each one a signed-in Claude account).
    public var claudeGrants: [ConnectorGrant]

    public static let defaultPort = 52392
    public static func relaySecretAccount(site: String) -> String { "relay-site-secret:" + site }

    public init(enabled: Bool = false, port: Int = CompanionConfig.defaultPort, devices: [PairedDevice] = [],
                anywhere: Bool = false, relayURL: String = "", siteID: String = "",
                claudeGrants: [ConnectorGrant] = []) {
        self.enabled = enabled; self.port = port; self.devices = devices
        self.anywhere = anywhere; self.relayURL = relayURL; self.siteID = siteID; self.claudeGrants = claudeGrants
    }

    /// The paired phone holding this key, if any.
    public func device(forKey key: String?) -> PairedDevice? {
        guard let key, !key.isEmpty else { return nil }
        let hash = PairingDesk.hash(key)
        return devices.first { !$0.keyHash.isEmpty && $0.keyHash == hash }
    }
}

extension CompanionConfig {
    enum CodingKeys: String, CodingKey { case enabled, port, devices, anywhere, relayURL, siteID, claudeGrants }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CompanionConfig()
        self.init(enabled: (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? d.enabled,
                  port: (try? c.decodeIfPresent(Int.self, forKey: .port)) ?? d.port,
                  devices: (try? c.decodeIfPresent([PairedDevice].self, forKey: .devices)) ?? [],
                  anywhere: (try? c.decodeIfPresent(Bool.self, forKey: .anywhere)) ?? d.anywhere,
                  relayURL: (try? c.decodeIfPresent(String.self, forKey: .relayURL)) ?? d.relayURL,
                  siteID: (try? c.decodeIfPresent(String.self, forKey: .siteID)) ?? d.siteID,
                  claudeGrants: (try? c.decodeIfPresent([ConnectorGrant].self, forKey: .claudeGrants)) ?? [])
    }
}

/// Hands out short pairing codes and swaps a correct one for a long-lived phone key.
/// A code works once, only for a few minutes, and only after someone asked for it on the Mac
/// (or on an already-paired phone). Too many wrong guesses closes pairing.
public struct PairingDesk: Sendable {
    public struct Code: Equatable, Sendable {
        public var digits: String
        public var expiresAt: Double
    }

    public enum Outcome: Equatable, Sendable {
        case paired(device: PairedDevice, key: String)
        case wrongCode
        case noCodeOpen
        case tooManyTries
    }

    public private(set) var open: Code?
    private var wrongGuesses = 0
    public static let lifetime: Double = 10 * 60
    public static let maxWrongGuesses = 8

    public init() {}

    /// Opens pairing with a new six-digit code (replacing any open one).
    public mutating func openCode(now: Double, digits: String? = nil) -> Code {
        let d = digits ?? String(format: "%06d", Int.random(in: 0..<1_000_000))
        let code = Code(digits: d, expiresAt: now + Self.lifetime)
        open = code
        wrongGuesses = 0
        return code
    }

    public mutating func close() { open = nil; wrongGuesses = 0 }

    /// The open code, if it hasn't run out.
    public mutating func current(now: Double) -> Code? {
        if let code = open, now >= code.expiresAt { open = nil }
        return open
    }

    public enum Check: Equatable, Sendable { case ok, wrongCode, noCodeOpen, tooManyTries }

    /// Uses up the open code if the guess matches it.
    public mutating func use(_ guess: String, now: Double) -> Check {
        guard let code = current(now: now) else { return .noCodeOpen }
        let cleaned = guess.filter(\.isNumber)
        guard cleaned == code.digits else {
            wrongGuesses += 1
            if wrongGuesses >= Self.maxWrongGuesses {
                open = nil
                return .tooManyTries
            }
            return .wrongCode
        }
        open = nil
        wrongGuesses = 0
        return .ok
    }

    public mutating func redeem(_ guess: String, name: String, now: Double) -> Outcome {
        switch use(guess, now: now) {
        case .noCodeOpen: return .noCodeOpen
        case .wrongCode: return .wrongCode
        case .tooManyTries: return .tooManyTries
        case .ok: break
        }
        let key = Self.newKey()
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let device = PairedDevice(name: trimmed.isEmpty ? "Phone" : String(trimmed.prefix(40)), keyHash: Self.hash(key))
        return .paired(device: device, key: key)
    }

    /// 32 random bytes, URL-safe base64.
    public static func newKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func hash(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
