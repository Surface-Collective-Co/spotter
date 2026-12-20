import Foundation

/// A stretch where an operator moved a camera.
public struct CameraMove: Codable, Equatable, Sendable {
    public var camera: String
    public var start: Double
    public var end: Double
    public var from: PTZPosition
    public var to: PTZPosition
    /// Fastest turn, in picture widths a second (how fast the picture slides past).
    public var peakWidthsPerSecond: Double
    public var peakDegreesPerSecond: Double
    /// Fastest zoom, as the share of the picture gained or lost each second.
    public var peakZoomRate: Double
    /// Whether it started and finished gently.
    public var eased: Bool
    public var onAir: Bool?
    public var mode: ServiceMode?
    /// Typical cruising speed across the move, in picture widths a second.
    public var medianWidthsPerSecond: Double
    /// Speed in the opening quarter of the move (how softly it starts).
    public var entryWidthsPerSecond: Double
    /// Speed in the closing quarter of the move (how softly it settles).
    public var exitWidthsPerSecond: Double
    /// Smoothness score 0...1 (1 = very soft start and stop relative to cruising/peak speed).
    public var easeScore: Double
    /// Total distance travelled across the picture, in picture widths.
    public var distanceWidths: Double
    /// Signed change in zoom units.
    public var zoomDelta: Int
    public var seconds: Double { end - start }

    public init(camera: String, start: Double, end: Double, from: PTZPosition, to: PTZPosition,
                peakWidthsPerSecond: Double, peakDegreesPerSecond: Double, peakZoomRate: Double,
                eased: Bool, onAir: Bool? = nil, mode: ServiceMode? = nil,
                medianWidthsPerSecond: Double = 0, entryWidthsPerSecond: Double = 0, exitWidthsPerSecond: Double = 0,
                easeScore: Double = 1, distanceWidths: Double = 0, zoomDelta: Int = 0) {
        self.camera = camera; self.start = start; self.end = end; self.from = from; self.to = to
        self.peakWidthsPerSecond = peakWidthsPerSecond; self.peakDegreesPerSecond = peakDegreesPerSecond
        self.peakZoomRate = peakZoomRate; self.eased = eased; self.onAir = onAir; self.mode = mode
        self.medianWidthsPerSecond = medianWidthsPerSecond; self.entryWidthsPerSecond = entryWidthsPerSecond
        self.exitWidthsPerSecond = exitWidthsPerSecond; self.easeScore = easeScore
        self.distanceWidths = distanceWidths; self.zoomDelta = zoomDelta
    }

    enum CodingKeys: String, CodingKey {
        case camera, start, end, from, to, peakWidthsPerSecond, peakDegreesPerSecond, peakZoomRate, eased, onAir, mode
        case medianWidthsPerSecond, entryWidthsPerSecond, exitWidthsPerSecond, easeScore, distanceWidths, zoomDelta
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let from = try c.decode(PTZPosition.self, forKey: .from)
        let to = try c.decode(PTZPosition.self, forKey: .to)
        let peak = try c.decode(Double.self, forKey: .peakWidthsPerSecond)
        let eased = try c.decode(Bool.self, forKey: .eased)
        self.init(
            camera: try c.decode(String.self, forKey: .camera),
            start: try c.decode(Double.self, forKey: .start),
            end: try c.decode(Double.self, forKey: .end),
            from: from, to: to,
            peakWidthsPerSecond: peak,
            peakDegreesPerSecond: try c.decode(Double.self, forKey: .peakDegreesPerSecond),
            peakZoomRate: try c.decode(Double.self, forKey: .peakZoomRate),
            eased: eased,
            onAir: try c.decodeIfPresent(Bool.self, forKey: .onAir),
            mode: try c.decodeIfPresent(ServiceMode.self, forKey: .mode),
            medianWidthsPerSecond: (try? c.decodeIfPresent(Double.self, forKey: .medianWidthsPerSecond)) ?? peak * 0.7,
            entryWidthsPerSecond: (try? c.decodeIfPresent(Double.self, forKey: .entryWidthsPerSecond)) ?? peak * 0.5,
            exitWidthsPerSecond: (try? c.decodeIfPresent(Double.self, forKey: .exitWidthsPerSecond)) ?? peak * 0.5,
            easeScore: (try? c.decodeIfPresent(Double.self, forKey: .easeScore)) ?? (eased ? 0.85 : 0.35),
            distanceWidths: (try? c.decodeIfPresent(Double.self, forKey: .distanceWidths)) ?? 0,
            zoomDelta: (try? c.decodeIfPresent(Int.self, forKey: .zoomDelta)) ?? (to.zoom - from.zoom))
    }
}

/// A stretch where a camera stayed on one framing.
public struct CameraHold: Codable, Equatable, Sendable {
    public var camera: String
    public var start: Double
    public var end: Double
    public var position: PTZPosition
    /// Mostly on the screen (nil when nothing could tell).
    public var onAir: Bool?
    public var liveSeconds: Double
    public var mode: ServiceMode?
    /// What the pictures taken during it show (the commonest size, nearest the middle).
    public var reading: ShotReading?
    public var pictureTime: Double?
    public var seconds: Double { end - start }
}

