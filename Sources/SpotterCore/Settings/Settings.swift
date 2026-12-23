import CoreGraphics
import Foundation

/// The moments of a service. Each one gives every camera a job.
public enum ServiceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case worship, preaching, invitation, announcements, prayer, manual
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .worship: return "Worship"
        case .preaching: return "Preaching"
        case .invitation: return "Invitation"
        case .announcements: return "Announcements"
        case .prayer: return "Prayer"
        case .manual: return "Hands Off"
        }
    }

    public var explanation: String {
        switch self {
        case .worship: return "Slow, gentle moves between the band, the leader and the room."
        case .preaching: return "Stay with the preacher at a steady framing."
        case .invitation: return "Pastor and musicians only. Never the congregation."
        case .announcements: return "Follow whoever is speaking up front, a little wider."
        case .prayer: return "Every camera holds perfectly still."
        case .manual: return "Spotter lets go of every camera. Use the joysticks as usual."
        }
    }

    public var symbol: String {
        switch self {
        case .worship: return "music.note"
        case .preaching: return "book"
        case .invitation: return "heart"
        case .announcements: return "megaphone"
        case .prayer: return "hands.and.sparkles"
        case .manual: return "hand.raised"
        }
    }

    /// The modes shown as the big buttons.
    public static let serviceModes: [ServiceMode] = [.worship, .preaching, .invitation, .announcements, .prayer, .manual]
}

/// What a saved shot points at: together, a camera's places are its map of the room.
public enum PlaceKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case speaker, instrument, singers, stageWide, congregation, screen, other
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .speaker: return "Pulpit or speaker spot"
        case .instrument: return "Instrument (piano, keys, drums)"
        case .singers: return "Singers or band"
        case .stageWide: return "Whole stage"
        case .congregation: return "The congregation"
        case .screen: return "Screen"
        case .other: return "Something else"
        }
    }

    /// Unknown kinds (from a newer Spotter) read as "something else" instead of failing the whole file.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = PlaceKind(rawValue: raw) ?? .other
    }
}

/// A camera position saved by name ("Band wide", "Pulpit").
public struct SavedShot: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var position: PTZPosition
    /// What this shot shows, when someone has said. Shots of the congregation are kept off air
    /// during the invitation.
    public var place: PlaceKind?
    public init(id: UUID = UUID(), name: String, position: PTZPosition, place: PlaceKind? = nil) {
        self.id = id; self.name = name; self.position = position; self.place = place
    }
}

/// A slow camera motion played over a set time ("Push in on pulpit", "Pan across band").
public struct SavedMove: Codable, Identifiable, Hashable, Sendable {
    public enum Ending: String, Codable, CaseIterable, Identifiable, Sendable {
        /// Stay at the end framing.
        case hold
        /// Play back to the start, then forward again, pausing briefly at each end.
        case backAndForth
        /// Go back to the start (only while off air) and play again.
        case startOver

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .hold: return "Hold at the end"
            case .backAndForth: return "Go back and forth"
            case .startOver: return "Start over"
            }
        }
    }

    public var id: UUID
    public var name: String
    public var start: PTZPosition
    public var end: PTZPosition
    /// How long the move takes from start to end.
    public var seconds: Double
    public var ending: Ending

    public init(id: UUID = UUID(), name: String, start: PTZPosition, end: PTZPosition,
                seconds: Double = 10, ending: Ending = .hold) {
        self.id = id; self.name = name; self.start = start; self.end = end
        self.seconds = max(1, min(120, seconds)); self.ending = ending
    }
}

extension SavedMove {
    enum CodingKeys: String, CodingKey { case id, name, start, end, seconds, ending }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let start = try c.decode(PTZPosition.self, forKey: .start)
        self.init(id: try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
                  name: try c.decodeIfPresent(String.self, forKey: .name) ?? "Move",
                  start: start,
                  end: try c.decodeIfPresent(PTZPosition.self, forKey: .end) ?? start,
                  seconds: try c.decodeIfPresent(Double.self, forKey: .seconds) ?? 10,
                  ending: (try? c.decodeIfPresent(Ending.self, forKey: .ending)) ?? .hold)
    }
}

/// When a "Play a move" job starts its move.
public enum MoveStart: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Wait at the start framing; play when the camera is switched live.
    case whenLive
    /// Play as soon as the job starts (and keep going, if the move repeats).
    case rightAway

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .whenLive: return "When it goes live"
        case .rightAway: return "Right away"
        }
    }
}

