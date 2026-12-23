import Foundation

/// Where a phone companion request goes. Paths are relative to wherever the page is served
/// (the Mac directly, or later through the relay), so the page uses relative links only.
public enum CompanionRoute: Equatable, Sendable {
    case page
    case manifest
    case icon
    case pair
    case state
    case frame(UUID)
    case action
    /// A paired phone asks for a code to connect Claude.
    case connectCode
    case mcp
    case mcpNotStreaming
    case protectedResource
    case authServer
    case oauthRegister
    case oauthAuthorize
    case oauthToken
}

public enum CompanionRouter {
    public static func route(_ request: HTTPRequest) -> CompanionRoute? {
        let parts = request.path.split(separator: "/").map(String.init)
        switch (request.method, parts) {
        case ("GET", []), ("GET", ["index.html"]): return .page
        case ("GET", ["manifest.webmanifest"]): return .manifest
        case ("GET", ["icon.svg"]): return .icon
        case ("POST", ["api", "pair"]): return .pair
        case ("GET", ["api", "state"]): return .state
        case ("POST", ["api", "action"]): return .action
        case ("POST", ["api", "connect-code"]): return .connectCode
        case ("POST", ["mcp"]): return .mcp
        case ("GET", ["mcp"]), ("DELETE", ["mcp"]): return .mcpNotStreaming
        case ("GET", [".well-known", "oauth-protected-resource"]),
             ("GET", [".well-known", "oauth-protected-resource", "mcp"]): return .protectedResource
        case ("GET", [".well-known", "oauth-authorization-server"]),
             ("GET", [".well-known", "openid-configuration"]): return .authServer
        case ("POST", ["oauth", "register"]): return .oauthRegister
        case ("GET", ["oauth", "authorize"]), ("POST", ["oauth", "authorize"]): return .oauthAuthorize
        case ("POST", ["oauth", "token"]): return .oauthToken
        case ("GET", let p) where p.count == 4 && p[0] == "api" && p[1] == "camera" && p[3] == "frame.jpg":
            return UUID(uuidString: p[2]).map { .frame($0) }
        default: return nil
        }
    }

    /// Routes that need a paired phone's key.
    public static func needsKey(_ route: CompanionRoute) -> Bool {
        switch route {
        case .state, .frame, .action, .connectCode: return true
        // Claude's requests carry their own sign-in, checked separately.
        default: return false
        }
    }

    /// POSTs must say they are JSON. Browsers can't send that across sites without asking
    /// first, and Spotter never says yes, so another web page can't press buttons.
    public static func isJSONPost(_ request: HTTPRequest) -> Bool {
        guard request.method == "POST" else { return true }
        // OAuth's sign-in form and token requests are form-encoded by design; they need a code or key anyway.
        if request.path.hasSuffix("/oauth/authorize") || request.path.hasSuffix("/oauth/token") { return true }
        return (request.headers["content-type"] ?? "").lowercased().hasPrefix("application/json")
    }
}

/// Something a phone asked Spotter to do.
public enum CompanionAction: Equatable, Sendable {
    case setMode(ServiceMode)
    case take(source: String, confirmed: Bool)
    case cut
    case auto
    case fadeToBlack
    case toggleKey(Int)
    /// Put the lyrics key's settings back the way they should be.
    case fixLyrics
    case pause(UUID)
    case letSpotterDrive(UUID)
    case followSomeoneElse(UUID)
    case goToShot(camera: UUID, shot: UUID)
    case playMove(camera: UUID, move: UUID)
    case stop(UUID)
    /// Hold-to-steer: speeds from -1 to 1. The phone repeats this while a button is held;
    /// Spotter stops the camera if the repeats stop arriving.
    case nudge(camera: UUID, pan: Double, tilt: Double, zoom: Double)
    /// Learn mode's whole-service switch.
    case learn(Bool)
    case record(Bool, confirmed: Bool)
    /// Go live, or end the stream.
    case stream(Bool, confirmed: Bool)

