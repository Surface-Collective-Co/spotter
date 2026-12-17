import Foundation

/// How a key is set up on an ATEM: everything that makes lyrics look right or wrong.
public struct AtemKeyLook: Codable, Hashable, Sendable {
    public struct Luma: Codable, Hashable, Sendable {
        public var premultiplied: Bool
        /// Tenths of a percent.
        public var clip: Int, gain: Int
        public var invert: Bool
    }
    public struct Mask: Codable, Hashable, Sendable {
        public var enabled: Bool
        public var top: Int, bottom: Int, left: Int, right: Int
    }

    /// 0 luma, 1 chroma, 2 pattern, 3 picture-in-picture (DVE); nil for a downstream key, which has no type.
    public var type: Int?
    public var fill: Int
    public var cut: Int
    /// For luma and downstream keys.
    public var luma: Luma?
    /// For chroma keys, on ATEMs that report it: the 11 chroma settings in the switcher's own order.
    public var chroma: [Int]?
    public var mask: Mask

    /// Pattern and picture-in-picture keys (and chroma on older ATEMs) have more settings than these.
    public var coversEverything: Bool { luma != nil || chroma != nil }

    /// In a few words, e.g. "Luma key from Camera 4, clip 10%, gain 80%".
    public func summary(name: (Int) -> String?) -> String {
        let kind = switch type {
        case 0: "Luma key"
        case 1: "Chroma key"
        case 2: "Pattern key"
        case 3: "Picture-in-picture"
        default: "Downstream key"
        }
        var out = "\(kind) from \(name(fill) ?? AtemButton.picture(fill).source)"
        if let luma {
            out += luma.premultiplied ? ", pre-multiplied" : ", clip \(luma.clip / 10)%, gain \(luma.gain / 10)%"
            if luma.invert { out += ", inverted" }
        }
        return out + (mask.enabled ? ", with a mask" : "")
    }

    /// The commands that turn `now` into this, and nothing for what's already right.
    func commands(from now: AtemKeyLook, me: Int, key n: Int) -> [AtemCommand] {
        let k = (n - 1) % 4
        let down = n > 4
        var out: [AtemCommand] = []
        if !down, let type, type != now.type { out.append(.keyType(me: me, key: k, type: type)) }
        // The fill goes first: the switcher may pick a matching key source by itself.
        if fill != now.fill { out.append(down ? .downstreamFill(key: k, source: fill) : .keyFill(me: me, key: k, source: fill)) }
        if cut != now.cut || fill != now.fill { out.append(down ? .downstreamCut(key: k, source: cut) : .keyCut(me: me, key: k, source: cut)) }
        if let luma, luma != now.luma { out.append(down ? .downstreamLuma(key: k, luma) : .keyLuma(me: me, key: k, luma)) }
        if !down, let chroma, chroma.count == 11, chroma != now.chroma { out.append(.keyChroma(me: me, key: k, chroma)) }
        if mask != now.mask { out.append(down ? .downstreamMask(key: k, mask) : .keyMask(me: me, key: k, mask)) }
        return out
    }
}

/// What an ATEM has said about itself. Mix effects, keys and macros count from 0, as it does.
public struct AtemState: Equatable, Sendable {
    public struct Source: Equatable, Sendable {
        public var name: String
        /// 0 is a real input; the rest are made inside the switcher (media player, color, ...).
        public var kind: Int
        /// Whether a mix effect can show it (an output or the multiview can't be taken).
        public var canTake: Bool
    }
    struct Key: Equatable, Sendable {
        var onAir = false
        var type = 0, fill = 0, cut = 0
        var mask = AtemKeyLook.Mask(enabled: false, top: 0, bottom: 0, left: 0, right: 0)
        var luma = AtemKeyLook.Luma(premultiplied: false, clip: 0, gain: 0, invert: false)
        var chroma: [Int]?
    }
    struct DownstreamKey: Equatable, Sendable {
        var onAir = false, inTransition = false
        var fill = 0, cut = 0
        var mask = AtemKeyLook.Mask(enabled: false, top: 0, bottom: 0, left: 0, right: 0)
        var luma = AtemKeyLook.Luma(premultiplied: false, clip: 0, gain: 0, invert: false)
    }
    struct MixEffect: Equatable, Sendable {
        var program = 0, preview = 0
        var nextStyle = 0, nextSelection = 1
        var inTransition = false
        var mixRate = 25
        var keys: [Int: Key] = [:]
    }

