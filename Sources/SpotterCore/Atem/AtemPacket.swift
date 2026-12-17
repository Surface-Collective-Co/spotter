import Foundation

/// One datagram of the ATEM's own network protocol (UDP 9910): a 12-byte header, then commands.
/// Blackmagic doesn't publish it; the layouts here follow the MIT-licensed atem-connection library
/// and are checked against its recordings of real switchers (Tests/SpotterCoreTests/AtemRecordings).
public struct AtemPacket: Equatable, Sendable {
    public static let defaultPort: UInt16 = 9910
    static let headerLength = 12
    /// Packet numbers are 15 bits.
    static let idCount = 0x8000
    /// Keeps a datagram within one Ethernet frame.
    static let mostPayload = 1300

    public struct Flags: OptionSet, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        static let wantsAck = Flags(rawValue: 0x01)
        static let hello = Flags(rawValue: 0x02)
        static let resent = Flags(rawValue: 0x04)
        static let resendRequest = Flags(rawValue: 0x08)
        static let ack = Flags(rawValue: 0x10)
    }

    var flags: Flags
    var session: UInt16
    var ackID = 0
    var resendFrom = 0
    var id = 0
    var payload: [UInt8] = []

    var bytes: [UInt8] {
        var out: [UInt8] = []
        out.put16(Int(flags.rawValue) << 11 | (Self.headerLength + payload.count))
        out.put16(Int(session))
        out.put16(ackID)
        out.put16(resendFrom)
        out.put16(0)
        out.put16(id)
        return out + payload
    }

    init(flags: Flags, session: UInt16, ackID: Int = 0, resendFrom: Int = 0, id: Int = 0, payload: [UInt8] = []) {
        self.flags = flags; self.session = session; self.ackID = ackID
        self.resendFrom = resendFrom; self.id = id; self.payload = payload
    }

    /// Nil for anything that isn't a whole ATEM packet.
    init?(_ b: [UInt8]) {
        guard b.count >= Self.headerLength, b.u16(0) & 0x07ff == b.count else { return nil }
        flags = Flags(rawValue: b[0] >> 3)
        session = UInt16(b.u16(2))
        ackID = b.u16(4)
        resendFrom = b.u16(6)
        id = b.u16(10)
        payload = Array(b[Self.headerLength...])
    }

    static func hello(session: UInt16) -> AtemPacket {
        AtemPacket(flags: .hello, session: session, payload: [1, 0, 0, 0, 0, 0, 0, 0])
    }

    /// How many packets `id` is after `other`, allowing for the numbers starting over.
    static func distance(from other: Int, to id: Int) -> Int { (id - other + idCount) % idCount }

    /// An answer to hello that says no: 3 is "no room for another connection", 4 "start again".
    static func refuses(_ payload: [UInt8]) -> Bool { payload.first == 3 || payload.first == 4 }
}

/// One command or report inside a packet: a four-letter name and its data.
public struct AtemCommand: Equatable, Sendable {
    public var name: String
    public var data: [UInt8]
    public init(_ name: String, _ data: [UInt8]) { self.name = name; self.data = data }

    var bytes: [UInt8] {
        var out: [UInt8] = []
        out.put16(data.count + 8)
        out.put16(0)
        return out + Array(name.utf8) + data
    }

    /// Splits a packet's payload; stops at anything malformed.
    static func split(_ b: [UInt8]) -> [AtemCommand] {
        var out: [AtemCommand] = []
        var at = 0
        while b.count - at >= 8 {
            let length = b.u16(at)
            guard length >= 8, at + length <= b.count else { break }
            out.append(AtemCommand(String(decoding: b[(at + 4)..<(at + 8)], as: UTF8.self), Array(b[(at + 8)..<(at + length)])))
            at += length
        }
        return out
    }
}

