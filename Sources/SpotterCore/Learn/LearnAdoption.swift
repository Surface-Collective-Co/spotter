import CoreGraphics
import Foundation

/// Learn mode's settings.
public struct LearnConfig: Codable, Equatable, Hashable, Sendable {
    /// Learn any time a camera is run by hand, not only with the Learn switch on.
    public var quietLearning: Bool
    /// Change framing and timing by itself from what it learned (each change can be undone).
    public var adoptChanges: Bool

    public init(quietLearning: Bool = false, adoptChanges: Bool = true) {
        self.quietLearning = quietLearning; self.adoptChanges = adoptChanges
    }

    enum CodingKeys: String, CodingKey { case quietLearning, adoptChanges }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        quietLearning = (try? c.decodeIfPresent(Bool.self, forKey: .quietLearning)) ?? false
        adoptChanges = (try? c.decodeIfPresent(Bool.self, forKey: .adoptChanges)) ?? true
    }
}

/// What came out of one session, saved next to it.
public struct LearnOutcome: Codable, Equatable, Sendable {
    public var result: LearnResult
    public var report: LearnReport
    public var changes: [LearnedChange]
    /// Names for shot styles (style id → name), from Claude when it could look.
    public var names: [String: String]
    /// What each style shows (style id → kind of place), from Claude.
    public var places: [String: PlaceKind]

    public init(result: LearnResult, report: LearnReport, changes: [LearnedChange], names: [String: String] = [:], places: [String: PlaceKind] = [:]) {
        self.result = result; self.report = report; self.changes = changes; self.names = names; self.places = places
    }

    public func name(of style: ShotStyle) -> String { names[style.id] ?? style.name }
}

extension LearnLog {
    public func save(_ outcome: LearnOutcome) {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        try? e.encode(outcome).write(to: folder.appendingPathComponent("outcome.json"), options: .atomic)
    }

    public func outcome() -> LearnOutcome? {
        guard let d = try? Data(contentsOf: folder.appendingPathComponent("outcome.json")) else { return nil }
        return try? JSONDecoder().decode(LearnOutcome.self, from: d)
    }

    public func info() -> LearnSessionInfo? {
        guard let d = try? Data(contentsOf: folder.appendingPathComponent("session.json")) else { return nil }
        return try? JSONDecoder().decode(LearnSessionInfo.self, from: d)
    }
}

/// Turning what was learned into settings changes, and undoing them.
public enum LearnAdoption {
    /// The changes to make: framing for cameras whose job in that moment is already Follow, and
    /// the worship hold time. Camera jobs are never changed here (they're only suggested).
    public static func plan(_ r: LearnResult, settings s: SpotterSettings) -> [LearnedChange] {
        var out: [LearnedChange] = []
        for a in r.framing {
            guard let cam = s.cameras.first(where: { $0.id.uuidString == a.camera }) else { continue }
            guard case .follow(let size) = s.job(for: a.mode, camera: cam) else { continue }
            if a.mode == .invitation && !InvitationPrivacy.allowedInInvitation(a.size) { continue }
            let framing = s.framing(for: a.mode, camera: cam.id)
            guard size != a.size || framing != a.framing else { continue }
            out.append(LearnedChange(what: .followFraming(camera: a.camera, mode: a.mode, beforeSize: size, beforeFraming: framing,
                                                          afterSize: a.size, afterFraming: a.framing)))
        }
        if let hold = r.worshipHold, abs(hold - s.worshipHoldSeconds) >= 2 {
            out.append(LearnedChange(what: .worshipHold(before: s.worshipHoldSeconds, after: hold)))
        }
        return out
    }

    /// Makes a change. Returns false if the setting no longer is what it was before (someone
    /// changed it since), and changes nothing then.
    @discardableResult
    public static func apply(_ c: LearnedChange, to s: inout SpotterSettings) -> Bool {
        switch c.what {
        case let .followFraming(camera, mode, beforeSize, beforeFraming, afterSize, afterFraming):
            return swap(camera: camera, mode: mode, from: (beforeSize, beforeFraming), to: (afterSize, afterFraming), in: &s)
        case let .worshipHold(before, after):
            guard s.worshipHoldSeconds == before else { return false }
            s.worshipHoldSeconds = after
            return true
        }
    }

    /// Puts a change back, only if the setting still is what the change made it.
    @discardableResult
    public static func undo(_ c: LearnedChange, in s: inout SpotterSettings) -> Bool {
        switch c.what {
        case let .followFraming(camera, mode, beforeSize, beforeFraming, afterSize, afterFraming):
            return swap(camera: camera, mode: mode, from: (afterSize, afterFraming), to: (beforeSize, beforeFraming), in: &s)
        case let .worshipHold(before, after):
            guard s.worshipHoldSeconds == after else { return false }
            s.worshipHoldSeconds = before
            return true
        }
    }

    static func swap(camera: String, mode: ServiceMode, from: (ShotSize, FollowFraming), to: (ShotSize, FollowFraming),
                     in s: inout SpotterSettings) -> Bool {
        guard let cam = s.cameras.first(where: { $0.id.uuidString == camera }),
              case .follow(let size) = s.job(for: mode, camera: cam), size == from.0,
              s.framing(for: mode, camera: cam.id) == from.1 else { return false }
        s.setJob(.follow(to.0), mode: mode, camera: cam.id)
        s.setFraming(to.1, mode: mode, camera: cam.id)
        return true
    }
}

extension LearnAnalyzer {
    /// Reads every picture in a session (slow: run it off the main thread). Uses each camera's
    /// stage area and where it pointed when the picture was taken.
    public static func readPictures(_ rec: LearnRecording, log: LearnLog, detector: PersonDetector = PersonDetector(poseEvery: 1)) -> [String: ShotReading] {
        var out: [String: ShotReading] = [:]
        let byCamera = Dictionary(grouping: rec.samples, by: \.camera)
        for cam in rec.info.cameras {
            let samples = byCamera[cam.key] ?? []
            for t in rec.pictures[cam.key] ?? [] {
                guard let jpeg = log.picture(camera: cam.key, at: t) else { continue }
                let at = samples.min { abs($0.t - t) < abs($1.t - t) }?.position
                if let r = ShotReader.read(jpeg: jpeg, detector: detector, stage: cam.stageZone, cameraAt: at, lens: cam.lensOrGuess) {
                    out[key(cam.key, t)] = r
                }
            }
        }
        return out
    }
}