/// What one camera does during one mode.
public enum CameraJob: Codable, Hashable, Sendable {
    /// Follow a person at this framing.
    case follow(ShotSize)
    /// Go to a saved shot and stay there (nil = stay wherever it is).
    case holdShot(UUID?)
    /// Move slowly between saved shots, waiting this many seconds on each. Only moves when off air.
    case rotate([UUID], seconds: Double)
    /// Don't move at all.
    case stayPut
    /// Play a saved move (nil = none chosen yet: hold still).
    case move(UUID?, start: MoveStart)

    public var kind: Kind {
        switch self {
        case .follow: return .follow
        case .holdShot: return .holdShot
        case .rotate: return .rotate
        case .stayPut: return .stayPut
        case .move: return .move
        }
    }

    public enum Kind: String, CaseIterable, Identifiable, Sendable {
        case follow, holdShot, rotate, move, stayPut
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .follow: return "Follow a person"
            case .holdShot: return "Hold a saved shot"
            case .rotate: return "Rotate through saved shots"
            case .move: return "Play a move"
            case .stayPut: return "Stay still"
            }
        }
    }
}

public enum CameraKind: String, Codable, Sendable {
    /// A real PTZ camera on the network.
    case network
    /// This Mac's own camera with a pretend pan/tilt/zoom, for practising.
    case practice
}

/// Normalised area of the picture (0...1, top-left origin) where Spotter looks for
/// people to follow, so someone standing up in the congregation doesn't steal the shot.
public struct StageZone: Codable, Equatable, Hashable, Sendable {
    public var minX: Double
    public var maxX: Double
    public var minY: Double
    public var maxY: Double

    public init(minX: Double = 0.05, maxX: Double = 0.95, minY: Double = 0.0, maxY: Double = 0.80) {
        self.minX = max(0, min(1, minX))
        self.maxX = max(0, min(1, maxX))
        self.minY = max(0, min(1, minY))
        self.maxY = max(0, min(1, maxY))
    }

    /// The stage fixed to the room (camera positions), once someone pins it. The edges above
    /// are then only the draft it was pinned from.
    public var pinned: PinnedStage?

    public func contains(_ point: CGPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }

    /// Whether this upper-body `box` (in a picture the camera took at `camera`) is someone on the
    /// stage. A pinned stage works however the camera is turned or zoomed: the person's waist must
    /// be between the stage's ends and above its front edge. Without a pin it falls back to the
    /// picture area (the middle of the box inside it).
    public func contains(box: CGRect, cameraAt camera: PTZPosition?, lens: LensCalibration) -> Bool {
        guard let pinned else { return contains(CGPoint(x: box.midX, y: box.midY)) }
        guard let camera else { return true }
        return pinned.contains(waist: CGPoint(x: box.midX, y: box.maxY), cameraAt: camera, lens: lens)
    }

    /// Pins the draft edges to the room, from a picture the camera took at `camera`.
    public func pinning(cameraAt camera: PTZPosition, lens: LensCalibration) -> StageZone {
        var z = self
        let left = RoomSurvey.position(of: CGPoint(x: minX, y: 0.5), at: camera, lens: lens).pan
        let right = RoomSurvey.position(of: CGPoint(x: maxX, y: 0.5), at: camera, lens: lens).pan
        let floor = RoomSurvey.position(of: CGPoint(x: 0.5, y: maxY), at: camera, lens: lens).tilt
        z.pinned = PinnedStage(panLeft: left, panRight: right, tiltFloor: floor)
        return z
    }

    enum CodingKeys: String, CodingKey { case minX, maxX, minY, maxY, pinned }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StageZone()
        self.init(minX: try c.decodeIfPresent(Double.self, forKey: .minX) ?? d.minX,
                  maxX: try c.decodeIfPresent(Double.self, forKey: .maxX) ?? d.maxX,
                  minY: try c.decodeIfPresent(Double.self, forKey: .minY) ?? d.minY,
                  maxY: try c.decodeIfPresent(Double.self, forKey: .maxY) ?? d.maxY)
        pinned = try? c.decodeIfPresent(PinnedStage.self, forKey: .pinned)
    }
}

/// The stage as camera positions: its two ends (pan) and its front edge (tilt). Stays put in the
/// room while the camera turns and zooms, unlike an area drawn on the picture.
public struct PinnedStage: Codable, Equatable, Hashable, Sendable {
    /// The pans of the stage's two ends (either order).
    public var panLeft: Int
    public var panRight: Int
    /// The tilt of the stage's front edge.
    public var tiltFloor: Int

    public init(panLeft: Int, panRight: Int, tiltFloor: Int) {
        self.panLeft = panLeft; self.panRight = panRight; self.tiltFloor = tiltFloor
    }