/// The commands Spotter sends. Mix effects and keys count from 0 here.
extension AtemCommand {
    static func preview(me: Int, source: Int) -> AtemCommand { .init("CPvI", [UInt8(me), 0] + be(source)) }
    static func cut(me: Int) -> AtemCommand { .init("DCut", [UInt8(me), 0, 0, 0]) }
    static func auto(me: Int) -> AtemCommand { .init("DAut", [UInt8(me), 0, 0, 0]) }
    static func mixRate(me: Int, frames: Int) -> AtemCommand {
        .init("CTMx", [UInt8(me), UInt8(max(1, min(250, frames))), 0, 0])
    }
    /// What the next transition does. Bit 0 of `selection` is the background, bits 1-4 keys 1-4.
    static func nextTransition(me: Int, style: Int?, selection: Int) -> AtemCommand {
        .init("CTTp", [style == nil ? 2 : 3, UInt8(me), UInt8(style ?? 0), UInt8(selection)])
    }
    static func fadeToBlack(me: Int) -> AtemCommand { .init("FtbA", [UInt8(me), 0, 0, 0]) }
    static func keyOnAir(me: Int, key: Int, on: Bool) -> AtemCommand { .init("CKOn", [UInt8(me), UInt8(key), on ? 1 : 0, 0]) }
    static func keyType(me: Int, key: Int, type: Int) -> AtemCommand {
        .init("CKTp", [1, UInt8(me), UInt8(key), UInt8(type), 0, 0, 0, 0])
    }
    static func keyFill(me: Int, key: Int, source: Int) -> AtemCommand { .init("CKeF", [UInt8(me), UInt8(key)] + be(source)) }
    static func keyCut(me: Int, key: Int, source: Int) -> AtemCommand { .init("CKeC", [UInt8(me), UInt8(key)] + be(source)) }
    static func keyLuma(me: Int, key: Int, _ l: AtemKeyLook.Luma) -> AtemCommand {
        .init("CKLm", [0x0f, UInt8(me), UInt8(key), l.premultiplied ? 1 : 0] + be(l.clip) + be(l.gain) + [l.invert ? 1 : 0, 0, 0, 0])
    }
    static func keyChroma(me: Int, key: Int, _ values: [Int]) -> AtemCommand {
        .init("CACK", be(0x07ff) + [UInt8(me), UInt8(key)] + values.flatMap(be) + [0, 0])
    }
    static func keyMask(me: Int, key: Int, _ m: AtemKeyLook.Mask) -> AtemCommand {
        .init("CKMs", [0x1f, UInt8(me), UInt8(key), m.enabled ? 1 : 0] + be(m.top) + be(m.bottom) + be(m.left) + be(m.right))
    }
    /// Older ATEMs only know "the other way"; newer ones are told which way.
    static func downstreamAuto(key: Int, on: Bool, saysWhichWay: Bool) -> AtemCommand {
        .init("DDsA", saysWhichWay ? [1, UInt8(key), on ? 1 : 0, 0] : [UInt8(key), 0, 0, 0])
    }
    static func downstreamFill(key: Int, source: Int) -> AtemCommand { .init("CDsF", [UInt8(key), 0] + be(source)) }
    static func downstreamCut(key: Int, source: Int) -> AtemCommand { .init("CDsC", [UInt8(key), 0] + be(source)) }
    static func downstreamLuma(key: Int, _ l: AtemKeyLook.Luma) -> AtemCommand {
        .init("CDsG", [0x0f, UInt8(key), l.premultiplied ? 1 : 0, 0] + be(l.clip) + be(l.gain) + [l.invert ? 1 : 0, 0, 0, 0])
    }
    static func downstreamMask(key: Int, _ m: AtemKeyLook.Mask) -> AtemCommand {
        .init("CDsM", [0x1f, UInt8(key), m.enabled ? 1 : 0, 0] + be(m.top) + be(m.bottom) + be(m.left) + be(m.right))
    }
    static func runMacro(_ index: Int) -> AtemCommand { .init("MAct", be(index) + [0, 0]) }
    static func record(_ on: Bool) -> AtemCommand { .init("RcTM", [on ? 1 : 0, 0, 0, 0]) }
    static func stream(_ on: Bool) -> AtemCommand { .init("StrR", [on ? 1 : 0, 0, 0, 0]) }
    /// Asks for sound levels many times a second, or no more of them.
    static func soundLevels(_ on: Bool) -> AtemCommand { .init("SFLN", [on ? 1 : 0, 0, 0, 0]) }
    static func output(_ bus: Int, source: Int) -> AtemCommand { .init("CAuS", [1, UInt8(bus)] + be(source)) }

    static func be(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
}

extension Array where Element == UInt8 {
    /// Two bytes, biggest first. Reads 0 past the end, so a short report can't crash anything.
    func u16(_ at: Int) -> Int { at + 1 < count ? Int(self[at]) << 8 | Int(self[at + 1]) : 0 }
    func u32(_ at: Int) -> Int { u16(at) << 16 | u16(at + 2) }
    func i16(_ at: Int) -> Int { Int(Int16(truncatingIfNeeded: u16(at))) }
    func u8(_ at: Int) -> Int { at < count ? Int(self[at]) : 0 }
    func text(_ at: Int, _ length: Int) -> String {
        guard at < count else { return "" }
        return String(decoding: self[at..<Swift.min(count, at + length)].prefix { $0 != 0 }, as: UTF8.self)
    }
    mutating func put16(_ v: Int) { append(contentsOf: AtemCommand.be(v)) }
}