    /// An ATEM's own recorder.
    public struct Recorder: Equatable, Sendable {
        public var isRecording = false
        public var isStopping = false
        public var fault: RecorderReport.Fault?
        /// How much more fits on its disks, added up.
        public var secondsLeft: Int?
    }

    public internal(set) var model = ""
    /// The protocol's version: 2.29 came with ATEM software 8.0.1.
    var version = (major: 0, minor: 0)
    public internal(set) var mixEffectCount = 0
    public internal(set) var sources: [Int: Source] = [:]
    public internal(set) var macros: [Int: String] = [:]
    public internal(set) var outputs = 0
    var mes: [Int: MixEffect] = [:]
    var downstream: [Int: DownstreamKey] = [:]
    /// Sources showing on the program output right now, keys included.
    var onProgram: Set<Int> = []
    /// Its own recorder and live stream; nil on an ATEM that has none.
    public internal(set) var recorder: Recorder?
    public internal(set) var stream: StreamReport?
    private var streamService = ""
    /// It mixes sound the newer ("Fairlight") way, which is the kind whose levels Spotter can read.
    public internal(set) var tellsSound = false
    /// Faded to black, or on the way there.
    var black: Set<Int> = []
    /// The whole first report has arrived.
    public internal(set) var isComplete = false

    public init() {}

    public static func == (a: AtemState, b: AtemState) -> Bool {
        a.model == b.model && a.version == b.version && a.mixEffectCount == b.mixEffectCount && a.sources == b.sources
            && a.macros == b.macros && a.outputs == b.outputs && a.mes == b.mes && a.downstream == b.downstream
            && a.onProgram == b.onProgram && a.isComplete == b.isComplete && a.recorder == b.recorder && a.stream == b.stream
            && a.tellsSound == b.tellsSound && a.black == b.black
    }

    /// From ATEM software 8.0.1, downstream keys are told which way to go, and report it.
    var downstreamSaysWhichWay: Bool { (version.major, version.minor) >= (2, 29) }