/// One choice the operators made, judged.
public struct LearnFinding: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case goodShot, goodMove, goodCut
        case fastMove, abruptMove, unsettledCut, shortShot, longShot, headCut, emptyHeadroom, jointCut, lostPerson, congregation
    }
    public var t: Double
    public var camera: String
    public var mode: ServiceMode?
    public var kind: Kind
    public var weak: Bool
    /// Needs attention before next service (the congregation on screen in the invitation).
    public var serious: Bool
    /// What happened, and what would be better (empty for good choices).
    public var what: String
    public var better: String
}

/// A framing an operator kept coming back to, averaged over every time they used it.
public struct ShotStyle: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var camera: String
    public var name: String
    public var position: PTZPosition
    public var reading: ShotReading
    public var moments: [ServiceMode]
    public var count: Int
    public var seconds: Double
    public var liveSeconds: Double
    /// The picture taken nearest this average framing.
    public var pictureTime: Double?
}

/// A camera move an operator repeated, averaged.
public struct MoveStyle: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var camera: String
    public var name: String
    public var from: PTZPosition
    public var to: PTZPosition
    public var seconds: Double
    public var count: Int
    public var moments: [ServiceMode]
}

/// The framing the operators used most on one camera in one moment, worth adopting.
public struct FramingAdvice: Codable, Equatable, Sendable {
    public var camera: String
    public var mode: ServiceMode
    public var size: ShotSize
    public var framing: FollowFraming
    public var seconds: Double
    public var count: Int
}

/// A job that seems to fit what the operators did (suggested only, never applied by itself).
public struct JobSuggestion: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case holdStyle, follow }
    public var camera: String
    public var mode: ServiceMode
    public var kind: Kind
    public var size: ShotSize?
    public var styleID: String?
    public var reason: String
}

/// Per camera and moment: how it was used.
public struct LearnUsage: Codable, Equatable, Sendable {
    public var camera: String
    public var mode: ServiceMode?
    public var seconds: Double
    public var liveSeconds: Double
    public var timesTaken: Int
    public var moves: Int
}

/// Everything learned from one session.
public struct LearnResult: Codable, Equatable, Sendable {
    public var info: LearnSessionInfo
    public var knowsOnAir: Bool
    public var start: Double
    public var end: Double
    public var findings: [LearnFinding]
    public var styles: [ShotStyle]
    public var moveStyles: [MoveStyle]
    public var framing: [FramingAdvice]
    public var worshipHold: Int?
    public var jobs: [JobSuggestion]
    public var usage: [LearnUsage]
    public var holds: [CameraHold]
    public var moves: [CameraMove]
    /// Where in the room the action tends to take place, per camera.
    public var actionHotspots: [ActionHotspot]
    /// Observed operating bounds & inferred stage area, keyed by camera key.
    public var bounds: [String: CameraBounds]
    /// Where each camera defaults back to (home base / off-air parking).
    public var defaults: [DefaultPosition]
    /// Speed and easing profiles per camera, including speeds at different points in the room.
    public var motionProfiles: [String: CameraMotionProfile]
    /// Switcher cadence, camera preferences, and transitions.
    public var directorInsight: DirectorInsight?

    public init(info: LearnSessionInfo, knowsOnAir: Bool, start: Double, end: Double, findings: [LearnFinding],
                styles: [ShotStyle], moveStyles: [MoveStyle], framing: [FramingAdvice], worshipHold: Int?,
                jobs: [JobSuggestion], usage: [LearnUsage], holds: [CameraHold], moves: [CameraMove],
                actionHotspots: [ActionHotspot] = [], bounds: [String: CameraBounds] = [:],
                defaults: [DefaultPosition] = [], motionProfiles: [String: CameraMotionProfile] = [:],
                directorInsight: DirectorInsight? = nil) {
        self.info = info; self.knowsOnAir = knowsOnAir; self.start = start; self.end = end
        self.findings = findings; self.styles = styles; self.moveStyles = moveStyles; self.framing = framing
        self.worshipHold = worshipHold; self.jobs = jobs; self.usage = usage; self.holds = holds; self.moves = moves
        self.actionHotspots = actionHotspots; self.bounds = bounds; self.defaults = defaults
        self.motionProfiles = motionProfiles; self.directorInsight = directorInsight
    }

