import Foundation

/// Puts the lyrics key back the way it should be, so nobody has to understand the switcher's panel.
/// On a Ross:
/// RossTalk can set a key's source and blend, and run a custom control recorded on the switcher for
/// the rest (key type, clip, gain, transparency, mask). It can't read any of them back.
public struct KeyRepairConfig: Codable, Hashable, Sendable {
    /// The keyer's Mode setting. Additive adds the lyrics to the picture, like a blend mode.
    public enum Blend: String, Codable, CaseIterable, Sendable {
        case normal, additive, full
        case leaveAlone = "leave_alone"

        /// RossTalk's word for it; nil means don't touch it.
        var rossName: String? {
            switch self {
            case .normal: return "NORMAL"
            case .additive: return "ADDITIVE"
            case .full: return "FULL"
            case .leaveAlone: return nil
            }
        }
    }

    /// Repair the key by itself whenever lyrics come on. Off until someone turns it on, because a
    /// church may have set its key up differently on purpose.
    public var enabled: Bool
    public var key: Int {
        didSet { if key != oldValue { atemLook = nil } }  // that was another key's look
    }
    public var blend: Blend
    /// The switcher input the lyrics come in on. Also how Spotter notices lyrics turned on at the panel.
    public var input: Int?
    /// A custom control recorded on the switcher that sets the rest of the key.
    public var controlBank: Int
    public var controlNumber: Int?
    /// ATEM only: how the key looked when someone pressed "Remember how lyrics look now". An ATEM
    /// can be asked for every setting, so this replaces the blend, input and recording above.
    public var atemLook: AtemKeyLook?

    public static let inputs = 1...24
    public static let banks = 1...16
    public static let controls = 1...99

    public init(enabled: Bool = false, key: Int = 1, blend: Blend = .normal, input: Int? = nil,
                controlBank: Int = 1, controlNumber: Int? = nil, atemLook: AtemKeyLook? = nil) {
        self.enabled = enabled
        self.key = max(1, min(8, key))
        self.atemLook = atemLook
        self.blend = blend
        self.input = input.flatMap { Self.inputs.contains($0) ? $0 : nil }
        self.controlBank = max(Self.banks.lowerBound, min(Self.banks.upperBound, controlBank))
        self.controlNumber = controlNumber.flatMap { Self.controls.contains($0) ? $0 : nil }
    }

    enum CodingKeys: String, CodingKey { case enabled, key, blend, input, controlBank, controlNumber, atemLook }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(enabled: (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false,
                  key: (try? c.decodeIfPresent(Int.self, forKey: .key)) ?? 1,
                  blend: (try? c.decodeIfPresent(Blend.self, forKey: .blend)) ?? .normal,
                  input: try? c.decodeIfPresent(Int.self, forKey: .input),
                  controlBank: (try? c.decodeIfPresent(Int.self, forKey: .controlBank)) ?? 1,
                  controlNumber: try? c.decodeIfPresent(Int.self, forKey: .controlNumber),
                  atemLook: try? c.decodeIfPresent(AtemKeyLook.self, forKey: .atemLook))
    }

    /// How long the switcher gets to finish the recording before Spotter goes on.
    public static let recordingSeconds = 0.6

    /// Sent first, then given `recordingSeconds` to finish. Empty when there's no recording.
    public func recordingCommands() -> [String] {
        controlNumber.map { [RossTalk.customControl(bank: controlBank, number: $0)] } ?? []
    }

    /// Sent after the recording. The source goes before the blend: picking a different source
    /// puts the blend back to Normal on the switcher.
    public func settingCommands(me: Int) -> [String] {
        var lines: [String] = []
        if let input { lines.append(RossTalk.keySource(me: me, key: key, source: RossTalk.input(input))) }
        if let mode = blend.rossName { lines.append(RossTalk.keyMode(me: me, key: key, mode: mode)) }
        return lines
    }
}

/// Notices, from tally, the moment lyrics come on that Spotter didn't put there itself.
public struct LyricsWatch: Sendable {
    /// After any repair, lyrics coming on are already right; repairing again could flicker on screen.
    public static let quietSeconds = 5.0
    private var wasOn: Bool?
    private var lastRepair = -Double.infinity

    public init() {}

    public mutating func noteRepair(now: Double) { lastRepair = now }

    /// `on` is whether the lyrics input is on program, or nil while the switcher hasn't said.
    /// True once, when it goes from off to on (never for lyrics that were already up at the start).
    public mutating func cameOn(_ on: Bool?, now: Double) -> Bool {
        defer { wasOn = on }
        return wasOn == false && on == true && now - lastRepair >= Self.quietSeconds
    }
}