    /// Whether a person whose waist is at `waist` (in a picture taken at `camera`) stands on the stage.
    public func contains(waist: CGPoint, cameraAt camera: PTZPosition, lens: LensCalibration) -> Bool {
        let p = RoomSurvey.position(of: waist, at: camera, lens: lens)
        guard p.pan >= min(panLeft, panRight) && p.pan <= max(panLeft, panRight) else { return false }
        // Above the front edge: tilting up from the edge reaches the waist.
        return lens.tiltSign * (p.tilt - tiltFloor) >= 0
    }

    /// Where the stage's ends and front edge appear in a picture taken at `camera` (fractions of
    /// the picture; may lie outside 0...1 when that part of the stage is out of view).
    public func outline(cameraAt camera: PTZPosition, lens: LensCalibration) -> (left: Double, right: Double, floor: Double) {
        let a = RoomSurvey.point(ofPan: panLeft, tilt: tiltFloor, at: camera, lens: lens)
        let b = RoomSurvey.point(ofPan: panRight, tilt: tiltFloor, at: camera, lens: lens)
        return (min(a.x, b.x), max(a.x, b.x), a.y)
    }
}

public struct CameraConfig: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: CameraKind
    /// Who made it, which decides how Spotter talks to it.
    public var make: CameraMake = .marshall
    public var host: String
    /// Where control messages go: a VISCA port, or the web port on a Canon.
    public var viscaPort: Int
    public var framing: ViscaFraming
    /// Leave blank to let Spotter find the camera's video address.
    public var streamURL: String
    public var username: String
    /// Which switcher input this camera is plugged into (1-based), if known.
    public var switcherInput: Int?
    public var maxPanSpeed: Int
    public var maxTiltSpeed: Int
    public var invertPan: Bool
    public var invertTilt: Bool
    public var shots: [SavedShot]
    public var moves: [SavedMove]
    /// Optional stage area: when set, automatic target picking ignores people outside it.
    public var stageZone: StageZone?
    /// Fine-tune headroom (-0.15...0.15, positive moves the person lower / more headroom).
    public var framingVerticalOffset: Double
    /// Fine-tune shot tightness (-0.2...0.2, positive zooms in slightly tighter).
    public var framingSizeOffset: Double
    /// How much this camera sees at each zoom, measured by the room survey.
    public var lens: LensCalibration?
    /// When following and nobody has been on the stage for a while, go to this saved shot.
    public var idleShotID: UUID?
    /// Saved color and brightness, by name.
    public var looks: [SavedLook] = []
    /// Safe pan/tilt/zoom operating bounds learned from operators.
    public var operatingBounds: CameraBoundsConfig?
    /// Learned speed, smoothness, speed zones, and main action spot.
    public var learnedMotion: LearnedMotionConfig?

    public init(id: UUID = UUID(), name: String, kind: CameraKind = .network, host: String = "",
                viscaPort: Int = Int(ViscaIP.defaultPort), framing: ViscaFraming = .sonyHeader, streamURL: String = "",
                username: String = "", switcherInput: Int? = nil, maxPanSpeed: Int = 0x18, maxTiltSpeed: Int = 0x14,
                invertPan: Bool = false, invertTilt: Bool = false, shots: [SavedShot] = [], moves: [SavedMove] = [], stageZone: StageZone? = nil,
                framingVerticalOffset: Double = 0, framingSizeOffset: Double = 0) {
        self.id = id; self.name = name; self.kind = kind; self.host = host; self.viscaPort = viscaPort
        self.framing = framing; self.streamURL = streamURL; self.username = username
        self.switcherInput = switcherInput; self.maxPanSpeed = maxPanSpeed; self.maxTiltSpeed = maxTiltSpeed
        self.invertPan = invertPan; self.invertTilt = invertTilt; self.shots = shots; self.moves = moves; self.stageZone = stageZone
        self.framingVerticalOffset = max(-0.15, min(0.15, framingVerticalOffset))
        self.framingSizeOffset = max(-0.2, min(0.2, framingSizeOffset))
    }
}

/// One big button on the easy switcher strip.
public struct SwitcherButtonConfig: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// What it shows or runs, e.g. "IN:4". The rest is spelled the switcher's own way (see
    /// `RossTalk.specialCommands` and `AtemButton`).
    public var source: String
    public init(id: UUID = UUID(), name: String, source: String) { self.id = id; self.name = name; self.source = source }
}

public struct SwitcherKeyConfig: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var keyNumber: Int
    public init(id: UUID = UUID(), name: String, keyNumber: Int) {
        self.id = id; self.name = name; self.keyNumber = max(1, min(8, keyNumber))
    }
}