    enum CodingKeys: String, CodingKey {
        case info, knowsOnAir, start, end, findings, styles, moveStyles, framing, worshipHold, jobs, usage, holds, moves
        case actionHotspots, bounds, defaults, motionProfiles, directorInsight
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            info: try c.decode(LearnSessionInfo.self, forKey: .info),
            knowsOnAir: try c.decode(Bool.self, forKey: .knowsOnAir),
            start: try c.decode(Double.self, forKey: .start),
            end: try c.decode(Double.self, forKey: .end),
            findings: try c.decode([LearnFinding].self, forKey: .findings),
            styles: try c.decode([ShotStyle].self, forKey: .styles),
            moveStyles: try c.decode([MoveStyle].self, forKey: .moveStyles),
            framing: try c.decode([FramingAdvice].self, forKey: .framing),
            worshipHold: try c.decodeIfPresent(Int.self, forKey: .worshipHold),
            jobs: try c.decode([JobSuggestion].self, forKey: .jobs),
            usage: try c.decode([LearnUsage].self, forKey: .usage),
            holds: try c.decode([CameraHold].self, forKey: .holds),
            moves: try c.decode([CameraMove].self, forKey: .moves),
            actionHotspots: (try? c.decodeIfPresent([ActionHotspot].self, forKey: .actionHotspots)) ?? [],
            bounds: (try? c.decodeIfPresent([String: CameraBounds].self, forKey: .bounds)) ?? [:],
            defaults: (try? c.decodeIfPresent([DefaultPosition].self, forKey: .defaults)) ?? [],
            motionProfiles: (try? c.decodeIfPresent([String: CameraMotionProfile].self, forKey: .motionProfiles)) ?? [:],
            directorInsight: try? c.decodeIfPresent(DirectorInsight.self, forKey: .directorInsight))
    }

    public func cameraName(_ key: String) -> String { info.cameras.first { $0.key == key }?.name ?? key }
}

/// Turns a recording into holds, moves, judged choices, shot styles and advice. Pure: the
/// pictures are read beforehand (`ShotReader`) and passed in.
public enum LearnAnalyzer {
    public struct Rules: Sendable {
        /// On air, turning faster than this many picture widths a second is too fast to watch.
        public var fastWidths = 0.5
        /// On air, zooming faster than this share of the picture a second is too fast.
        public var fastZoom = 0.45
        /// Taken live while still moving this long after the cut.
        public var settleSeconds = 0.5
        /// In worship, shots live for less than this are jumpy.
        public var shortShot = 3.0
        /// A shot live for more than this many times the worship hold, unchanged, is worth noting.
        public var longShotFactor = 3.0
        /// Headroom more than this many times the size's preset is empty space.
        public var emptyHeadroomFactor = 2.5
        /// Live with nobody in the picture this long, when it was framing a person.
        public var lostSeconds = 5.0
        /// Pictures with at least this many people, live in the invitation, may show the congregation.
        public var crowd = 5
        /// Holds shorter than this aren't judged or learned.
        public var minHold = 4.0
        /// What adopting a framing needs: this many good shots and this much time.
        public var adoptCount = 3
        public var adoptSeconds = 120.0
        public init() {}
    }

