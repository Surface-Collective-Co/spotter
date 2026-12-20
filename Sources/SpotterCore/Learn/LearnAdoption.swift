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
    /// The changes to make from this session (and optionally cumulative memory): framing for
    /// cameras set to Follow, worship hold time, stage bounds, default return shot, operating
    /// bounds, motion speeds, and switcher preferences. Camera jobs are never changed here.
    public static func plan(_ r: LearnResult, memory: LearnedMemory? = nil, settings s: SpotterSettings) -> [LearnedChange] {
        var out: [LearnedChange] = []

        // 1. Follow framing per camera + mode (single-session or cumulative).
        for cam in s.cameras {
            let key = cam.id.uuidString
            for mode in ServiceMode.allCases where mode != .manual {
                guard case .follow(let size) = s.job(for: mode, camera: cam) else { continue }
                let advice = r.framing.first(where: { $0.camera == key && $0.mode == mode })
                    ?? memory?.framingAdvice(for: key, mode: mode)
                guard let a = advice else { continue }
                if mode == .invitation && !InvitationPrivacy.allowedInInvitation(a.size) { continue }
                let framing = s.framing(for: mode, camera: cam.id)
                guard size != a.size || framing != a.framing else { continue }
                out.append(LearnedChange(what: .followFraming(camera: key, mode: mode, beforeSize: size, beforeFraming: framing,
                                                              afterSize: a.size, afterFraming: a.framing)))
            }
        }

        // 2. Worship hold timing.
        if let hold = r.worshipHold ?? memory?.worshipHoldSeconds(), abs(hold - s.worshipHoldSeconds) >= 2 {
            out.append(LearnedChange(what: .worshipHold(before: s.worshipHoldSeconds, after: hold)))
        }

        // 3. Per-camera spatial bounds, stage zone, default home shot, and motion tuning.
        for cam in s.cameras where cam.turns {
            let key = cam.id.uuidString
            let b = memory?.bounds(for: key) ?? r.bounds[key]

            if cam.stageZone == nil, let stage = b?.inferredStage {
                var z = StageZone()
                z.pinned = stage
                out.append(LearnedChange(what: .stageZone(camera: key, before: nil, after: z)))
            }

            if cam.idleShotID == nil, let def = memory?.defaultPosition(for: key) ?? r.defaults.first(where: { $0.camera == key && $0.mode == nil }),
               def.confidence >= 0.45 && (def.visits >= 2 || def.postMoveLandings >= 2) {
                let notCrowd = def.reading.map { $0.people < 5 } ?? true
                if notCrowd {
                    let existing = cam.shots.first { RoomLearner.isSaved($0.position, among: [def.position]) }
                    if let existing {
                        out.append(LearnedChange(what: .idleShot(camera: key, shotID: existing.id, shotName: existing.name,
                                                                 createdShot: nil, before: nil, after: existing.id)))
                    } else {
                        let baseName = def.reading.map { "Default home (\($0.size.shortName))" } ?? "Default home"
                        let name = uniqueShotName(baseName, among: cam.shots.map(\.name))
                        let shot = SavedShot(name: name, position: def.position)
                        out.append(LearnedChange(what: .idleShot(camera: key, shotID: shot.id, shotName: name,
                                                                 createdShot: shot, before: nil, after: shot.id)))
                    }
                }
            }

            if let b, b.sampleCount >= 40,
               (b.workingPanMax - b.workingPanMin >= 160 || b.workingZoomMax - b.workingZoomMin >= 200) {
                let padPT = 160
                let padZoom = 250
                let nextBounds = CameraBoundsConfig(
                    panMin: max(-Visca.panLimit, min(b.panMin, b.workingPanMin - padPT)),
                    panMax: min(Visca.panLimit, max(b.panMax, b.workingPanMax + padPT)),
                    tiltMin: max(Visca.tiltMin, min(b.tiltMin, b.workingTiltMin - padPT)),
                    tiltMax: min(Visca.tiltMax, max(b.tiltMax, b.workingTiltMax + padPT)),
                    zoomMin: max(0, min(b.zoomMin, b.workingZoomMin - padZoom)),
                    zoomMax: min(Visca.zoomMax, max(b.zoomMax, b.workingZoomMax + padZoom)))
                if boundsChangedSignificantly(cam.operatingBounds, nextBounds) {
                    out.append(LearnedChange(what: .operatingBounds(camera: key, before: cam.operatingBounds, after: nextBounds)))
                }
            }

            let mp = memory?.motionProfile(for: key) ?? r.motionProfiles[key]
            let hotspots = memory?.hotspots(for: key) ?? r.actionHotspots.filter { $0.camera == key }
            if let mp, (mp.onAir?.count ?? 0) + (mp.offAir?.count ?? 0) >= 3,
               let nextMotion = buildMotionConfig(mp: mp, hotspots: hotspots, existing: cam.learnedMotion) {
                if motionChangedSignificantly(cam.learnedMotion, nextMotion) {
                    out.append(LearnedChange(what: .motionTuning(camera: key, before: cam.learnedMotion, after: nextMotion)))
                }
            }
        }

        // 4. Switcher / AutoDirector preferences.
        if let dir = memory?.directorInsight() ?? r.directorInsight, dir.totalCuts >= 6,
           let nextDir = buildDirectorConfig(dir: dir, cameras: s.cameras) {
            if directorChangedSignificantly(s.directorPreferences, nextDir) {
                out.append(LearnedChange(what: .directorPreferences(before: s.directorPreferences, after: nextDir)))
            }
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
        case let .stageZone(camera, before, after):
            guard let i = s.cameras.firstIndex(where: { $0.id.uuidString == camera }),
                  s.cameras[i].stageZone == before else { return false }
            s.cameras[i].stageZone = after
            return true
        case let .idleShot(camera, _, _, createdShot, before, after):
            guard let i = s.cameras.firstIndex(where: { $0.id.uuidString == camera }),
                  s.cameras[i].idleShotID == before else { return false }
            if let createdShot, !s.cameras[i].shots.contains(where: { $0.id == createdShot.id }) {
                s.cameras[i].shots.append(createdShot)
            }
            s.cameras[i].idleShotID = after
            return true
        case let .operatingBounds(camera, before, after):
            guard let i = s.cameras.firstIndex(where: { $0.id.uuidString == camera }),
                  s.cameras[i].operatingBounds == before else { return false }
            s.cameras[i].operatingBounds = after
            return true
        case let .motionTuning(camera, before, after):
            guard let i = s.cameras.firstIndex(where: { $0.id.uuidString == camera }),
                  s.cameras[i].learnedMotion == before else { return false }
            s.cameras[i].learnedMotion = after
            return true
        case let .directorPreferences(before, after):
            guard s.directorPreferences == before else { return false }
            s.directorPreferences = after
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
        case let .stageZone(camera, before, after):
            guard let i = s.cameras.firstIndex(where: { $0.id.uuidString == camera }),
                  s.cameras[i].stageZone == after else { return false }
            s.cameras[i].stageZone = before
            return true
        case let .idleShot(camera, _, _, createdShot, before, after):
            guard let i = s.cameras.firstIndex(where: { $0.id.uuidString == camera }),
                  s.cameras[i].idleShotID == after else { return false }
            s.cameras[i].idleShotID = before
            if let createdShot { s.cameras[i].shots.removeAll { $0.id == createdShot.id } }
            return true
        case let .operatingBounds(camera, before, after):
            guard let i = s.cameras.firstIndex(where: { $0.id.uuidString == camera }),
                  s.cameras[i].operatingBounds == after else { return false }
            s.cameras[i].operatingBounds = before
            return true
        case let .motionTuning(camera, before, after):
            guard let i = s.cameras.firstIndex(where: { $0.id.uuidString == camera }),
                  s.cameras[i].learnedMotion == after else { return false }
            s.cameras[i].learnedMotion = before
            return true
        case let .directorPreferences(before, after):
            guard s.directorPreferences == after else { return false }
            s.directorPreferences = before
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

    // MARK: - Helpers

    private static func uniqueShotName(_ name: String, among existing: [String]) -> String {
        guard existing.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return name }
        var n = 2
        while existing.contains(where: { $0.caseInsensitiveCompare("\(name) \(n)") == .orderedSame }) { n += 1 }
        return "\(name) \(n)"
    }

    private static func boundsChangedSignificantly(_ old: CameraBoundsConfig?, _ new: CameraBoundsConfig) -> Bool {
        guard let old else { return true }
        return abs(old.panMin - new.panMin) > 160 || abs(old.panMax - new.panMax) > 160
            || abs(old.tiltMin - new.tiltMin) > 160 || abs(old.tiltMax - new.tiltMax) > 160
            || abs(old.zoomMin - new.zoomMin) > 300 || abs(old.zoomMax - new.zoomMax) > 300
    }

    private static func buildMotionConfig(mp: CameraMotionProfile, hotspots: [ActionHotspot],
                                          existing: LearnedMotionConfig?) -> LearnedMotionConfig? {
        let onSpeed = mp.onAir.map { max(0.18, min(0.48, $0.medianWidthsPerSecond * 1.15)) }
            ?? existing?.onAirMaxSpeed ?? FramingStyle.onAir.maxSpeed
        let onEase = mp.onAir?.meanEaseScore ?? 0.7
        let onSmooth = max(1.4, min(4.0, 1.6 + 2.2 * (1 - onEase)))
        let onAccel = max(0.45, min(1.3, 0.55 + 0.65 * (1 - onEase)))
        let onZoom = mp.onAir.map { max(0.06, min(0.22, $0.medianZoomRate * 0.9)) }
            ?? existing?.onAirZoomSpeed ?? FramingStyle.onAir.zoomSpeed

        let offSpeed = mp.offAir.map { max(0.35, min(0.90, $0.medianWidthsPerSecond * 1.15)) }
            ?? existing?.relaxedMaxSpeed ?? FramingStyle.relaxed.maxSpeed
        let offEase = mp.offAir?.meanEaseScore ?? 0.65
        let offSmooth = max(2.5, min(7.5, 3.0 + 3.5 * (1 - offEase)))
        let offAccel = max(0.9, min(2.3, 1.1 + 1.0 * (1 - offEase)))
        let glide = mp.offAir.map { max(0.20, min(0.70, $0.medianWidthsPerSecond * 0.8)) }
            ?? existing?.glideSpeed ?? 0.3

        let baseSpeed = max(0.05, mp.onAir?.medianWidthsPerSecond ?? mp.offAir?.medianWidthsPerSecond ?? 0.25)
        let zones: [LearnedSpeedZone] = mp.atPoints.compactMap { pt in
            guard pt.moveCount >= 2 else { return nil }
            let ptSpeed = pt.onAirWidthsPerSecond ?? pt.medianWidthsPerSecond
            let ratio = ptSpeed / baseSpeed
            guard abs(ratio - 1.0) >= 0.12 else { return nil }
            return LearnedSpeedZone(pan: pt.pan, radius: 1280, speedScale: max(0.60, min(1.30, ratio)))
        }
        var modeScales: [String: Double] = [:]
        let overallBase = max(0.05, mp.offAir?.medianWidthsPerSecond ?? mp.onAir?.medianWidthsPerSecond ?? 0.25)
        for (m, st) in mp.byMode where st.count >= 2 {
            let ratio = st.medianWidthsPerSecond / overallBase
            if abs(ratio - 1.0) >= 0.12 {
                modeScales[m.rawValue] = max(0.65, min(1.30, ratio))
            }
        }
        let topSpot = hotspots.first
        return LearnedMotionConfig(
            onAirMaxSpeed: onSpeed, onAirAcceleration: onAccel, onAirSmoothness: onSmooth, onAirZoomSpeed: onZoom,
            relaxedMaxSpeed: offSpeed, relaxedAcceleration: offAccel, relaxedSmoothness: offSmooth, glideSpeed: glide,
            panStart: mp.observedPanStart ?? existing?.panStart,
            speedZones: zones,
            modeSpeedScales: modeScales,
            actionPan: topSpot?.pan ?? existing?.actionPan,
            actionTilt: topSpot?.tilt ?? existing?.actionTilt,
            actionZoom: topSpot?.typicalZoom ?? existing?.actionZoom)
    }

    private static func motionChangedSignificantly(_ old: LearnedMotionConfig?, _ new: LearnedMotionConfig) -> Bool {
        guard let old else { return true }
        return abs(old.onAirMaxSpeed - new.onAirMaxSpeed) > 0.04
            || abs(old.relaxedMaxSpeed - new.relaxedMaxSpeed) > 0.05
            || abs(old.glideSpeed - new.glideSpeed) > 0.04
            || old.speedZones != new.speedZones
            || old.modeSpeedScales != new.modeSpeedScales
            || old.actionPan != new.actionPan
    }

    private static func buildDirectorConfig(dir: DirectorInsight, cameras: [CameraConfig]) -> LearnedDirectorConfig? {
        let validKeys = Set(cameras.map { $0.id.uuidString })
        let prefs = dir.cameraPreference[.worship] ?? dir.cameraPreference.values.first ?? [:]
        var weights: [String: Double] = [:]
        for (k, share) in prefs where validKeys.contains(k) {
            weights[k] = min(12.0, max(0.0, share * 12.0))
        }
        var trans: [String: [String: Double]] = [:]
        for (from, tos) in dir.transitions where validKeys.contains(from) {
            let total = tos.values.reduce(0, +)
            guard total > 0 else { continue }
            var row: [String: Double] = [:]
            for (to, count) in tos where validKeys.contains(to) && count >= 2 {
                row[to] = min(8.0, Double(count) / Double(total) * 8.0)
            }
            if !row.isEmpty { trans[from] = row }
        }
        var modeHolds: [String: Int] = [:]
        for (m, secs) in dir.holdByMode where m != .worship {
            modeHolds[m.rawValue] = secs
        }
        guard !weights.isEmpty || !trans.isEmpty || !modeHolds.isEmpty else { return nil }
        return LearnedDirectorConfig(cameraWeights: weights, transitionWeights: trans, modeHoldSeconds: modeHolds)
    }

    private static func directorChangedSignificantly(_ old: LearnedDirectorConfig?, _ new: LearnedDirectorConfig) -> Bool {
        guard let old else { return true }
        if old.modeHoldSeconds != new.modeHoldSeconds { return true }
        for (k, v) in new.cameraWeights where abs((old.cameraWeights[k] ?? 0) - v) > 1.5 { return true }
        return old.cameraWeights.keys != new.cameraWeights.keys || old.transitionWeights.keys != new.transitionWeights.keys
    }
}

