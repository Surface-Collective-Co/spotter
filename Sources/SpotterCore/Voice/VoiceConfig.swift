import Foundation

/// Listening to the director on comms: whether Spotter follows the calls, and where it hears them.
public enum VoiceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Not listening.
    case off
    /// Shows what Spotter would do, without doing it. Good for a first Sunday.
    case listen
    /// Does what the director calls.
    case follow

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .off: return "Off"
        case .listen: return "Listen only"
        case .follow: return "Follow calls"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = VoiceMode(rawValue: raw) ?? .off
    }
}

/// What the director calls one camera or source: a number, a name, or both.
public struct VoiceCallName: Codable, Hashable, Sendable {
    /// nil = the number it gets from its place in the list.
    public var number: Int?
    /// "" = its button name.
    public var name: String

    public init(number: Int? = nil, name: String = "") {
        self.number = number.map { max(1, min(99, $0)) }
        self.name = name
    }

    enum CodingKeys: String, CodingKey { case number, name }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(number: try? c.decodeIfPresent(Int.self, forKey: .number),
                  name: (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "")
    }
}

public struct VoiceConfig: Codable, Hashable, Sendable {
    public var mode: VoiceMode
    /// The sound input Spotter listens to (its unique id on this Mac), and its name to show when it's missing.
    public var inputID: String
    public var inputName: String
    /// What the director calls each source, by its button's id (a camera's id for cameras).
    public var calls: [String: VoiceCallName]

    public init(mode: VoiceMode = .off, inputID: String = "", inputName: String = "", calls: [String: VoiceCallName] = [:]) {
        self.mode = mode; self.inputID = inputID; self.inputName = inputName; self.calls = calls
    }

    public func call(for id: UUID) -> VoiceCallName { calls[id.uuidString] ?? VoiceCallName() }

    public mutating func setCall(_ call: VoiceCallName, for id: UUID) {
        calls[id.uuidString] = call == VoiceCallName() ? nil : call
    }

    enum CodingKeys: String, CodingKey { case mode, inputID, inputName, calls }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(mode: (try? c.decodeIfPresent(VoiceMode.self, forKey: .mode)) ?? .off,
                  inputID: (try? c.decodeIfPresent(String.self, forKey: .inputID)) ?? "",
                  inputName: (try? c.decodeIfPresent(String.self, forKey: .inputName)) ?? "",
                  calls: (try? c.decodeIfPresent([String: VoiceCallName].self, forKey: .calls)) ?? [:])
    }
}

/// One thing the director can name: a switcher source, and for a camera Spotter runs, its shots and moves.
public struct VoiceSource: Equatable, Sendable {
    public struct Named: Equatable, Sendable {
        public var id: UUID
        public var name: String
        public init(id: UUID, name: String) { self.id = id; self.name = name }
    }

    /// The button's id (the camera's id for a camera).
    public var id: UUID
    /// Its button name, to say what happened.
    public var name: String
    public var source: String
    public var number: Int
    /// Names the director may use for it, besides the number.
    public var spokenNames: [String]
    /// Set when Spotter runs this camera.
    public var isCamera: Bool
    public var shots: [Named]
    public var moves: [Named]

    public init(id: UUID, name: String, source: String, number: Int, spokenNames: [String],
                isCamera: Bool = false, shots: [Named] = [], moves: [Named] = []) {
        self.id = id; self.name = name; self.source = source; self.number = number; self.spokenNames = spokenNames
        self.isCamera = isCamera; self.shots = shots; self.moves = moves
    }

    /// The sources the director can call, in the switcher strip's order. A number someone chose wins;
    /// the rest are numbered by their place in the list, skipping numbers already taken.
    public static func list(buttons: [SwitcherButtonConfig], cameras: [CameraConfig], voice: VoiceConfig) -> [VoiceSource] {
        let chosen = Set(buttons.compactMap { voice.call(for: $0.id).number })
        var taken = Set<Int>()
        var next = 1
        var result: [VoiceSource] = []
        for (index, button) in buttons.enumerated() {
            let call = voice.call(for: button.id)
            var number: Int
            if let n = call.number, !taken.contains(n) {
                number = n
            } else {
                number = max(next, index + 1)
                while chosen.contains(number) || taken.contains(number) { number += 1 }
            }
            taken.insert(number)
            next = max(next, number + 1)
            let camera = cameras.first { $0.id == button.id }
            var names = [button.name]
            let own = call.name.trimmingCharacters(in: .whitespaces)
            if !own.isEmpty { names.insert(own, at: 0) }
            let turns = camera?.turns ?? false
            result.append(VoiceSource(
                id: button.id, name: button.name, source: button.source, number: number, spokenNames: names,
                isCamera: turns,
                shots: turns ? (camera?.usableShots ?? []).map { Named(id: $0.id, name: $0.name) } : [],
                moves: turns ? (camera?.usableMoves ?? []).map { Named(id: $0.id, name: $0.name) } : []))
        }
        return result
    }
}