    public static func analyze(_ rec: LearnRecording, readings: [String: ShotReading],
                               peopleReadings: [String: [LearnPerson]] = [:],
                               rules: Rules = Rules()) -> LearnResult {
        let knows = rec.knowsOnAir
        var holds: [CameraHold] = []
        var moves: [CameraMove] = []
        var findings: [LearnFinding] = []
        var usage: [LearnUsage] = []
        var actionHotspots: [ActionHotspot] = []
        var bounds: [String: CameraBounds] = [:]
        var defaults: [DefaultPosition] = []
        var motionProfiles: [String: CameraMotionProfile] = [:]
        let byCamera = Dictionary(grouping: rec.samples, by: \.camera)
        let cuts = cutTimes(rec)

        for cam in rec.info.cameras where byCamera[cam.key] != nil {
            let samples = byCamera[cam.key]!.sorted { $0.t < $1.t }
            let lens = cam.lensOrGuess
            let camMoves = findMoves(samples, camera: cam.key, lens: lens, rec: rec)
            var camHolds = findHolds(samples, camera: cam.key, rec: rec, minHold: rules.minHold)
            let times = rec.pictures[cam.key] ?? []
            for i in camHolds.indices {
                let inside = times.filter { $0 >= camHolds[i].start - 0.5 && $0 <= camHolds[i].end + 0.5 }
                let rs = inside.compactMap { t in readings[key(cam.key, t)].map { (t, $0) } }
                guard !rs.isEmpty else { continue }
                let sizes = Dictionary(grouping: rs, by: { $0.1.size })
                let common = sizes.max { a, b in a.value.count < b.value.count || (a.value.count == b.value.count && a.key.rawValue < b.key.rawValue) }!.value
                let mid = camHolds[i].start + camHolds[i].seconds / 2
                let pick = common.min { abs($0.0 - mid) < abs($1.0 - mid) }!
                camHolds[i].reading = pick.1
                camHolds[i].pictureTime = pick.0
            }
            let camMoveFindings = judgeMoves(camMoves, rules: rules)
            let camHoldFindings = judgeHolds(camHolds, camera: cam, readings: readings, pictureTimes: times, rec: rec, rules: rules)
            let camCutFindings = judgeCuts(cuts[cam.key] ?? [], camera: cam.key, moves: camMoves, samples: samples, rec: rec, rules: rules)
            let camFindings = camMoveFindings + camHoldFindings + camCutFindings

            holds += camHolds
            moves += camMoves
            findings += camFindings

            // Usage per moment.
            let modes = Set(samples.map { rec.mode(at: $0.t, camera: cam.key) })
            for m in modes {
                let ss = samples.filter { rec.mode(at: $0.t, camera: cam.key) == m }
                var secs = 0.0, live = 0.0
                for (a, b) in zip(ss, ss.dropFirst()) where b.t - a.t <= 2 {
                    secs += b.t - a.t
                    if a.onAir == true { live += b.t - a.t }
                }
                usage.append(LearnUsage(camera: cam.key, mode: m, seconds: secs, liveSeconds: live,
                                        timesTaken: (cuts[cam.key] ?? []).filter { rec.mode(at: $0) == m }.count,
                                        moves: camMoves.filter { $0.mode == m }.count))
            }

            // Deep spatial, bounds, defaults, and speed-at-point profiling.
            let sightings = LearnInsights.stageSightings(
                for: cam, samples: samples, readings: readings, peopleReadings: peopleReadings,
                pictureTimes: times, findings: camFindings, rec: rec)
            actionHotspots += LearnInsights.actionHotspots(
                for: cam, samples: samples, holds: camHolds, sightings: sightings, rec: rec)
            if let b = LearnInsights.bounds(
                for: cam, samples: samples, sightings: sightings, findings: camFindings, rec: rec) {
                bounds[cam.key] = b
            }
            defaults += LearnInsights.defaultPositions(
                for: cam, samples: samples, moves: camMoves, readings: readings,
                pictureTimes: times, findings: camFindings, rec: rec)
            let camGoodMoves = camMoves.filter { m in
                (m.onAir != false && m.peakWidthsPerSecond <= rules.fastWidths && m.peakZoomRate <= rules.fastZoom && m.eased && m.seconds >= 1.0)
                    || (m.onAir == false && m.peakWidthsPerSecond <= 2.5 && m.seconds >= 0.5)
            }
            if let mp = LearnInsights.motionProfile(
                for: cam, goodMoves: camGoodMoves, allMoves: camMoves, samples: samples, rules: rules) {
                motionProfiles[cam.key] = mp
            }
        }

        // A shot is learned from unless its own framing was weak (a rushed move into or out of it
        // is the move's fault, not the shot's).
        let framingKinds: Set<LearnFinding.Kind> = [.headCut, .emptyHeadroom, .jointCut, .lostPerson, .congregation]
        let goodHolds = holds.filter { h in
            h.reading != nil && h.seconds >= rules.minHold && h.onAir != false
                && !findings.contains { $0.weak && framingKinds.contains($0.kind) && $0.camera == h.camera && $0.t >= h.start && $0.t <= h.end }
        }
        let styles = shotStyles(goodHolds, rec: rec)
        let goodMoves = moves.filter { m in
            m.onAir != false && m.peakWidthsPerSecond <= rules.fastWidths && m.peakZoomRate <= rules.fastZoom && m.eased && m.seconds >= 1.5
        }
        let directorInsight = LearnInsights.directorInsight(rec: rec, cuts: cuts, findings: findings, usage: usage)
        return LearnResult(
            info: rec.info, knowsOnAir: knows,
            start: rec.samples.first?.t ?? 0, end: rec.samples.last?.t ?? 0,
            findings: findings.sorted { ($0.serious ? 0 : 1, $0.t) < ($1.serious ? 0 : 1, $1.t) },
            styles: styles, moveStyles: moveStyles(goodMoves, styles: styles, rec: rec),
            framing: framingAdvice(goodHolds, knowsOnAir: knows, rules: rules),
            worshipHold: worshipHold(rec, cuts: cuts, findings: findings),
            jobs: jobSuggestions(holds: holds, moves: moves, styles: styles, rec: rec),
            usage: usage.sorted { ($0.camera, $0.mode?.rawValue ?? "") < ($1.camera, $1.mode?.rawValue ?? "") },
            holds: holds, moves: moves,
            actionHotspots: actionHotspots, bounds: bounds, defaults: defaults,
            motionProfiles: motionProfiles, directorInsight: directorInsight)
    }

    public static func key(_ camera: String, _ t: Double) -> String { String(format: "%@@%.2f", camera, t) }

    // MARK: Moves and holds

    static func moving(_ a: LearnSample, _ b: LearnSample) -> Bool {
        abs(b.pan - a.pan) > 3 || abs(b.tilt - a.tilt) > 3 || abs(b.zoom - a.zoom) > 8
    }

