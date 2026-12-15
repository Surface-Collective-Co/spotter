import Foundation

/// VISCA over IP message framing (Sony style, used by Marshall on UDP 52381):
/// 2 bytes payload type, 2 bytes payload length, 4 bytes sequence number, then payload.
public enum ViscaIP {
    public static let defaultPort: UInt16 = 52381

    public enum PayloadType: UInt16, Sendable {
        case command = 0x0100
        case inquiry = 0x0110
        case reply = 0x0111
        case deviceSetting = 0x0120
        case control = 0x0200
        case controlReply = 0x0201
    }

    public struct Message: Equatable, Sendable {
        public var type: PayloadType
        public var sequence: UInt32
        public var payload: [UInt8]
        public init(type: PayloadType, sequence: UInt32, payload: [UInt8]) {
            self.type = type; self.sequence = sequence; self.payload = payload
        }
    }

    public static func encode(_ m: Message) -> [UInt8] {
        let t = m.type.rawValue, l = UInt16(m.payload.count), s = m.sequence
        return [UInt8(t >> 8), UInt8(t & 0xFF), UInt8(l >> 8), UInt8(l & 0xFF),
                UInt8(s >> 24), UInt8((s >> 16) & 0xFF), UInt8((s >> 8) & 0xFF), UInt8(s & 0xFF)] + m.payload
    }

    public static func decode(_ b: [UInt8]) -> Message? {
        guard b.count >= 9 else { return nil }
        guard let type = PayloadType(rawValue: UInt16(b[0]) << 8 | UInt16(b[1])) else { return nil }
        let len = Int(UInt16(b[2]) << 8 | UInt16(b[3]))
        guard len >= 1, len <= 16, b.count >= 8 + len else { return nil }
        let seq = UInt32(b[4]) << 24 | UInt32(b[5]) << 16 | UInt32(b[6]) << 8 | UInt32(b[7])
        return Message(type: type, sequence: seq, payload: Array(b[8..<(8 + len)]))
    }

    /// Tells the camera to reset its expected sequence number.
    public static let resetSequencePayload: [UInt8] = [0x01]
}

/// How VISCA bytes are wrapped on the wire. Marshall IP cameras use `sonyHeader`
/// on UDP 52381; some other brands take bare VISCA bytes.
public enum ViscaFraming: String, Codable, CaseIterable, Sendable {
    case sonyHeader
    case raw
}