    public static func decode(_ data: Data) -> CompanionAction? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let name = obj["action"] as? String else { return nil }
        func uuid(_ key: String) -> UUID? { (obj[key] as? String).flatMap(UUID.init(uuidString:)) }
        func speed(_ key: String) -> Double {
            let v = (obj[key] as? NSNumber)?.doubleValue ?? 0
            return v.isFinite ? max(-1, min(1, v)) : 0
        }
        switch name {
        case "setMode":
            return (obj["mode"] as? String).flatMap(ServiceMode.init(rawValue:)).map { .setMode($0) }
        case "take":
            guard let s = obj["source"] as? String, !s.isEmpty else { return nil }
            return .take(source: s, confirmed: (obj["confirm"] as? Bool) ?? false)
        case "cut": return .cut
        case "auto": return .auto
        case "fadeToBlack": return .fadeToBlack
        case "toggleKey":
            guard let n = (obj["number"] as? NSNumber)?.intValue, SwitcherMake.atem.keys.contains(n) else { return nil }
            return .toggleKey(n)
        case "fixLyrics": return .fixLyrics
        case "pause": return uuid("camera").map { .pause($0) }
        case "letSpotterDrive": return uuid("camera").map { .letSpotterDrive($0) }
        case "followSomeoneElse": return uuid("camera").map { .followSomeoneElse($0) }
        case "goToShot":
            guard let c = uuid("camera"), let s = uuid("shot") else { return nil }
            return .goToShot(camera: c, shot: s)
        case "playMove":
            guard let c = uuid("camera"), let m = uuid("move") else { return nil }
            return .playMove(camera: c, move: m)
        case "stop": return uuid("camera").map { .stop($0) }
        case "learn":
            guard let on = obj["on"] as? Bool else { return nil }
            return .learn(on)
        case "record", "stream":
            guard let on = obj["on"] as? Bool else { return nil }
            let confirmed = (obj["confirm"] as? Bool) ?? false
            return name == "record" ? .record(on, confirmed: confirmed) : .stream(on, confirmed: confirmed)
        case "nudge":
            guard let c = uuid("camera") else { return nil }
            return .nudge(camera: c, pan: speed("pan"), tilt: speed("tilt"), zoom: speed("zoom"))
        default: return nil
        }
    }
}