    static func findMoves(_ samples: [LearnSample], camera: String, lens: LensCalibration, rec: LearnRecording) -> [CameraMove] {
        var out: [CameraMove] = []
        var steps: [(a: LearnSample, b: LearnSample)] = []
        func finish() {
            defer { steps = [] }
            let moving = steps.filter { Self.moving($0.a, $0.b) }
            guard let first = moving.first, let last = moving.last else { return }
            var speeds: [Double] = [], degs: [Double] = [], zooms: [Double] = []
            var distanceWidths = 0.0
            for (a, b) in moving {
                let dt = b.t - a.t
                let across = lens.panUnitsAcross(zoom: a.zoom), down = lens.tiltUnitsDown(zoom: a.zoom)
                let w = hypot(Double(b.pan - a.pan) / across, Double(b.tilt - a.tilt) / down * 9 / 16)
                distanceWidths += w
                speeds.append(w / dt)
                degs.append(hypot(Double(b.pan - a.pan), Double(b.tilt - a.tilt)) / Visca.unitsPerDegree / dt)
                zooms.append(abs(lens.zoomSlope * Double(b.zoom - a.zoom)) / dt)
            }
            let peak = speeds.max() ?? 0
            let sortedSpeeds = speeds.sorted()
            let medianSpeed = sortedSpeeds[sortedSpeeds.count / 2]
            let edgeCount = max(1, speeds.count / 4)
            let entrySpeed = speeds.prefix(edgeCount).reduce(0, +) / Double(edgeCount)
            let exitSpeed = speeds.suffix(edgeCount).reduce(0, +) / Double(edgeCount)
            // Eased: the first and last steps are gentler than the fastest (or the move is short
            // and slow enough that it doesn't matter).
            let eased = peak < 0.06 || moving.count < 3
                || (speeds.first! <= 0.75 * peak && speeds.last! <= 0.75 * peak)
            let easeScore: Double
            if peak < 0.06 || moving.count < 3 {
                easeScore = 1.0
            } else {
                let edgeRatio = max(entrySpeed, exitSpeed) / max(peak, 1e-6)
                easeScore = max(0, min(1, 1.25 - edgeRatio))
            }
            let live = moving.compactMap(\.a.onAir)
            out.append(CameraMove(camera: camera, start: first.a.t, end: last.b.t, from: first.a.position, to: last.b.position,
                                  peakWidthsPerSecond: peak, peakDegreesPerSecond: degs.max() ?? 0, peakZoomRate: zooms.max() ?? 0,
                                  eased: eased, onAir: live.isEmpty ? nil : live.filter { $0 }.count * 2 >= live.count,
                                  mode: rec.mode(at: first.a.t, camera: camera),
                                  medianWidthsPerSecond: medianSpeed, entryWidthsPerSecond: entrySpeed, exitWidthsPerSecond: exitSpeed,
                                  easeScore: easeScore, distanceWidths: distanceWidths, zoomDelta: last.b.zoom - first.a.zoom))
        }
        var stillSince: Double?
        for (a, b) in zip(samples, samples.dropFirst()) {
            if b.t - a.t > 2 || b.t <= a.t { finish(); stillSince = nil; continue }
            if moving(a, b) {
                steps.append((a, b)); stillSince = nil
            } else if !steps.isEmpty {
                if stillSince == nil { stillSince = a.t }
                if b.t - stillSince! > 0.6 { finish(); stillSince = nil } else { steps.append((a, b)) }
            }
        }
        finish()
        return out
    }

    static func findHolds(_ samples: [LearnSample], camera: String, rec: LearnRecording, minHold: Double) -> [CameraHold] {
        var rules = RoomLearner.Rules()
        rules.minSeconds = minHold
        rules.maxGap = 3
        rules.panTilt = 160
        rules.zoom = 300
        let stays = RoomLearner.stays(samples.map { RoomSample(t: $0.t, position: $0.position) }, rules: rules)
        return stays.map { s in
            let inside = samples.filter { $0.t >= s.start && $0.t <= s.end }
            let known = inside.compactMap(\.onAir)
            var live = 0.0
            for (a, b) in zip(inside, inside.dropFirst()) where a.onAir == true && b.t - a.t <= 2 { live += b.t - a.t }
            return CameraHold(camera: camera, start: s.start, end: s.end, position: s.position,
                              onAir: known.isEmpty ? nil : known.filter { $0 }.count * 2 >= known.count,
                              liveSeconds: live, mode: rec.mode(at: s.middle, camera: camera))
        }
    }

    /// When each camera was taken live: cut events, or the moments its samples turn on air.
    static func cutTimes(_ rec: LearnRecording) -> [String: [Double]] {
        var out: [String: [Double]] = [:]
        let cutEvents = rec.events.filter { $0.kind == .cut }
        if !cutEvents.isEmpty {
            for e in cutEvents { if let c = e.camera { out[c, default: []].append(e.t) } }
            return out
        }
        for (cam, ss) in Dictionary(grouping: rec.samples, by: \.camera) {
            var was = false
            for s in ss.sorted(by: { $0.t < $1.t }) {
                if s.onAir == true && !was { out[cam, default: []].append(s.t) }
                was = s.onAir == true
            }
        }
        return out
    }

    // MARK: Judging