public struct SwitcherConfig: Codable, Hashable, Sendable {
    /// Many churches key their lower-third lyrics on Key 1, so a fresh setup starts with that button.
    public static let standardKeys = [SwitcherKeyConfig(name: "Lyrics", keyNumber: 1)]

    public var enabled: Bool
    public var make: SwitcherMake
    public var host: String
    public var port: Int
    /// Which ME is the program ME. On a Carbonite Solo this is usually 1.
    public var me: Int {
        didSet { if me != oldValue { keyRepair.atemLook = nil } }  // that was another M/E's key
    }
    /// Port Spotter listens on for TSL tally from a Ross. An ATEM sends its own over the connection.
    public var tallyPort: Int
    /// Smooth mix (true) or straight cut (false) when a button is pressed.
    public var smoothTakes: Bool
    /// Length of the smooth mix, in frames (30 = one second).
    public var transitionFrames: Int
    /// Extra buttons beyond the cameras (slides, video player, ...).
    public var extraSources: [SwitcherButtonConfig]
    /// Key used for lower-thirds, if they want a button for it.
    public var lowerThirdKey: Int?
    /// Additional named keyer buttons (Lyrics, Logo, etc.).
    public var extraKeys: [SwitcherKeyConfig]
    /// When on, Spotter takes the suggested camera automatically during Worship.
    public var autoSwitchWorship: Bool
    /// When on, Spotter also takes the suggested camera during the Invitation (never one on the congregation).
    public var autoSwitchInvitation: Bool
    /// When on, Worship/Prayer use a slower dissolve and Announcements uses a faster mix.
    public var modeBasedTransitions: Bool
    /// Optional switcher input (e.g. Slides IN:4); when live on Program, cameras hold still.
    public var holdCamerasOnInput: Int?
    /// Puts the lyrics key right whenever lyrics come on.
    public var keyRepair: KeyRepairConfig

    public init(enabled: Bool = false, host: String = "", port: Int = Int(RossTalk.defaultPort), me: Int = 1,
                tallyPort: Int = Int(TSL31.defaultPort), smoothTakes: Bool = true, transitionFrames: Int = 30,
                extraSources: [SwitcherButtonConfig] = [], lowerThirdKey: Int? = nil,
                extraKeys: [SwitcherKeyConfig] = SwitcherConfig.standardKeys, autoSwitchWorship: Bool = false,
                modeBasedTransitions: Bool = false, holdCamerasOnInput: Int? = nil, autoSwitchInvitation: Bool = false,
                keyRepair: KeyRepairConfig = KeyRepairConfig(), make: SwitcherMake = .ross) {
        self.enabled = enabled; self.make = make; self.host = host; self.port = port; self.me = me; self.tallyPort = tallyPort
        self.smoothTakes = smoothTakes; self.transitionFrames = transitionFrames
        self.extraSources = extraSources; self.lowerThirdKey = lowerThirdKey
        self.extraKeys = extraKeys; self.autoSwitchWorship = autoSwitchWorship
        self.modeBasedTransitions = modeBasedTransitions; self.holdCamerasOnInput = holdCamerasOnInput
        self.autoSwitchInvitation = autoSwitchInvitation
        self.keyRepair = keyRepair
        keepKeysInRange()
    }

    /// Changes who made the switcher, with the port and limits that go with it. Buttons stay.
    /// `before` is how things were the last time it was this make: going back to it gets the keys
    /// and the remembered look back, so looking at the other make does no harm.
    public mutating func use(_ newMake: SwitcherMake, before: SwitcherConfig? = nil) {
        guard newMake != make else { return }
        make = newMake
        port = newMake.defaultPort
        me = min(me, newMake.mixEffects.upperBound)
        keyRepair.atemLook = nil
        if let before, before.make == newMake {
            port = before.port
            me = before.me
            lowerThirdKey = before.lowerThirdKey
            keyRepair = before.keyRepair
            for i in extraKeys.indices {
                if let key = before.extraKeys.first(where: { $0.id == extraKeys[i].id }) { extraKeys[i].keyNumber = key.keyNumber }
            }
        }
        keepKeysInRange()
    }

    private mutating func keepKeysInRange() {
        let most = make.keys.upperBound
        for i in extraKeys.indices { extraKeys[i].keyNumber = min(most, extraKeys[i].keyNumber) }
        if let k = lowerThirdKey, k > most { lowerThirdKey = nil }
        if keyRepair.key > most { keyRepair.key = most }
    }

    /// What the church calls the key that gets repaired ("Lyrics").
    public var repairedKeyName: String {
        extraKeys.first { $0.keyNumber == keyRepair.key && !$0.name.isEmpty }?.name ?? "Lyrics"
    }

