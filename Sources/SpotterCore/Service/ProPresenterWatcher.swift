import Foundation

/// Matches ProPresenter presentation titles against keyword lists to pick a service mode.
public enum CueMatcher {
    public static func mode(forTitle title: String, config: CueSyncConfig) -> ServiceMode? {
        let words = normalized(title)
        let checks: [(ServiceMode, String)] = [
            (.worship, config.worshipKeywords),
            (.preaching, config.preachingKeywords),
            (.announcements, config.announcementsKeywords),
            (.prayer, config.prayerKeywords),
            (.invitation, config.invitationKeywords),
        ]
        let modes = checks.compactMap { mode, list -> ServiceMode? in
            let keywords = list.split(separator: ",").map { normalized(String($0)) }
            return keywords.contains { !$0.isEmpty && " \(words) ".contains(" \($0) ") } ? mode : nil
        }
        return modes.count == 1 ? modes.first : nil
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    /// Extracts the active presentation name from ProPresenter's `/v1/presentation/active` JSON.
    public static func parsePresentationName(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let pres = obj["presentation"] as? [String: Any] {
            if let id = pres["id"] as? [String: Any], let name = id["name"] as? String { return name }
            if let name = pres["name"] as? String { return name }
        }
        if let id = obj["id"] as? [String: Any], let name = id["name"] as? String { return name }
        if let name = obj["name"] as? String { return name }
        return nil
    }
}