    static func judgeMoves(_ moves: [CameraMove], rules: Rules) -> [LearnFinding] {
        moves.compactMap { m in
            guard m.onAir == true else { return nil }
            if m.peakWidthsPerSecond > rules.fastWidths || m.peakZoomRate > rules.fastZoom {
                return LearnFinding(t: m.start, camera: m.camera, mode: m.mode, kind: .fastMove, weak: true, serious: false,
                                    what: String(format: "moved too fast while live (the picture slid %.1f screen widths a second)", max(m.peakWidthsPerSecond, m.peakZoomRate)),
                                    better: "move slowly while live (under half a screen width a second), or cut away, move, then cut back")
            }
            if !m.eased {
                return LearnFinding(t: m.start, camera: m.camera, mode: m.mode, kind: .abruptMove, weak: true, serious: false,
                                    what: "started or stopped a move suddenly while live",
                                    better: "ease into and out of moves: start slow, speed up, then slow down before stopping")
            }
            return LearnFinding(t: m.start, camera: m.camera, mode: m.mode, kind: .goodMove, weak: false, serious: false, what: "", better: "")
        }
    }

    static func judgeHolds(_ holds: [CameraHold], camera: LearnCamera, readings: [String: ShotReading], pictureTimes: [Double],
                           rec: LearnRecording, rules: Rules) -> [LearnFinding] {
        var out: [LearnFinding] = []
        let unknownNote = rec.knowsOnAir ? "" : " (if it was live)"
        for h in holds where h.onAir != false && h.seconds >= rules.minHold {
            func add(_ kind: LearnFinding.Kind, serious: Bool = false, _ what: String, _ better: String) {
                out.append(LearnFinding(t: h.start, camera: h.camera, mode: h.mode, kind: kind, weak: true, serious: serious,
                                        what: what + unknownNote, better: better))
            }
            // The congregation, live during the invitation.
            if h.mode == .invitation {
                let shown = InvitationPrivacy.concern(mode: .invitation, job: .stayPut, shots: camera.shots, moves: [], position: h.position) != nil
                    || (h.reading.map { $0.people >= rules.crowd } ?? false)
                if shown {
                    add(.congregation, serious: true, "showed the congregation during the invitation",
                        "keep every shot on the stage during the invitation (the pastor, the pianist, the singer)")
                    continue
                }
            }
            guard let r = h.reading else { continue }
            if r.size != .wide, let head = r.headroom {
                if head < -0.01 {
                    add(.headCut, "cut off the top of the person's head", "tilt up or zoom out a little so the whole head is in the picture")
                } else if head > rules.emptyHeadroomFactor * r.size.headroom {
                    add(.emptyHeadroom, "left a lot of empty space above the person's head", "tilt down so their eyes sit about a third of the way down the picture")
                }
            }
            if r.size != .wide, let joint = r.cutAt {
                add(.jointCut, "framed the person with the bottom of the picture at their \(joint)",
                    "cut at mid-thigh (cowboy) or show the feet with a little floor (full)")
            }
            // A person-sized shot that lost its person while live.
            if h.onAir == true, r.hasPerson {
                let empty = pictureTimes.filter { $0 >= h.start && $0 <= h.end }
                    .filter { readings[key(h.camera, $0)]?.hasPerson == false }
                if let a = empty.first, let b = empty.last, b - a >= rules.lostSeconds {
                    add(.lostPerson, "was live with nobody in the picture for \(Int(b - a)) seconds", "follow the person as they move, or cut to a wider camera")
                }
            }
            if !out.contains(where: { $0.t == h.start && $0.camera == h.camera && $0.weak }) {
                out.append(LearnFinding(t: h.start, camera: h.camera, mode: h.mode, kind: .goodShot, weak: false, serious: false, what: "", better: ""))
            }
        }
        return out
    }

    static func judgeCuts(_ cuts: [Double], camera: String, moves: [CameraMove], samples: [LearnSample], rec: LearnRecording,
                          rules: Rules) -> [LearnFinding] {
        var out: [LearnFinding] = []
        let allCuts = cutTimes(rec).flatMap { cam, ts in ts.map { (cam, $0) } }.sorted { $0.1 < $1.1 }
        for t in cuts {
            let mode = rec.mode(at: t)
            if moves.contains(where: { $0.start < t + 0.2 && $0.end > t + rules.settleSeconds && $0.onAir != false }) {
                out.append(LearnFinding(t: t, camera: camera, mode: mode, kind: .unsettledCut, weak: true, serious: false,
                                        what: "was taken live while it was still moving into place",
                                        better: "wait until the camera has settled on its shot, then take it"))
                continue
            }
            // How long it stayed live: until the next cut to another camera.
            guard let next = allCuts.first(where: { $0.1 > t && $0.0 != camera }) else { continue }
            let live = next.1 - t
            if mode == .worship, live < rules.shortShot {
                out.append(LearnFinding(t: t, camera: camera, mode: mode, kind: .shortShot, weak: true, serious: false,
                                        what: String(format: "was live for only %.0f seconds", live),
                                        better: "give each shot at least 3–4 seconds so people can take it in"))
            } else if mode == .worship, live > rules.longShotFactor * Double(rec.info.worshipHoldSeconds),
                      !moves.contains(where: { $0.start > t && $0.end < next.1 }) {
                out.append(LearnFinding(t: t, camera: camera, mode: mode, kind: .longShot, weak: true, serious: false,
                                        what: "stayed live, without moving, for \(Int(live)) seconds in worship",
                                        better: "in songs, change shots every 10–20 seconds or add a slow move"))
            } else {
                out.append(LearnFinding(t: t, camera: camera, mode: mode, kind: .goodCut, weak: false, serious: false, what: "", better: ""))
            }
        }
        return out
    }