    /// The parts of the service where Spotter may switch cameras by itself.
    public var autoSwitchModes: Set<ServiceMode> {
        var modes: Set<ServiceMode> = []
        if autoSwitchWorship { modes.insert(.worship) }
        if autoSwitchInvitation { modes.insert(.invitation) }
        return modes
    }
}

public struct CueSyncConfig: Codable, Hashable, Sendable {
    public static let prayerDefault = "prayer, communion"
    /// Before the invitation had its own keywords, "response" selected Prayer.
    static let oldPrayerDefault = "prayer, communion, response"
    public var enabled: Bool
    public var host: String
    public var port: Int
    public var worshipKeywords: String
    public var preachingKeywords: String
    public var announcementsKeywords: String
    public var prayerKeywords: String
    public var invitationKeywords: String
    /// Optional key to turn on during Worship cues and off when leaving Worship.
    public var worshipKeyer: Int?

    public init(enabled: Bool = false, host: String = "", port: Int = 1025,
                worshipKeywords: String = "worship, song, praise, opener, closer",
                preachingKeywords: String = "sermon, message, preaching, teaching",
                announcementsKeywords: String = "announcements, welcome, host, offering",
                prayerKeywords: String = CueSyncConfig.prayerDefault,
                invitationKeywords: String = "invitation, response, altar call",
                worshipKeyer: Int? = nil) {
        self.enabled = enabled
        self.host = host
        self.port = port
        self.worshipKeywords = worshipKeywords
        self.preachingKeywords = preachingKeywords
        self.announcementsKeywords = announcementsKeywords
        self.prayerKeywords = prayerKeywords
        self.invitationKeywords = invitationKeywords
        self.worshipKeyer = worshipKeyer
    }
}

public struct RemoteControlConfig: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var port: Int

    public init(enabled: Bool = false, port: Int = 52391) {
        self.enabled = enabled
        self.port = port
    }
}

/// Finding cameras and switchers on the network by looking for them.
public struct DiscoveryConfig: Codable, Hashable, Sendable {
    /// Have a quiet look for new devices each time Spotter starts.
    public var scanOnLaunch: Bool

    public init(scanOnLaunch: Bool = true) {
        self.scanOnLaunch = scanOnLaunch
    }
}

public struct SpotterSettings: Codable, Equatable, Sendable {
    public var cameras: [CameraConfig]
    /// jobs[mode][camera id] — missing entries fall back to the defaults.
    public var jobs: [String: [String: CameraJob]]
    public var switcher: SwitcherConfig
    public var mode: ServiceMode
    public var recoveryShots: [String: ShotReference] = [:]
    public var cues: [ServiceCue] = []
    public var worshipHoldSeconds: Int = 16
    public var proPresenterAddress: String = ""
    public var cueSync: CueSyncConfig = CueSyncConfig()
    public var remoteControl: RemoteControlConfig = RemoteControlConfig()
    public var companion: CompanionConfig = CompanionConfig()
    /// Using Claude from inside Spotter: this month's spending and its limit.
    public var ai: ClaudeConfig = ClaudeConfig()
    /// Watching the switcher's program output to know which camera is on the screen.
    public var programFeed: ProgramFeedConfig = ProgramFeedConfig()
    /// followFraming[mode][camera id]: headroom and placement for follow shots. Missing = normal.
    public var followFraming: [String: [String: FollowFraming]] = [:]
    /// Learn mode: quiet learning and adopting what it learns.
    public var learn: LearnConfig = LearnConfig()
    /// Finding cameras and switchers on the network.
    public var discovery: DiscoveryConfig = DiscoveryConfig()
    /// Recording the service and going live.
    public var recording: RecordingConfig = RecordingConfig()
    /// Cameras connected with a factory password still in place (Spotter's own note, shown so the
    /// church can change it). Keyed by camera id.
    public var factoryPasswordCameras: Set<String> = []
    /// Switcher preferences and per-mode cadence learned from operators.
    public var directorPreferences: LearnedDirectorConfig?
    /// Listening to the director's calls on comms.
    public var voice: VoiceConfig = VoiceConfig()

    public init(cameras: [CameraConfig], jobs: [String: [String: CameraJob]] = [:],
                switcher: SwitcherConfig = SwitcherConfig(), mode: ServiceMode = .manual) {
        self.cameras = cameras; self.jobs = jobs; self.switcher = switcher; self.mode = mode
    }

