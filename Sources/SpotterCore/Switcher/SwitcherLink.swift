import Foundation

/// Who made the switcher.
public enum SwitcherMake: String, Codable, CaseIterable, Identifiable, Sendable {
    case ross, atem

    public var id: String { rawValue }
    public var title: String { self == .ross ? "Ross Carbonite" : "Blackmagic ATEM" }
    public var shortName: String { self == .ross ? "Ross" : "ATEM" }
    public var defaultPort: Int { self == .ross ? Int(RossTalk.defaultPort) : Int(AtemPacket.defaultPort) }

    /// Keys a button can use. On an ATEM, 1-4 are its upstream keys and 5-8 its downstream keys 1-4.
    public var keys: ClosedRange<Int> { self == .ross ? 1...4 : 1...8 }
    public var mixEffects: ClosedRange<Int> { self == .ross ? 1...3 : 1...4 }
    /// Input numbers cameras can be plugged into.
    public var inputs: ClosedRange<Int> { self == .ross ? 1...24 : 1...40 }

    public func keyName(_ n: Int) -> String {
        self == .atem && n > 4 ? "Downstream key \(n - 4)" : "Key \(n)"
    }

    /// Whether a button's source runs something (a macro, a memory) instead of being a picture.
    public func runsCommand(_ source: String) -> Bool {
        switch self {
        case .ross: return RossTalk.specialCommands(for: source, defaultME: 1) != nil
        case .atem:
            switch AtemButton(source) {
            case .macro, .output: return true
            default: return false
            }
        }
    }

    /// The number this source has in the switcher's tally, if it has one.
    public func tallyNumber(_ source: String) -> Int? {
        if self == .atem, case .picture(let id) = AtemButton(source) { return Int(id) }
        return RossTalk.inputNumber(source)
    }

    /// Whether this switcher understands a button's source at all.
    public func understands(_ source: String) -> Bool {
        self == .ross || AtemButton(source) != nil
    }

    /// What would be sent, for the rehearsal timeline.
    public func describe(_ actions: [SwitcherAction], me: Int) -> String {
        switch self {
        case .ross: return actions.flatMap { RossTalk.lines(for: $0, me: me) }.joined(separator: " · ")
        case .atem: return actions.map(\.plainWords).joined(separator: " · ")
        }
    }
}

/// Something to ask a switcher to do, whoever made it.
public enum SwitcherAction: Equatable, Sendable {
    /// How a smooth change is made. `dissolve` asks a Ross for a plain dissolve too; otherwise it
    /// uses whatever kind of transition is set on its panel. An ATEM always mixes.
    public struct Mix: Equatable, Sendable {
        public var frames: Int
        public var dissolve: Bool
        public init(frames: Int, dissolve: Bool = false) { self.frames = frames; self.dissolve = dissolve }
    }

    /// Put a picture on the screen: a smooth mix, or a straight cut when `mix` is nil.
    case take(source: String, mix: Mix?)
    /// Line a picture up next.
    case preview(source: String)
    /// Change to whatever is lined up: a transition this many frames long, or a cut when nil.
    case transition(frames: Int?)
    case fadeToBlack
    /// Fade a key on or off. `frames` is used where the key has no fade length of its own.
    case key(Int, on: Bool, frames: Int)
    /// A button that runs something on the switcher instead of showing a picture.
    case run(source: String)
    /// The recording (Ross only) that sets what can't be set from here.
    case repairRecording(KeyRepairConfig)
    case repairKey(KeyRepairConfig)

    var plainWords: String {
        switch self {
        case .take(let s, let mix): return (mix == nil ? "cut to " : "mix to ") + s
        case .preview(let s): return "\(s) on preview"
        case .transition(let frames): return frames == nil ? "cut to preview" : "mix to preview"
        case .fadeToBlack: return "fade to black"
        case .key(let n, let on, _): return "\(SwitcherMake.atem.keyName(n)) \(on ? "on" : "off")"
        case .run(let s): return "run \(s)"
        case .repairRecording: return ""
        case .repairKey(let r): return "put \(SwitcherMake.atem.keyName(r.key)) back to its settings"
        }
    }
}

/// A connection to a switcher. Sending finishes once the switcher has the request.
public protocol SwitcherLink: AnyObject, Sendable {
    func send(_ actions: [SwitcherAction]) async throws
    func close() async
    /// What went wrong last, in plain words.
    var lastError: String? { get async }
}

/// A Ross Carbonite, over RossTalk.
public final class RossLink: SwitcherLink {
    private let client: RossTalkClient
    private let me: Int

    public init(host: String, port: UInt16 = RossTalk.defaultPort, me: Int) {
        client = RossTalkClient(host: host, port: port)
        self.me = me
    }

    public func send(_ actions: [SwitcherAction]) async throws {
        try await client.send(actions.flatMap { RossTalk.lines(for: $0, me: me) })
    }

    public func close() async { await client.close() }
    public var lastError: String? { get async { await client.lastError } }
}

extension RossTalk {
    /// The RossTalk lines for one request.
    public static func lines(for action: SwitcherAction, me: Int) -> [String] {
        switch action {
        case .take(let source, let mix):
            var lines: [String] = []
            if let mix {
                if mix.dissolve { lines.append(transitionDissolve(me: me)) }
                lines.append(transitionRate(me: me, frames: mix.frames))
            }
            return lines + take(me: me, source: source, smooth: mix != nil)
        case .preview(let source): return [preset(me: me, source: source)]
        case .transition(let frames):
            return frames.map { [transitionRate(me: me, frames: $0), auto(me: me)] } ?? [cut(me: me)]
        case .fadeToBlack: return [fadeToBlack]
        case .key(let n, let on, _): return [on ? keyAutoOn(me: me, key: n) : keyAutoOff(me: me, key: n)]
        case .run(let source): return specialCommands(for: source, defaultME: me) ?? []
        case .repairRecording(let r): return r.recordingCommands()
        case .repairKey(let r): return r.settingCommands(me: me)
        }
    }
}
