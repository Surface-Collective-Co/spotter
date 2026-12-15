import Foundation

/// One RTP packet's header fields and payload.
public struct RTPPacket: Equatable, Sendable {
    public var marker: Bool
    public var payloadType: Int
    public var sequence: UInt16
    public var timestamp: UInt32
    public var payload: [UInt8]

    public init(marker: Bool, payloadType: Int, sequence: UInt16, timestamp: UInt32, payload: [UInt8]) {
        self.marker = marker; self.payloadType = payloadType; self.sequence = sequence
        self.timestamp = timestamp; self.payload = payload
    }

    public init?(_ b: [UInt8]) {
        guard b.count >= 12, b[0] >> 6 == 2 else { return nil }
        let padding = b[0] & 0x20 != 0
        let hasExtension = b[0] & 0x10 != 0
        let csrcCount = Int(b[0] & 0x0F)
        marker = b[1] & 0x80 != 0
        payloadType = Int(b[1] & 0x7F)
        sequence = UInt16(b[2]) << 8 | UInt16(b[3])
        timestamp = UInt32(b[4]) << 24 | UInt32(b[5]) << 16 | UInt32(b[6]) << 8 | UInt32(b[7])
        var offset = 12 + csrcCount * 4
        if hasExtension {
            guard b.count >= offset + 4 else { return nil }
            let words = Int(b[offset + 2]) << 8 | Int(b[offset + 3])
            offset += 4 + words * 4
        }
        var end = b.count
        if padding, let last = b.last { end -= Int(last) }
        guard offset <= end else { return nil }
        payload = Array(b[offset..<end])
    }

    public func encoded(ssrc: UInt32 = 0x5350_4F54) -> [UInt8] {
        [0x80, (marker ? 0x80 : 0) | UInt8(payloadType & 0x7F), UInt8(sequence >> 8), UInt8(sequence & 0xFF),
         UInt8(timestamp >> 24), UInt8((timestamp >> 16) & 0xFF), UInt8((timestamp >> 8) & 0xFF), UInt8(timestamp & 0xFF),
         UInt8(ssrc >> 24), UInt8((ssrc >> 16) & 0xFF), UInt8((ssrc >> 8) & 0xFF), UInt8(ssrc & 0xFF)] + payload
    }
}

/// A complete picture's worth of NAL units, with its RTP timestamp.
public struct AccessUnit: Sendable {
    public var nalus: [[UInt8]]
    public var timestamp: UInt32
}

/// Rebuilds H.264 (RFC 6184) or H.265 (RFC 7798) NAL units from RTP packets and groups
/// them into access units. A lost packet in the middle of a fragmented unit drops that unit.
public struct RTPDepacketizer {
    public let codec: VideoCodec
    private var nalus: [[UInt8]] = []
    private var fragment: [UInt8]?
    private var currentTimestamp: UInt32?
    private var lastSequence: UInt16?
    private var damaged = false

    public init(codec: VideoCodec) { self.codec = codec }

    /// Feeds one packet; returns any access units it completed.
    public mutating func push(_ p: RTPPacket) -> [AccessUnit] {
        var out: [AccessUnit] = []
        if let last = lastSequence, p.sequence != last &+ 1 {
            fragment = nil
            damaged = true
        }
        lastSequence = p.sequence
        if let ts = currentTimestamp, ts != p.timestamp, !nalus.isEmpty {
            if !damaged { out.append(AccessUnit(nalus: nalus, timestamp: ts)) }
            nalus = []
            damaged = false
        }
        currentTimestamp = p.timestamp
        switch codec {
        case .h264: pushH264(p.payload)
        case .h265: pushH265(p.payload)
        }
        if p.marker, !nalus.isEmpty {
            if !damaged { out.append(AccessUnit(nalus: nalus, timestamp: p.timestamp)) }
            nalus = []
            damaged = false
        } else if p.marker {
            damaged = false
        }
        return out
    }

    private mutating func pushH264(_ b: [UInt8]) {
        guard let first = b.first else { return }
        let type = first & 0x1F
        switch type {
        case 1...23:
            nalus.append(b)
        case 24:  // STAP-A
            var i = 1
            while i + 2 <= b.count {
                let size = Int(b[i]) << 8 | Int(b[i + 1])
                i += 2
                guard size > 0, i + size <= b.count else { break }
                nalus.append(Array(b[i..<(i + size)]))
                i += size
            }
        case 28:  // FU-A
            guard b.count > 2 else { return }
            let header = b[1]
            if header & 0x80 != 0 {
                fragment = [(first & 0xE0) | (header & 0x1F)] + b[2...]
            } else if fragment != nil {
                fragment! += b[2...]
            }
            if header & 0x40 != 0, let f = fragment {
                nalus.append(f)
                fragment = nil
            }
        default:
            break
        }
    }

    private mutating func pushH265(_ b: [UInt8]) {
        guard b.count >= 2 else { return }
        let type = (b[0] >> 1) & 0x3F
        switch type {
        case 48:  // aggregation packet
            var i = 2
            while i + 2 <= b.count {
                let size = Int(b[i]) << 8 | Int(b[i + 1])
                i += 2
                guard size > 0, i + size <= b.count else { break }
                nalus.append(Array(b[i..<(i + size)]))
                i += size
            }
        case 49:  // fragmentation unit
            guard b.count > 3 else { return }
            let fu = b[2]
            if fu & 0x80 != 0 {
                let h0 = (b[0] & 0x81) | ((fu & 0x3F) << 1)
                fragment = [h0, b[1]] + b[3...]
            } else if fragment != nil {
                fragment! += b[3...]
            }
            if fu & 0x40 != 0, let f = fragment {
                nalus.append(f)
                fragment = nil
            }
        default:
            nalus.append(b)
        }
    }
}

public enum NALU {
    public static func h264Type(_ n: [UInt8]) -> UInt8 { (n.first ?? 0) & 0x1F }
    public static func h265Type(_ n: [UInt8]) -> UInt8 { ((n.first ?? 0) >> 1) & 0x3F }

    public static func isKeyframe(_ n: [UInt8], codec: VideoCodec) -> Bool {
        switch codec {
        case .h264: return h264Type(n) == 5
        case .h265: return (16...21).contains(h265Type(n))
        }
    }

    /// Splits an Annex-B byte stream (00 00 01 / 00 00 00 01 start codes) into NAL units.
    public static func splitAnnexB(_ b: [UInt8]) -> [[UInt8]] {
        var out: [[UInt8]] = []
        var starts: [(at: Int, len: Int)] = []
        var i = 0
        while i + 3 <= b.count {
            if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 {
                let four = i > 0 && b[i - 1] == 0
                starts.append((four ? i - 1 : i, four ? 4 : 3))
                i += 3
            } else {
                i += 1
            }
        }
        for (k, s) in starts.enumerated() {
            let begin = s.at + s.len
            let end = k + 1 < starts.count ? starts[k + 1].at : b.count
            if begin < end { out.append(Array(b[begin..<end])) }
        }
        return out
    }
}
