import Foundation

/// The makes of camera Spotter knows how to talk to. The rest of Spotter works in one set of
/// units whatever the make (160 pan/tilt units per degree, zoom 0...16384); each make's own
/// numbers are translated where its messages are sent and read.
public enum CameraMake: String, Codable, CaseIterable, Sendable {
    /// Marshall, and the starting point for any other VISCA over IP camera.
    case marshall
    /// AViPAS AV-1000 cameras (AV-1080, 1081, 1250, 1280, 1281, 1362, 1560, 1562, 1563, …).
    case avipas
    /// AViPAS AV-2000 cameras (AV-2010, AV-2020, …).
    case avipas2000
    /// Canon CR-N and CR-X cameras, over Canon's own XC protocol.
    case canon
    /// Blackmagic studio, broadcast and cinema cameras, over their own web control.
    case blackmagic

    /// It has motors to turn with. One without is pointed by a person, and Spotter only looks
    /// after its picture.
    public var turns: Bool { self != .blackmagic }
    /// It sends its picture over the network by itself.
    public var sendsVideo: Bool { self != .blackmagic }

    public var label: String {
        switch self {
        case .marshall: return "Marshall, or another VISCA camera"
        case .avipas: return "AViPAS, AV-1000 models (AV-1080 to AV-1563)"
        case .avipas2000: return "AViPAS, AV-2000 models (AV-2010, AV-2020)"
        case .canon: return "Canon (CR-N and CR-X models)"
        case .blackmagic: return "Blackmagic (doesn't turn: color, brightness and focus only)"
        }
    }

    /// Short name for lists and messages.
    public var shortName: String {
        switch self {
        case .marshall: return "VISCA"
        case .avipas, .avipas2000: return "AViPAS"
        case .canon: return "Canon"
        case .blackmagic: return "Blackmagic"
        }
    }

    /// Where the camera takes control messages: a VISCA port (UDP), or Canon's web port.
    public var controlPort: Int {
        switch self {
        case .marshall, .avipas2000: return Int(ViscaIP.defaultPort)
        case .avipas: return 1259
        case .canon, .blackmagic: return 80
        }
    }

    public var framing: ViscaFraming { self == .avipas ? .raw : .sonyHeader }

    /// Pan/tilt position units per degree in this make's VISCA messages. AViPAS' manuals put 170°
    /// at 0x0990 (2448).
    public var viscaUnitsPerDegree: Double {
        switch self {
        case .avipas, .avipas2000: return 14.4
        case .marshall, .canon, .blackmagic: return Visca.unitsPerDegree
        }
    }

    /// Video addresses this make serves, the best one for following people first.
    func streamPaths(host: String) -> [String] {
        switch self {
        case .marshall:
            return [
                "rtsp://\(host):8557/h264",   // CV630-IP family, stream 2 (1080p H.264)
                "rtsp://\(host):554/live/av1", // CV605 family, sub stream
                "rtsp://\(host):554/live/av0", // CV605 family, main stream
                "rtsp://\(host):8556/h264",   // CV630-IP stream 3 (640x360)
                "rtsp://\(host):8554/hevc",   // CV630-IP main (4K H.265)
                "rtsp://\(host):554/1",
                "rtsp://\(host):554/2",
                "rtsp://\(host):554/stream1",
            ]
        case .avipas:
            return ["rtsp://\(host):554/live/av0", "rtsp://\(host):554/live/av1"]
        case .avipas2000:
            return ["rtsp://\(host):554/stream/main", "rtsp://\(host):554/stream/sub"]
        case .canon:
            return ["rtsp://\(host):554/rtpstream/config1", "rtsp://\(host):554/rtpstream/config2"]
        case .blackmagic: return []
        }
    }

    /// Logins this make ships with. Canon cameras have none: one is made when they're set up.
    public var factoryLogins: [(user: String, password: String)] {
        switch self {
        case .marshall: return [("admin", "9999"), ("admin", "admin")]
        case .avipas: return [("admin", "admin"), ("admin", "123456")]
        case .avipas2000: return [("admin", "admin")]
        case .canon, .blackmagic: return []
        }
    }