/// Everything the phone shows, refreshed about once a second.
public struct CompanionState: Codable, Equatable, Sendable {
    public struct Mode: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public init(id: String, title: String) { self.id = id; self.title = title }
    }
    public struct Item: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var active: Bool
        public init(id: String, name: String, active: Bool = false) { self.id = id; self.name = name; self.active = active }
    }
    public struct Camera: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var onAir: Bool
        public var paused: Bool
        public var hasVideo: Bool
        public var status: String
        /// working, waiting, idle or problem.
        public var tone: String
        public var job: String
        public var follows: Bool
        public var practice: Bool
        /// It has motors to steer. false = a person points it.
        public var turns: Bool
        public var shots: [Item]
        public var moves: [Item]
        public init(id: String, name: String, onAir: Bool, paused: Bool, hasVideo: Bool, status: String, tone: String,
                    job: String, follows: Bool, practice: Bool, turns: Bool = true, shots: [Item], moves: [Item]) {
            self.id = id; self.name = name; self.onAir = onAir; self.paused = paused; self.hasVideo = hasVideo
            self.status = status; self.tone = tone; self.job = job; self.follows = follows; self.practice = practice
            self.turns = turns; self.shots = shots; self.moves = moves
        }
    }
    public struct Source: Codable, Equatable, Sendable {
        public var name: String
        public var source: String
        public var program: Bool
        public var preview: Bool
        public init(name: String, source: String, program: Bool, preview: Bool) {
            self.name = name; self.source = source; self.program = program; self.preview = preview
        }
    }
    public struct Key: Codable, Equatable, Sendable {
        public var name: String
        public var number: Int
        public var on: Bool
        public init(name: String, number: Int, on: Bool) { self.name = name; self.number = number; self.on = on }
    }

    public var ok = true
    public var deviceName: String
    public var mode: String
    public var modes: [Mode]
    public var rehearsal: Bool
    public var switcherOn: Bool
    public var tallyReceiving: Bool
    public var smoothTakes: Bool
    public var switcherMessage: String?
    public var sources: [Source]
    public var keys: [Key]
    public var cameras: [Camera]
    /// The address to add in Claude as a connector, when Spotter is reachable from anywhere.
    public var claudeConnector: String?
    /// Learn mode: whether it's watching, how it's going, and the latest report's coaching notes.
    public struct Learn: Codable, Equatable, Sendable {
        public var on: Bool
        public var status: String
        public var headline: String?
        public var coaching: String?
        public init(on: Bool, status: String, headline: String? = nil, coaching: String? = nil) {
            self.on = on; self.status = status; self.headline = headline; self.coaching = coaching
        }
    }
    public var learn: Learn?
    /// Recording and the live stream; nil when neither is set up.
    public struct Recording: Codable, Equatable, Sendable {
        /// Some recorder isn't recording yet.
        public var canRecord: Bool
        public var recording: Bool
        public var canStream: Bool
        public var live: Bool
        /// How each recorder and the stream are doing, in words.
        public var lines: [String]
        public var warnings: [String]
        public var message: String?
        public init(canRecord: Bool, recording: Bool, canStream: Bool, live: Bool, lines: [String], warnings: [String], message: String?) {
            self.canRecord = canRecord; self.recording = recording; self.canStream = canStream; self.live = live
            self.lines = lines; self.warnings = warnings; self.message = message
        }
    }
    public var recording: Recording?
    /// What the button that repairs the lyrics key says; nil when repairs aren't set up.
    public var fixLyrics: String?
    /// Someone changed the lyrics key while lyrics were up: what to say about it.
    public var lyricsWarning: String?
    /// While Spotter listens to the director: what it last heard and did, or what's wrong.
    public var director: String?

    public init(deviceName: String, mode: String, modes: [Mode], rehearsal: Bool, switcherOn: Bool,
                tallyReceiving: Bool, smoothTakes: Bool, switcherMessage: String?, sources: [Source], keys: [Key],
                cameras: [Camera], claudeConnector: String? = nil) {
        self.deviceName = deviceName; self.mode = mode; self.modes = modes; self.rehearsal = rehearsal
        self.switcherOn = switcherOn; self.tallyReceiving = tallyReceiving; self.smoothTakes = smoothTakes
        self.switcherMessage = switcherMessage; self.sources = sources; self.keys = keys; self.cameras = cameras
        self.claudeConnector = claudeConnector
    }
}

extension CompanionState {
    public func withRecording(_ r: Recording?) -> CompanionState { var c = self; c.recording = r; return c }
    public func withLearn(_ l: Learn) -> CompanionState { var c = self; c.learn = l; return c }
    public func withDirector(_ line: String?) -> CompanionState { var c = self; c.director = line; return c }
    public func withFixLyrics(_ title: String?, warning: String? = nil) -> CompanionState {
        var c = self
        c.fixLyrics = title
        c.lyricsWarning = warning
        return c
    }
}

/// Stops a camera that a phone was steering when the phone's repeats stop arriving
/// (it lost signal, locked, or the finger left the button without a stop getting through).
public struct NudgeWatch: Sendable {
    public static let timeout = 0.8
    private var lastAt: [UUID: Double] = [:]

    public init() {}

    /// Notes a steer; a stop (all zero) forgets the camera.
    public mutating func steer(_ camera: UUID, pan: Double, tilt: Double, zoom: Double, now: Double) {
        if pan == 0 && tilt == 0 && zoom == 0 { lastAt.removeValue(forKey: camera) } else { lastAt[camera] = now }
    }

    /// Cameras whose steering went quiet; they're forgotten once returned.
    public mutating func expired(now: Double) -> [UUID] {
        let gone = lastAt.filter { now - $0.value > Self.timeout }.map(\.key)
        for id in gone { lastAt.removeValue(forKey: id) }
        return gone.sorted { $0.uuidString < $1.uuidString }
    }

    public var steering: Set<UUID> { Set(lastAt.keys) }
}