    /// A fresh setup: three cameras waiting for their addresses.
    public static func starter() -> SpotterSettings {
        let cams = [
            CameraConfig(name: "Camera 1", host: "", switcherInput: 1),
            CameraConfig(name: "Camera 2", host: "", switcherInput: 2),
            CameraConfig(name: "Camera 3", host: "", switcherInput: 3),
        ]
        return SpotterSettings(cameras: cams,
                               switcher: SwitcherConfig(extraSources: [SwitcherButtonConfig(name: "Slides", source: "IN:4")]))
    }

    public func job(for mode: ServiceMode, camera: CameraConfig) -> CameraJob {
        if mode == .manual || !camera.turns { return .stayPut }
        if let j = jobs[mode.rawValue]?[camera.id.uuidString] { return InvitationPrivacy.adjusted(j, for: mode) }
        let index = cameras.firstIndex(of: camera) ?? 0
        return InvitationPrivacy.adjusted(Self.defaultJob(mode: mode, cameraIndex: index), for: mode)
    }

    public mutating func setJob(_ job: CameraJob, mode: ServiceMode, camera: UUID) {
        jobs[mode.rawValue, default: [:]][camera.uuidString] = job
    }

    public func framing(for mode: ServiceMode, camera: UUID) -> FollowFraming {
        followFraming[mode.rawValue]?[camera.uuidString] ?? FollowFraming()
    }

    public mutating func setFraming(_ f: FollowFraming, mode: ServiceMode, camera: UUID) {
        followFraming[mode.rawValue, default: [:]][camera.uuidString] = f
    }

    /// Starting jobs: camera 1 follows the person up front, camera 2 holds the wide
    /// shot, camera 3 roams (or follows wide while preaching).
    public static func defaultJob(mode: ServiceMode, cameraIndex: Int) -> CameraJob {
        switch (mode, cameraIndex) {
        case (.manual, _), (.prayer, _): return .stayPut
        case (.worship, 0): return .follow(.medium)
        case (.worship, 2): return .rotate([], seconds: 15)
        case (.preaching, 0): return .follow(.medium)
        case (.preaching, 2): return .follow(.wide)
        case (.announcements, 0): return .follow(.wide)
        // The invitation: tight on the pastor, nothing wide enough to take in the room.
        case (.invitation, 0): return .follow(.close)
        case (.invitation, 1): return .follow(.medium)
        default: return .holdShot(nil)
        }
    }
}

/// Reads and writes settings as JSON in Application Support.
public struct SettingsStore: Sendable {
    public let url: URL

    public init(url: URL? = nil) {
        if let url { self.url = url; return }
        // For testing against the simulator without touching the real settings.
        if let override = ProcessInfo.processInfo.environment["SPOTTER_SETTINGS"], !override.isEmpty {
            self.url = URL(fileURLWithPath: override)
            return
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.url = base.appendingPathComponent("Spotter", isDirectory: true).appendingPathComponent("settings.json")
    }

    public func load() -> SpotterSettings {
        guard let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(SpotterSettings.self, from: data) else { return .starter() }
        return s
    }

    public func save(_ s: SpotterSettings) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(s).write(to: url, options: .atomic)
    }
}

// MARK: - Forgiving decoding
// Settings saved by an older Spotter may lack newer fields. Missing fields take their
// defaults instead of the whole file being thrown away.

extension CameraConfig {
    enum CodingKeys: String, CodingKey {
        case id, name, kind, host, viscaPort, framing, streamURL, username, switcherInput
        case maxPanSpeed, maxTiltSpeed, invertPan, invertTilt, shots, moves, stageZone
        case framingVerticalOffset, framingSizeOffset, lens, idleShotID, make, looks
        case operatingBounds, learnedMotion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CameraConfig(name: "Camera")
        self.init(id: try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
                  name: try c.decodeIfPresent(String.self, forKey: .name) ?? d.name,
                  kind: try c.decodeIfPresent(CameraKind.self, forKey: .kind) ?? d.kind,
                  host: try c.decodeIfPresent(String.self, forKey: .host) ?? d.host,
                  viscaPort: try c.decodeIfPresent(Int.self, forKey: .viscaPort) ?? d.viscaPort,
                  framing: try c.decodeIfPresent(ViscaFraming.self, forKey: .framing) ?? d.framing,
                  streamURL: try c.decodeIfPresent(String.self, forKey: .streamURL) ?? d.streamURL,
                  username: try c.decodeIfPresent(String.self, forKey: .username) ?? d.username,
                  switcherInput: try c.decodeIfPresent(Int.self, forKey: .switcherInput),
                  maxPanSpeed: try c.decodeIfPresent(Int.self, forKey: .maxPanSpeed) ?? d.maxPanSpeed,
                  maxTiltSpeed: try c.decodeIfPresent(Int.self, forKey: .maxTiltSpeed) ?? d.maxTiltSpeed,
                  invertPan: try c.decodeIfPresent(Bool.self, forKey: .invertPan) ?? d.invertPan,
                  invertTilt: try c.decodeIfPresent(Bool.self, forKey: .invertTilt) ?? d.invertTilt,
                  shots: try c.decodeIfPresent([SavedShot].self, forKey: .shots) ?? [],
                  moves: (try? c.decodeIfPresent([SavedMove].self, forKey: .moves)) ?? [],
                  stageZone: try c.decodeIfPresent(StageZone.self, forKey: .stageZone),
                  framingVerticalOffset: try c.decodeIfPresent(Double.self, forKey: .framingVerticalOffset) ?? 0,
                  framingSizeOffset: try c.decodeIfPresent(Double.self, forKey: .framingSizeOffset) ?? 0)
        lens = try? c.decodeIfPresent(LensCalibration.self, forKey: .lens)
        idleShotID = try? c.decodeIfPresent(UUID.self, forKey: .idleShotID)
        make = (try? c.decodeIfPresent(CameraMake.self, forKey: .make)) ?? .marshall
        looks = (try? c.decodeIfPresent([SavedLook].self, forKey: .looks)) ?? []
        operatingBounds = try? c.decodeIfPresent(CameraBoundsConfig.self, forKey: .operatingBounds)
        learnedMotion = try? c.decodeIfPresent(LearnedMotionConfig.self, forKey: .learnedMotion)
    }
}