    mutating func apply(_ c: AtemCommand) {
        let d = c.data
        let me = d.u8(0), key = d.u8(1)
        func updateKey(_ change: (inout Key) -> Void) {
            var k = mes[me, default: MixEffect()].keys[key] ?? Key()
            change(&k)
            mes[me, default: MixEffect()].keys[key] = k
        }
        func mask(_ at: Int, enabled: Int) -> AtemKeyLook.Mask {
            .init(enabled: d.u8(enabled) == 1, top: d.i16(at), bottom: d.i16(at + 2), left: d.i16(at + 4), right: d.i16(at + 6))
        }
        switch c.name {
        case "_ver" where d.count >= 4: version = (d.u16(0), d.u16(2))
        case "_pin": model = d.text(0, 40)
        case "_top" where d.count >= 4:
            mixEffectCount = d.u8(0)
            outputs = d.u8(3)
        case "InPr" where d.count >= 36:
            sources[d.u16(0)] = Source(name: d.text(2, 20), kind: d.u8(32), canTake: d.u8(35) != 0)
        case "PrgI" where d.count >= 4: mes[me, default: MixEffect()].program = d.u16(2)
        case "PrvI" where d.count >= 4: mes[me, default: MixEffect()].preview = d.u16(2)
        case "TrSS" where d.count >= 5:
            mes[me, default: MixEffect()].nextStyle = d.u8(3)
            mes[me, default: MixEffect()].nextSelection = d.u8(4)
        case "TrPs" where d.count >= 3: mes[me, default: MixEffect()].inTransition = d.u8(1) == 1
        case "TMxP" where d.count >= 2: mes[me, default: MixEffect()].mixRate = d.u8(1)
        case "KeOn" where d.count >= 3: updateKey { $0.onAir = d.u8(2) == 1 }
        case "KeBP" where d.count >= 20:
            updateKey {
                $0.type = d.u8(2); $0.fill = d.u16(6); $0.cut = d.u16(8)
                $0.mask = mask(12, enabled: 10)
            }
        case "KeLm" where d.count >= 9:
            updateKey { $0.luma = .init(premultiplied: d.u8(2) == 1, clip: d.u16(4), gain: d.u16(6), invert: d.u8(8) == 1) }
        case "KACk" where d.count >= 24:
            // Levels are unsigned; brightness, contrast and the three colors can be negative.
            let signed: Set<Int> = [5, 6, 8, 9, 10]
            updateKey { $0.chroma = (0..<11).map { i in signed.contains(i) ? d.i16(2 + i * 2) : d.u16(2 + i * 2) } }
        case "DskB" where d.count >= 6:
            downstream[me, default: DownstreamKey()].fill = d.u16(2)
            downstream[me, default: DownstreamKey()].cut = d.u16(4)
        case "DskP" where d.count >= 18:
            downstream[me, default: DownstreamKey()].luma = .init(premultiplied: d.u8(3) == 1, clip: d.u16(4), gain: d.u16(6), invert: d.u8(8) == 1)
            downstream[me, default: DownstreamKey()].mask = mask(10, enabled: 9)
        case "DskS" where d.count >= 5:
            downstream[me, default: DownstreamKey()].onAir = d.u8(1) == 1
            downstream[me, default: DownstreamKey()].inTransition = d.u8(2) == 1
        case "TlSr" where d.count >= 2:
            let n = min(d.u16(0), (d.count - 2) / 3)
            onProgram = Set((0..<n).filter { d.u8(4 + $0 * 3) & 1 == 1 }.map { d.u16(2 + $0 * 3) })
        case "MPrp" where d.count >= 8:
            macros[d.u16(0)] = d.u8(2) == 0 ? nil : d.text(8, d.u16(4))
        case "RTMS" where d.count >= 2:
            let bits = d.u16(0)
            var r = Recorder()
            r.isRecording = bits & 0x01 != 0
            r.isStopping = bits & 0x80 != 0
            // 2 says all is well. Nothing set at all means there's no disk.
            if bits & 0x04 != 0 { r.fault = .diskFull }
            else if bits & 0x08 != 0 { r.fault = .diskError }
            else if bits & 0x10 != 0 { r.fault = .unformatted }
            else if bits & 0x20 != 0 { r.fault = .droppingFrames }
            else if bits & 0x02 == 0, !r.isRecording { r.fault = bits & 0x8000 != 0 ? .diskError : .noDisk }
            // Older software leaves the time out; all ones means it doesn't know.
            if d.count >= 8, d.u32(4) != 0xffff_ffff { r.secondsLeft = d.u32(4) }
            recorder = r
        case "StRS" where d.count >= 2:
            let bits = d.u16(0)
            var s = StreamReport()
            s.phase = bits & 0x20 != 0 ? .stopping : bits & 0x02 != 0 ? .connecting : bits & 0x04 != 0 ? .live : .off
            s.failed = bits & 0x8010 != 0
            s.service = streamService
            stream = s
        case "SRSU":
            // The address and the stream key come after the name. They're secret, so they're never kept.
            streamService = d.text(0, 64)
            stream?.service = streamService
        case "_FAC": tellsSound = true
        case "FtbS" where d.count >= 3:
            if d.u8(1) == 1 || d.u8(2) == 1 { black.insert(me) } else { black.remove(me) }
        case "InCm": isComplete = true
        default: break
        }
    }

    // MARK: Keys the way buttons number them (1-4 upstream, 5-8 downstream)

    public func hasKey(_ n: Int, me: Int) -> Bool {
        n > 4 ? downstream[n - 5] != nil : mes[me - 1]?.keys[n - 1] != nil
    }