    /// What the person needs to know to get this make connected.
    public var connectionHelp: String {
        switch self {
        case .marshall:
            return "Spotter tries the usual video addresses and factory logins on its own. Only type a login if someone changed it."
        case .avipas:
            return "Spotter tries AViPAS' usual video addresses and factory logins on its own. Only type a login if someone changed it."
        case .avipas2000:
            return "In the camera's own on-screen menu, set the VISCA option to Over IP. Spotter tries AViPAS' usual video addresses and factory login on its own; only type a login if someone changed it."
        case .canon:
            return "Canon cameras have no factory login. On the camera's web page, add a user under System → Security → User Management and allow it camera control and video, then type that name and password here. RTP has to be on under System → Server → RTP."
        case .blackmagic:
            return "In Blackmagic Camera Setup, turn on the web media manager under Network Access (not the secure-only choice). These cameras have no motors, so a person points them. They don't send Spotter a picture either. If a streaming box sends this camera's picture over RTSP, type that address under Advanced, and matching and the skin tone graphs work too."
        }
    }

    /// Shown where the login name is typed.
    public var loginHint: String {
        switch self {
        case .marshall: return "Marshall's usual is admin"
        case .avipas, .avipas2000: return "AViPAS' usual is admin"
        case .canon: return "the user you added on the camera"
        case .blackmagic: return "only for a typed video address"
        }
    }

    /// The AV-2000 models answer control messages exactly like a Marshall, so their video address
    /// is what tells them apart.
    static func telling(fromStream url: String) -> CameraMake? {
        if url.hasSuffix("/stream/main") || url.hasSuffix("/stream/sub") { return .avipas2000 }
        if url.contains("/rtpstream/config") { return .canon }
        return nil
    }
}

public extension CameraConfig {
    /// Sets the make, with the control port and message style that go with it.
    mutating func use(_ newMake: CameraMake) {
        make = newMake
        viscaPort = newMake.controlPort
        framing = newMake.framing
        streamURL = ""
    }

    /// A person points this one, so Spotter never steers it.
    var turns: Bool { kind == .practice || make.turns }

    /// Shots and moves saved before its make was chosen are kept, but nothing may use them on one that doesn't turn.
    var usableShots: [SavedShot] { turns ? shots : [] }
    var usableMoves: [SavedMove] { turns ? moves : [] }

    /// Spotter should be getting a picture from it.
    var expectsVideo: Bool { kind == .practice || make.sendsVideo || !streamURL.isEmpty }

    /// Nothing has been aimed or measured with this camera yet, so a guess at its make can still
    /// be corrected without moving anything someone saved.
    var isFresh: Bool { shots.isEmpty && moves.isEmpty && lens == nil && stageZone?.pinned == nil }

    /// The video address just found shows what make the camera is: correct a first guess.
    mutating func learnMake(fromStream url: String) {
        guard make == .marshall, isFresh, let told = CameraMake.telling(fromStream: url), told != make else { return }
        use(told)
        streamURL = url
    }

    /// What steers this camera. `password` goes with `username` (only Canon asks for a login to
    /// be controlled).
    func makePTZ(password: String) -> PTZControl {
        switch make {
        case .canon:
            let client = CanonClient(host: host, port: UInt16(clamping: viscaPort),
                                     user: username.isEmpty ? nil : username, password: password)
            return CanonPTZ(client: client, maxPanSpeed: maxPanSpeed, maxTiltSpeed: maxTiltSpeed,
                            invertPan: invertPan, invertTilt: invertTilt)
        case .blackmagic:
            return BlackmagicCamera(client: BlackmagicClient(host: host, port: UInt16(clamping: viscaPort)))
        case .marshall, .avipas, .avipas2000:
            let client = ViscaClient(host: host, port: UInt16(clamping: viscaPort), framing: framing)
            return ViscaPTZ(client: client, maxPanSpeed: UInt8(clamping: maxPanSpeed), maxTiltSpeed: UInt8(clamping: maxTiltSpeed),
                            invertPan: invertPan, invertTilt: invertTilt, make: make)
        }
    }
}