    // MARK: Styles

    static func shotStyles(_ holds: [CameraHold], rec: LearnRecording) -> [ShotStyle] {
        var same = RoomLearner.Rules()
        same.panTilt = same.samePlacePanTilt
        same.zoom = same.samePlaceZoom
        var out: [ShotStyle] = []
        for cam in rec.info.cameras {
            var groups: [[CameraHold]] = []
            for h in holds.filter({ $0.camera == cam.key }).sorted(by: { $0.seconds > $1.seconds }) {
                if let i = groups.firstIndex(where: { g in
                    g[0].reading?.size == h.reading?.size && g.contains { RoomLearner.close($0.position, h.position, rules: same) }
                }) {
                    groups[i].append(h)
                } else {
                    groups.append([h])
                }
            }
            // A style is something repeated (or held a long time).
            let kept = groups.filter { $0.count >= 2 || $0.reduce(0) { $0 + $1.seconds } >= 60 }
                .sorted { $0.reduce(0) { $0 + $1.seconds } > $1.reduce(0) { $0 + $1.seconds } }
            for (i, g) in kept.prefix(12).enumerated() {
                let secs = g.reduce(0) { $0 + $1.seconds }
                func avg(_ f: (CameraHold) -> Double) -> Double { g.reduce(0) { $0 + f($1) * $1.seconds } / max(secs, 0.001) }
                let position = PTZPosition(pan: Int(avg { Double($0.position.pan) }.rounded()),
                                           tilt: Int(avg { Double($0.position.tilt) }.rounded()),
                                           zoom: Int(avg { Double($0.position.zoom) }.rounded()))
                let rs = g.compactMap(\.reading)
                func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
                let reading = ShotReading(size: rs[0].size, cutTorsos: mean(rs.compactMap(\.cutTorsos)),
                                          headroom: mean(rs.compactMap(\.headroom)), x: mean(rs.compactMap(\.x)),
                                          facing: mean(rs.map(\.facing)) ?? 0, people: Int((mean(rs.map { Double($0.people) }) ?? 0).rounded()),
                                          torso: mean(rs.compactMap(\.torso)))
                let nearest = g.filter { $0.pictureTime != nil }.min {
                    distance($0.position, position) < distance($1.position, position)
                }
                let moments = Array(Set(g.compactMap(\.mode))).sorted { $0.rawValue < $1.rawValue }
                out.append(ShotStyle(id: "\(cam.key)-s\(i + 1)", camera: cam.key,
                                     name: "\(reading.size.shortName) \(i + 1)", position: position, reading: reading,
                                     moments: moments, count: g.count, seconds: secs, liveSeconds: g.reduce(0) { $0 + $1.liveSeconds },
                                     pictureTime: nearest?.pictureTime))
            }
        }
        return out
    }

    static func distance(_ a: PTZPosition, _ b: PTZPosition) -> Double {
        hypot(Double(a.pan - b.pan), Double(a.tilt - b.tilt)) + Double(abs(a.zoom - b.zoom)) / 4
    }

    static func moveStyles(_ moves: [CameraMove], styles: [ShotStyle], rec: LearnRecording) -> [MoveStyle] {
        var same = RoomLearner.Rules()
        same.panTilt = same.samePlacePanTilt
        same.zoom = same.samePlaceZoom
        func style(_ p: PTZPosition, _ cam: String) -> ShotStyle? {
            styles.filter { $0.camera == cam && RoomLearner.close($0.position, p, rules: same) }
                .min { distance($0.position, p) < distance($1.position, p) }
        }
        var out: [MoveStyle] = []
        for cam in rec.info.cameras {
            let camMoves = moves.filter { $0.camera == cam.key }
            var groups: [String: [CameraMove]] = [:]
            for m in camMoves {
                guard let a = style(m.from, cam.key), let b = style(m.to, cam.key), a.id != b.id else { continue }
                groups["\(a.id)>\(b.id)", default: []].append(m)
            }
            for (i, (k, g)) in groups.filter({ $0.value.count >= 2 }).sorted(by: { $0.value.count > $1.value.count }).prefix(8).enumerated() {
                let parts = k.split(separator: ">").map(String.init)
                let a = styles.first { $0.id == parts[0] }!, b = styles.first { $0.id == parts[1] }!
                let secs = g.map(\.seconds).sorted()[g.count / 2]
                out.append(MoveStyle(id: "\(cam.key)-m\(i + 1)", camera: cam.key, name: "\(a.name) to \(b.name)",
                                     from: a.position, to: b.position, seconds: max(1, secs.rounded()), count: g.count,
                                     moments: Array(Set(g.compactMap(\.mode))).sorted { $0.rawValue < $1.rawValue }))
            }
        }
        return out
    }

    // MARK: Advice