extension SwitcherConfig {
    enum CodingKeys: String, CodingKey {
        case enabled, host, port, me, tallyPort, smoothTakes, transitionFrames, extraSources, lowerThirdKey
        case extraKeys, autoSwitchWorship, modeBasedTransitions, holdCamerasOnInput, autoSwitchInvitation, keyRepair, make
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SwitcherConfig()
        let lowerThirdKey = try c.decodeIfPresent(Int.self, forKey: .lowerThirdKey)
        // Settings from before keyer buttons existed get the Lyrics button, unless the
        // name/caption button already uses Key 1.
        let keys = try c.decodeIfPresent([SwitcherKeyConfig].self, forKey: .extraKeys)
            ?? (lowerThirdKey == 1 ? [] : SwitcherConfig.standardKeys)
        self.init(enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled,
                  host: try c.decodeIfPresent(String.self, forKey: .host) ?? d.host,
                  port: try c.decodeIfPresent(Int.self, forKey: .port) ?? d.port,
                  me: try c.decodeIfPresent(Int.self, forKey: .me) ?? d.me,
                  tallyPort: try c.decodeIfPresent(Int.self, forKey: .tallyPort) ?? d.tallyPort,
                  smoothTakes: try c.decodeIfPresent(Bool.self, forKey: .smoothTakes) ?? d.smoothTakes,
                  transitionFrames: try c.decodeIfPresent(Int.self, forKey: .transitionFrames) ?? d.transitionFrames,
                  extraSources: try c.decodeIfPresent([SwitcherButtonConfig].self, forKey: .extraSources) ?? [],
                  lowerThirdKey: lowerThirdKey,
                  extraKeys: keys,
                  autoSwitchWorship: try c.decodeIfPresent(Bool.self, forKey: .autoSwitchWorship) ?? false,
                  modeBasedTransitions: try c.decodeIfPresent(Bool.self, forKey: .modeBasedTransitions) ?? false,
                  holdCamerasOnInput: try c.decodeIfPresent(Int.self, forKey: .holdCamerasOnInput),
                  autoSwitchInvitation: try c.decodeIfPresent(Bool.self, forKey: .autoSwitchInvitation) ?? false,
                  keyRepair: (try? c.decodeIfPresent(KeyRepairConfig.self, forKey: .keyRepair)) ?? KeyRepairConfig(),
                  make: (try? c.decodeIfPresent(SwitcherMake.self, forKey: .make)) ?? .ross)
    }
}

extension CueSyncConfig {
    enum CodingKeys: String, CodingKey {
        case enabled, host, port, worshipKeywords, preachingKeywords, announcementsKeywords, prayerKeywords
        case invitationKeywords, worshipKeyer
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CueSyncConfig()
        let invitation = try c.decodeIfPresent(String.self, forKey: .invitationKeywords)
        var prayer = try c.decodeIfPresent(String.self, forKey: .prayerKeywords) ?? d.prayerKeywords
        // Settings from before the Invitation existed: "response" now belongs to it.
        if invitation == nil && prayer == Self.oldPrayerDefault { prayer = Self.prayerDefault }
        self.init(enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled,
                  host: try c.decodeIfPresent(String.self, forKey: .host) ?? d.host,
                  port: try c.decodeIfPresent(Int.self, forKey: .port) ?? d.port,
                  worshipKeywords: try c.decodeIfPresent(String.self, forKey: .worshipKeywords) ?? d.worshipKeywords,
                  preachingKeywords: try c.decodeIfPresent(String.self, forKey: .preachingKeywords) ?? d.preachingKeywords,
                  announcementsKeywords: try c.decodeIfPresent(String.self, forKey: .announcementsKeywords) ?? d.announcementsKeywords,
                  prayerKeywords: prayer,
                  invitationKeywords: invitation ?? d.invitationKeywords,
                  worshipKeyer: try c.decodeIfPresent(Int.self, forKey: .worshipKeyer))
    }
}