    public func isKeyOn(_ n: Int, me: Int) -> Bool {
        n > 4 ? downstream[n - 5]?.onAir == true : mes[me - 1]?.keys[n - 1]?.onAir == true
    }

    /// The keys this switcher has.
    public func keys(me: Int) -> [Int] { SwitcherMake.atem.keys.filter { hasKey($0, me: me) } }

    /// How a key is set up now, keeping only the settings its type uses.
    public func look(_ n: Int, me: Int) -> AtemKeyLook? {
        if n > 4 {
            guard let k = downstream[n - 5] else { return nil }
            return AtemKeyLook(type: nil, fill: k.fill, cut: k.cut, luma: k.luma, chroma: nil, mask: k.mask)
        }
        guard let k = mes[me - 1]?.keys[n - 1] else { return nil }
        return AtemKeyLook(type: k.type, fill: k.fill, cut: k.cut, luma: k.type == 0 ? k.luma : nil,
                           chroma: k.type == 1 ? k.chroma : nil, mask: k.mask)
    }

    /// Whether a key is set up the way it was remembered.
    public func has(_ wanted: AtemKeyLook, key n: Int, me: Int) -> Bool {
        look(n, me: me).map { wanted.commands(from: $0, me: me - 1, key: n).isEmpty } ?? true
    }

    /// What can go on a button: pictures first, in the switcher's order, then its macros.
    public var buttonChoices: [(source: String, name: String)] {
        sources.filter { $0.value.canTake }.sorted { ($0.value.kind == 0 ? 0 : 1, $0.key) < ($1.value.kind == 0 ? 0 : 1, $1.key) }
            .map { (AtemButton.picture($0.key).source, $0.value.name) }
            + macros.sorted { $0.key < $1.key }.map { (AtemButton.macro($0.key).source, $0.value.isEmpty ? "Macro \($0.key + 1)" : $0.value) }
    }
}

/// What a button on an ATEM does, from the text saved with it: `IN:4`, `MP:1` (media player),
/// `COL:1`, `SS:1` (super source), `BLACK`, `BARS`, `SRC:3210` (any other source by its number),
/// `MACRO:2`, or `AUX:1:IN:4` (put input 4 on output 1).
public enum AtemButton: Equatable, Sendable {
    case picture(Int)
    case macro(Int)
    case output(Int, Int)

    public init?(_ source: String) {
        let parts = source.uppercased().split(separator: ":", maxSplits: 2).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let head = parts.first else { return nil }
        if head == "AUX", parts.count == 3, let bus = Int(parts[1]), (1...48).contains(bus),
           case .picture(let id)? = AtemButton(parts[2]) {
            self = .output(bus - 1, id)
            return
        }
        if parts.count == 1 {
            switch head {
            case "BLACK", "BK": self = .picture(0)
            case "BARS": self = .picture(1000)
            default: return nil
            }
            return
        }
        guard parts.count == 2, let n = Int(parts[1]) else { return nil }
        switch head {
        case "IN" where (1...40).contains(n): self = .picture(n)
        // Ross calls its media players MS.
        case "MP" where (1...4).contains(n), "MS" where (1...4).contains(n): self = .picture(3000 + n * 10)
        case "COL" where (1...2).contains(n): self = .picture(2000 + n)
        case "SS" where (1...2).contains(n): self = .picture(5999 + n)
        case "SRC" where (0...65535).contains(n): self = .picture(n)
        case "MACRO" where (1...100).contains(n): self = .macro(n - 1)
        default: return nil
        }
    }

    public var source: String {
        switch self {
        case .picture(let id):
            switch id {
            case 0: return "BLACK"
            case 1...40: return "IN:\(id)"
            case 1000: return "BARS"
            case 2001, 2002: return "COL:\(id - 2000)"
            case 3010, 3020, 3030, 3040: return "MP:\((id - 3000) / 10)"
            case 6000, 6001: return "SS:\(id - 5999)"
            default: return "SRC:\(id)"
            }
        case .macro(let i): return "MACRO:\(i + 1)"
        case .output(let bus, let id): return "AUX:\(bus + 1):\(AtemButton.picture(id).source)"
        }
    }
}
