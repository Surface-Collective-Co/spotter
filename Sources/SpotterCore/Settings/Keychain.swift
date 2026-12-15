import Foundation
import Security

/// Stores camera passwords in the Mac's keychain rather than the settings file.
public enum PasswordStore {
    static let service = "Spotter camera login"

    public static func password(for account: String) -> String? {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                  kSecAttrAccount: account, kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    public static func setPassword(_ password: String?, for account: String) {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(q as CFDictionary)
        guard let password, !password.isEmpty else { return }
        var add = q
        add[kSecValueData] = Data(password.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// The Claude key, kept in the Mac's keychain. Someone pastes it into Setup on that Mac.
public enum ClaudeKey {
    static let service = "Spotter Claude key"
    static let account = "Claude API key"

    public static func key() -> String? {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                  kSecAttrAccount: account, kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    public static func setKey(_ key: String?) {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(q as CFDictionary)
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return }
        var add = q
        add[kSecValueData] = Data(key.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    /// The key from the keychain, else ANTHROPIC_API_KEY or ANTHROPIC_AUTH_TOKEN (for test copies).
    public static func credential(environment: [String: String] = ProcessInfo.processInfo.environment) -> ClaudeClient.Credential? {
        if let k = key(), !k.isEmpty { return .apiKey(k) }
        if let k = environment["ANTHROPIC_API_KEY"], !k.isEmpty { return .apiKey(k) }
        if let t = environment["ANTHROPIC_AUTH_TOKEN"], !t.isEmpty { return .bearer(t) }
        return nil
    }
}
