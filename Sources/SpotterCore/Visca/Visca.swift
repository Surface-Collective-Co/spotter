import Foundation

/// VISCA camera control messages, as documented in Marshall's CV630-IP and CV625
/// command sets (Sony-compatible). Camera address is 1 (header 0x81) because VISCA
/// over IP locks the peripheral address to 1.
public enum Visca {
    public static let header: UInt8 = 0x81
    public static let terminator: UInt8 = 0xFF

    /// Pan range in camera units: about ±170°, 160 units per degree.
    public static let panLimit = 0x6A40
    /// Tilt range in camera units: about -30° to +90°.
    public static let tiltMin = -0x12C0
    public static let tiltMax = 0x3840
    public static let unitsPerDegree = 160.0
    /// Optical zoom range (wide end to tele end).
    public static let zoomMax = 0x4000

    public enum PanDirection: UInt8 { case left = 0x01, right = 0x02, stop = 0x03 }
    public enum TiltDirection: UInt8 { case up = 0x01, down = 0x02, stop = 0x03 }

    // MARK: Commands

    public static func panTiltDrive(panSpeed: UInt8, tiltSpeed: UInt8,
                                    pan: PanDirection, tilt: TiltDirection) -> [UInt8] {
        [header, 0x01, 0x06, 0x01, clampSpeed(panSpeed), clampSpeed(tiltSpeed), pan.rawValue, tilt.rawValue, terminator]
    }

    public static func panTiltStop() -> [UInt8] {
        panTiltDrive(panSpeed: 1, tiltSpeed: 1, pan: .stop, tilt: .stop)
    }

    /// `pan` and `tilt` are in Spotter's units; `cameraUnitsPerDegree` is what the camera counts in.
    public static func absolutePosition(panSpeed: UInt8, tiltSpeed: UInt8, pan: Int, tilt: Int,
                                        cameraUnitsPerDegree: Double = unitsPerDegree) -> [UInt8] {
        var b: [UInt8] = [header, 0x01, 0x06, 0x02, clampSpeed(panSpeed), clampSpeed(tiltSpeed)]
        let scale = cameraUnitsPerDegree / unitsPerDegree
        b += nibbles(scaled(clampPan(pan), by: scale))
        b += nibbles(scaled(clampTilt(tilt), by: scale))
        b.append(terminator)
        return b
    }

    public static func home() -> [UInt8] { [header, 0x01, 0x06, 0x04, terminator] }

    public static func zoomStop() -> [UInt8] { [header, 0x01, 0x04, 0x07, 0x00, terminator] }

    /// Variable-speed zoom. `speed` is 0 (slowest) to 7 (fastest).
    public static func zoomTele(speed: UInt8) -> [UInt8] {
        [header, 0x01, 0x04, 0x07, 0x20 | min(speed, 7), terminator]
    }

    public static func zoomWide(speed: UInt8) -> [UInt8] {
        [header, 0x01, 0x04, 0x07, 0x30 | min(speed, 7), terminator]
    }

    public static func zoomDirect(_ position: Int) -> [UInt8] {
        [header, 0x01, 0x04, 0x47] + nibbles(UInt16(clamping: max(0, min(zoomMax, position)))) + [terminator]
    }

    public static func presetRecall(_ number: UInt8) -> [UInt8] {
        number < 128 ? [header, 0x01, 0x04, 0x3F, 0x02, number, terminator]
                     : [header, 0x01, 0x04, 0x3F, 0x12, number - 128, terminator]
    }

    public static func presetSet(_ number: UInt8) -> [UInt8] {
        number < 128 ? [header, 0x01, 0x04, 0x3F, 0x01, number, terminator]
                     : [header, 0x01, 0x04, 0x3F, 0x11, number - 128, terminator]
    }

    public static func ifClear() -> [UInt8] { [header, 0x01, 0x00, 0x01, terminator] }

    // MARK: Inquiries

    public static func powerInquiry() -> [UInt8] { [header, 0x09, 0x04, 0x00, terminator] }
    public static func zoomPositionInquiry() -> [UInt8] { [header, 0x09, 0x04, 0x47, terminator] }
    public static func panTiltPositionInquiry() -> [UInt8] { [header, 0x09, 0x06, 0x12, terminator] }

    public static func isInquiry(_ message: [UInt8]) -> Bool { message.count > 1 && message[1] == 0x09 }

    /// Separate messages that arrived together in one packet.
    static func split(_ bytes: [UInt8]) -> [[UInt8]] {
        bytes.split(separator: terminator, omittingEmptySubsequences: true).map { Array($0) + [terminator] }
    }