    static func framingAdvice(_ good: [CameraHold], knowsOnAir: Bool, rules: Rules) -> [FramingAdvice] {
        var out: [FramingAdvice] = []
        let groups = Dictionary(grouping: good.filter { $0.mode != nil && $0.mode != .manual && $0.reading?.hasPerson == true }) {
            "\($0.camera)|\($0.mode!.rawValue)"
        }
        for (_, hs) in groups {
            // Weight by time on the screen, or by time held when Spotter couldn't tell.
            func weight(_ h: CameraHold) -> Double { knowsOnAir ? h.liveSeconds : h.seconds }
            let bySize = Dictionary(grouping: hs, by: { $0.reading!.size })
            guard let (size, chosen) = bySize.max(by: { a, b in a.value.reduce(0) { $0 + weight($1) } < b.value.reduce(0) { $0 + weight($1) } }),
                  size != .wide else { continue }
            let total = chosen.reduce(0) { $0 + weight($1) }
            guard chosen.count >= rules.adoptCount, total >= rules.adoptSeconds else { continue }
            var heads: [Headroom: Double] = [:]
            for h in chosen { if let c = h.reading?.headroomChoice { heads[c, default: 0] += weight(h) } }
            let headroom = heads.max { $0.value < $1.value }?.key ?? .normal
            let xs = chosen.compactMap { h in h.reading?.x.map { ($0, weight(h)) } }
            let mean = xs.reduce(0) { $0 + $1.0 * $1.1 } / max(0.001, xs.reduce(0) { $0 + $1.1 })
            let spread = (xs.reduce(0) { $0 + pow($1.0 - mean, 2) * $1.1 } / max(0.001, xs.reduce(0) { $0 + $1.1 })).squareRoot()
            let placement: Placement = spread > 0.09 ? .automatic : mean < 0.43 ? .leftThird : mean > 0.57 ? .rightThird : .centre
            out.append(FramingAdvice(camera: chosen[0].camera, mode: chosen[0].mode!, size: size,
                                     framing: FollowFraming(headroom: headroom, placement: placement), seconds: total, count: chosen.count))
        }
        return out.sorted { ($0.camera, $0.mode.rawValue) < ($1.camera, $1.mode.rawValue) }
    }

    /// The typical time a camera stayed live in worship, from shots that weren't judged weak.
    static func worshipHold(_ rec: LearnRecording, cuts: [String: [Double]], findings: [LearnFinding]) -> Int? {
        let all = cuts.flatMap { cam, ts in ts.map { (cam, $0) } }.sorted { $0.1 < $1.1 }
        var lives: [Double] = []
        for (i, c) in all.enumerated() where rec.mode(at: c.1) == .worship {
            guard let next = all.dropFirst(i + 1).first(where: { $0.0 != c.0 }) else { continue }
            let weak = findings.contains { $0.weak && $0.camera == c.0 && $0.t == c.1 }
            if !weak { lives.append(next.1 - c.1) }
        }
        guard lives.count >= 5 else { return nil }
        let median = lives.sorted()[lives.count / 2]
        return min(90, max(5, Int(median.rounded())))
    }

    static func jobSuggestions(holds: [CameraHold], moves: [CameraMove], styles: [ShotStyle], rec: LearnRecording) -> [JobSuggestion] {
        var out: [JobSuggestion] = []
        for cam in rec.info.cameras {
            for mode in ServiceMode.allCases where mode != .manual {
                let hs = holds.filter { $0.camera == cam.key && $0.mode == mode }
                let total = hs.reduce(0) { $0 + $1.seconds }
                guard total >= 120 else { continue }
                let ms = moves.filter { $0.camera == cam.key && $0.mode == mode }
                let minutes = total / 60
                let small = ms.filter { m in
                    let lens = cam.lensOrGuess
                    return abs(Double(m.to.pan - m.from.pan)) / lens.panUnitsAcross(zoom: m.from.zoom) < 0.3
                        && abs(m.to.zoom - m.from.zoom) < 600
                }
                // Mostly one framing: hold it.
                if let top = styles.filter({ $0.camera == cam.key && $0.moments.contains(mode) }).max(by: { $0.seconds < $1.seconds }),
                   top.seconds >= 0.7 * total, Double(ms.count) < minutes / 2 {
                    out.append(JobSuggestion(camera: cam.key, mode: mode, kind: .holdStyle, size: top.reading.size, styleID: top.id,
                                             reason: "it stayed on “\(top.name)” (\(top.reading.summary.lowercased())) for most of \(mode.title.lowercased())"))
                } else if Double(small.count) >= minutes * 0.5,
                          let size = hs.compactMap({ $0.reading }).filter({ $0.hasPerson && $0.size != .wide }).map(\.size).mostCommon {
                    out.append(JobSuggestion(camera: cam.key, mode: mode, kind: .follow, size: size, styleID: nil,
                                             reason: "the operator kept nudging it to keep one person framed (\(size.shortName.lowercased()))"))
                }
            }
        }
        return out
    }
}

extension Array where Element: Hashable {
    var mostCommon: Element? {
        Dictionary(grouping: self, by: { $0 }).max { $0.value.count < $1.value.count }?.key
    }
}