extension RemoteControlConfig {
    enum CodingKeys: String, CodingKey { case enabled, port }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RemoteControlConfig()
        self.init(enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled,
                  port: try c.decodeIfPresent(Int.self, forKey: .port) ?? d.port)
    }
}

extension SpotterSettings {
    enum CodingKeys: String, CodingKey {
        case cameras, jobs, switcher, mode, recoveryShots, cues, worshipHoldSeconds, proPresenterAddress, cueSync, remoteControl
        case companion, ai, programFeed, followFraming, learn, discovery, factoryPasswordCameras, recording, directorPreferences, voice
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(cameras: try c.decodeIfPresent([CameraConfig].self, forKey: .cameras) ?? [],
                  jobs: (try? c.decodeIfPresent([String: [String: CameraJob]].self, forKey: .jobs)) ?? [:],
                  switcher: try c.decodeIfPresent(SwitcherConfig.self, forKey: .switcher) ?? SwitcherConfig(),
                  mode: (try? c.decodeIfPresent(ServiceMode.self, forKey: .mode)) ?? .manual)
        recoveryShots = (try? c.decodeIfPresent([String: ShotReference].self, forKey: .recoveryShots)) ?? [:]
        cues = (try? c.decodeIfPresent([ServiceCue].self, forKey: .cues)) ?? []
        worshipHoldSeconds = (try? c.decodeIfPresent(Int.self, forKey: .worshipHoldSeconds)) ?? 16
        proPresenterAddress = (try? c.decodeIfPresent(String.self, forKey: .proPresenterAddress)) ?? ""
        cueSync = (try? c.decodeIfPresent(CueSyncConfig.self, forKey: .cueSync)) ?? CueSyncConfig()
        remoteControl = (try? c.decodeIfPresent(RemoteControlConfig.self, forKey: .remoteControl)) ?? RemoteControlConfig()
        companion = (try? c.decodeIfPresent(CompanionConfig.self, forKey: .companion)) ?? CompanionConfig()
        ai = (try? c.decodeIfPresent(ClaudeConfig.self, forKey: .ai)) ?? ClaudeConfig()
        programFeed = (try? c.decodeIfPresent(ProgramFeedConfig.self, forKey: .programFeed)) ?? ProgramFeedConfig()
        followFraming = (try? c.decodeIfPresent([String: [String: FollowFraming]].self, forKey: .followFraming)) ?? [:]
        learn = (try? c.decodeIfPresent(LearnConfig.self, forKey: .learn)) ?? LearnConfig()
        discovery = (try? c.decodeIfPresent(DiscoveryConfig.self, forKey: .discovery)) ?? DiscoveryConfig()
        recording = (try? c.decodeIfPresent(RecordingConfig.self, forKey: .recording)) ?? RecordingConfig()
        factoryPasswordCameras = (try? c.decodeIfPresent(Set<String>.self, forKey: .factoryPasswordCameras)) ?? []
        directorPreferences = try? c.decodeIfPresent(LearnedDirectorConfig.self, forKey: .directorPreferences)
        voice = (try? c.decodeIfPresent(VoiceConfig.self, forKey: .voice)) ?? VoiceConfig()
    }
}

public extension SwitcherConfig {
    /// A field of the extra button with this id, or "" once that button is gone.
    /// Setup's text boxes read through this (by id, never by position), so a box that is
    /// still being edited while its button is removed reads "" instead of crashing.
    func extraSource(_ id: UUID, _ field: KeyPath<SwitcherButtonConfig, String>) -> String {
        extraSources.first { $0.id == id }?[keyPath: field] ?? ""
    }

    /// Changes a field of the extra button with this id; does nothing if it was removed.
    mutating func setExtraSource(_ id: UUID, _ field: WritableKeyPath<SwitcherButtonConfig, String>, to value: String) {
        guard let i = extraSources.firstIndex(where: { $0.id == id }) else { return }
        extraSources[i][keyPath: field] = value
    }
}