    /// Could this reply be the answer to that message? (For bare VISCA, which doesn't number them.)
    static func answers(_ reply: ViscaReply, to message: [UInt8]) -> Bool {
        switch reply {
        case .error: return true
        case .ack, .completion: return !isInquiry(message)
        case .inquiryData(let d):
            guard isInquiry(message) else { return false }
            if message == panTiltPositionInquiry() { return d.count == 8 }
            if message == zoomPositionInquiry() { return d.count == 4 }
            // Color, brightness and focus: one byte for a mode, four for a number.
            if message.count == 5, message[2] == 0x04, let code = ViscaPicture.Code(rawValue: message[3]) {
                return d.count == (code.isMode ? 1 : 4)
            }
            return true
        case .unknown: return false
        }
    }

    // MARK: Helpers

    static func clampSpeed(_ s: UInt8) -> UInt8 { max(1, min(0x18, s)) }
    static func clampPan(_ v: Int) -> UInt16 { UInt16(bitPattern: Int16(max(-panLimit, min(panLimit, v)))) }
    static func clampTilt(_ v: Int) -> UInt16 { UInt16(bitPattern: Int16(max(tiltMin, min(tiltMax, v)))) }

    private static func scaled(_ v: UInt16, by scale: Double) -> UInt16 {
        scale == 1 ? v : UInt16(bitPattern: Int16(clamping: Int((Double(Int16(bitPattern: v)) * scale).rounded())))
    }

    /// Splits a 16-bit value into four bytes of 4 bits each (0p 0q 0r 0s).
    public static func nibbles(_ v: UInt16) -> [UInt8] {
        [UInt8((v >> 12) & 0xF), UInt8((v >> 8) & 0xF), UInt8((v >> 4) & 0xF), UInt8(v & 0xF)]
    }

    public static func fromNibbles<C: Collection>(_ b: C) -> UInt16 where C.Element == UInt8 {
        b.reduce(UInt16(0)) { ($0 << 4) | UInt16($1 & 0xF) }
    }
}

/// A reply from the camera, decoded.
public enum ViscaReply: Equatable, Sendable {
    case ack(socket: UInt8)
    case completion(socket: UInt8)
    /// Inquiry answer: the data bytes between `y0 50` and `FF`.
    case inquiryData([UInt8])
    case error(code: UInt8)
    case unknown([UInt8])

    public init(_ b: [UInt8]) {
        guard b.count >= 3, b.last == Visca.terminator, b[0] & 0x80 != 0 else { self = .unknown(b); return }
        let kind = b[1] & 0xF0
        let socket = b[1] & 0x0F
        switch kind {
        case 0x40: self = .ack(socket: socket)
        case 0x50:
            if b.count == 3 { self = .completion(socket: socket) } else { self = .inquiryData(Array(b[2..<(b.count - 1)])) }
        case 0x60: self = .error(code: b.count > 3 ? b[2] : 0)
        default: self = .unknown(b)
        }
    }

    public var errorDescription: String? {
        guard case .error(let code) = self else { return nil }
        switch code {
        case 0x01: return "message length error"
        case 0x02: return "the camera didn't understand the command"
        case 0x03: return "the camera is busy (command buffer full)"
        case 0x04: return "command cancelled"
        case 0x05: return "no free command slot"
        case 0x41: return "the camera can't do that right now"
        default: return "camera error \(code)"
        }
    }
}

public struct PTZPosition: Codable, Equatable, Hashable, Sendable {
    public var pan: Int
    public var tilt: Int
    public var zoom: Int
    public init(pan: Int, tilt: Int, zoom: Int) { self.pan = pan; self.tilt = tilt; self.zoom = zoom }

    public func isNear(_ other: PTZPosition) -> Bool {
        abs(Double(pan) - Double(other.pan)) <= 24
            && abs(Double(tilt) - Double(other.tilt)) <= 24
            && abs(Double(zoom) - Double(other.zoom)) <= 48
    }

    public static func parsePanTilt(_ data: [UInt8]) -> (pan: Int, tilt: Int)? {
        guard data.count >= 8 else { return nil }
        let p = Int(Int16(bitPattern: Visca.fromNibbles(data[0..<4])))
        let t = Int(Int16(bitPattern: Visca.fromNibbles(data[4..<8])))
        return (p, t)
    }

    public static func parseZoom(_ data: [UInt8]) -> Int? {
        guard data.count >= 4 else { return nil }
        return Int(Visca.fromNibbles(data[0..<4]))
    }
}