extension LearnAnalyzer {
    /// Reads every picture in a session (slow: run it off the main thread). Returns both shot
    /// framings and individual people detected in each picture.
    public static func readSession(_ rec: LearnRecording, log: LearnLog,
                                   detector: PersonDetector = PersonDetector(poseEvery: 1))
        -> (readings: [String: ShotReading], people: [String: [LearnPerson]]) {
        var readings: [String: ShotReading] = [:]
        var people: [String: [LearnPerson]] = [:]
        let byCamera = Dictionary(grouping: rec.samples, by: \.camera)
        for cam in rec.info.cameras {
            let samples = byCamera[cam.key] ?? []
            for t in rec.pictures[cam.key] ?? [] {
                guard let jpeg = log.picture(camera: cam.key, at: t) else { continue }
                let at = samples.min { abs($0.t - t) < abs($1.t - t) }?.position
                if let info = ShotReader.inspect(jpeg: jpeg, detector: detector, stage: cam.stageZone, cameraAt: at, lens: cam.lensOrGuess) {
                    let k = key(cam.key, t)
                    readings[k] = info.reading
                    if !info.people.isEmpty { people[k] = info.people }
                }
            }
        }
        return (readings, people)
    }

    /// Reads every picture in a session (slow: run it off the main thread). Uses each camera's
    /// stage area and where it pointed when the picture was taken.
    public static func readPictures(_ rec: LearnRecording, log: LearnLog, detector: PersonDetector = PersonDetector(poseEvery: 1)) -> [String: ShotReading] {
        readSession(rec, log: log, detector: detector).readings
    }
}
