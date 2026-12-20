import Foundation

/// Compact framing summary for one camera, mode, and shot size in one session,
/// so shorter sessions add up across weeks.
public struct HoldFramingDigest: Codable, Equatable, Sendable {
    public var camera: String
    public var mode: ServiceMode
    public var size: ShotSize
    public var headroom: Headroom
    public var meanX: Double
    public var spreadX: Double
    public var count: Int
    public var seconds: Double

    public init(camera: String, mode: ServiceMode, size: ShotSize, headroom: Headroom,
                meanX: Double, spreadX: Double, count: Int, seconds: Double) {
        self.camera = camera; self.mode = mode; self.size = size; self.headroom = headroom
        self.meanX = meanX; self.spreadX = spreadX; self.count = count; self.seconds = seconds
    }
}

/// One analyzed session's distilled observations, stored in cumulative memory.
public struct LearnedSessionDigest: Codable, Equatable, Sendable {
    public var sessionKey: String
    public var date: Date
    public var kind: LearnSessionInfo.Kind
    public var actionHotspots: [ActionHotspot]
    public var bounds: [String: CameraBounds]
    public var defaults: [DefaultPosition]
    public var motionProfiles: [String: CameraMotionProfile]
    public var holdDigests: [HoldFramingDigest]
    public var worshipHold: Int?
    public var worshipCuts: Int
    public var directorInsight: DirectorInsight?

    public init(sessionKey: String, date: Date, kind: LearnSessionInfo.Kind,
                actionHotspots: [ActionHotspot] = [], bounds: [String: CameraBounds] = [:],
                defaults: [DefaultPosition] = [], motionProfiles: [String: CameraMotionProfile] = [:],
                holdDigests: [HoldFramingDigest] = [], worshipHold: Int? = nil, worshipCuts: Int = 0,
                directorInsight: DirectorInsight? = nil) {
        self.sessionKey = sessionKey; self.date = date; self.kind = kind
        self.actionHotspots = actionHotspots; self.bounds = bounds; self.defaults = defaults
        self.motionProfiles = motionProfiles; self.holdDigests = holdDigests
        self.worshipHold = worshipHold; self.worshipCuts = worshipCuts
        self.directorInsight = directorInsight
    }

    public static func from(sessionKey: String, result: LearnResult, goodHolds: [CameraHold]? = nil) -> LearnedSessionDigest {
        let knows = result.knowsOnAir
        let framingKinds: Set<LearnFinding.Kind> = [.headCut, .emptyHeadroom, .jointCut, .lostPerson, .congregation]
        let validHolds = goodHolds ?? result.holds.filter { h in
            h.reading != nil && h.seconds >= 4.0 && h.onAir != false
                && !result.findings.contains { $0.weak && framingKinds.contains($0.kind) && $0.camera == h.camera && $0.t >= h.start && $0.t <= h.end }
        }
        var holdDigests: [HoldFramingDigest] = []
        let grouped = Dictionary(grouping: validHolds.filter { $0.mode != nil && $0.mode != .manual && $0.reading?.hasPerson == true }) {
            "\($0.camera)|\($0.mode!.rawValue)|\($0.reading!.size.rawValue)"
        }
        for (_, hs) in grouped {
            let weight: (CameraHold) -> Double = { knows ? $0.liveSeconds : $0.seconds }
            let total = hs.reduce(0) { $0 + weight($1) }
            guard total > 0 else { continue }
            var heads: [Headroom: Double] = [:]
            for h in hs { if let c = h.reading?.headroomChoice { heads[c, default: 0] += weight(h) } }
            let headroom = heads.max { $0.value < $1.value }?.key ?? .normal
            let xs = hs.compactMap { h in h.reading?.x.map { ($0, weight(h)) } }
            let sumW = max(0.001, xs.reduce(0) { $0 + $1.1 })
            let meanX = xs.reduce(0) { $0 + $1.0 * $1.1 } / sumW
            let spreadX = (xs.reduce(0) { $0 + pow($1.0 - meanX, 2) * $1.1 } / sumW).squareRoot()
            holdDigests.append(HoldFramingDigest(
                camera: hs[0].camera, mode: hs[0].mode!, size: hs[0].reading!.size,
                headroom: headroom, meanX: meanX, spreadX: spreadX, count: hs.count, seconds: total))
        }
        let worshipCuts = result.usage.filter { $0.mode == .worship }.reduce(0) { $0 + $1.timesTaken }
        return LearnedSessionDigest(
            sessionKey: sessionKey, date: result.info.started, kind: result.info.kind,
            actionHotspots: result.actionHotspots, bounds: result.bounds, defaults: result.defaults,
            motionProfiles: result.motionProfiles, holdDigests: holdDigests,
            worshipHold: result.worshipHold, worshipCuts: worshipCuts,
            directorInsight: result.directorInsight)
    }
}

/// Multi-session cumulative memory: remembers action hotspots, bounds, defaults, speeds,
/// framing habits, and switcher patterns across watched sessions with exponential recency weighting.
public struct LearnedMemory: Codable, Equatable, Sendable {
    public static let maxSessions = 20
    public static let recencyDecay = 0.85

    /// Ordered newest first.
    public var sessions: [LearnedSessionDigest]

    public init(sessions: [LearnedSessionDigest] = []) {
        self.sessions = sessions
    }

    public mutating func ingest(_ digest: LearnedSessionDigest) {
        sessions.removeAll { $0.sessionKey == digest.sessionKey }
        sessions.append(digest)
        sessions.sort { $0.date > $1.date }
        if sessions.count > Self.maxSessions {
            sessions = Array(sessions.prefix(Self.maxSessions))
        }
    }

    private func recencyWeight(at index: Int) -> Double {
        pow(Self.recencyDecay, Double(index))
    }

    // MARK: - Aggregated Views

    public func hotspots(for camera: String) -> [ActionHotspot] {
        var entries: [(hotspot: ActionHotspot, weight: Double)] = []
        for (i, s) in sessions.enumerated() {
            let rw = recencyWeight(at: i)
            for h in s.actionHotspots where h.camera == camera {
                entries.append((h, rw))
            }
        }
        guard !entries.isEmpty else { return [] }
        var clusters: [[(hotspot: ActionHotspot, weight: Double)]] = []
        for e in entries {
            if let idx = clusters.firstIndex(where: { g in
                let cPan = weightedMean(g.map { (Double($0.hotspot.pan), $0.hotspot.seconds * $0.weight) })
                let cTilt = weightedMean(g.map { (Double($0.hotspot.tilt), $0.hotspot.seconds * $0.weight) })
                return abs(Double(e.hotspot.pan) - cPan) <= 900 && abs(Double(e.hotspot.tilt) - cTilt) <= 720
            }) {
                clusters[idx].append(e)
            } else {
                clusters.append([e])
            }
        }
        return clusters.enumerated().map { idx, g in
            let pairs = g.map { ($0.hotspot, max(1.0, $0.hotspot.seconds) * $0.weight) }
            let pan = Int(weightedMean(pairs.map { (Double($0.0.pan), $0.1) }).rounded())
            let tilt = Int(weightedMean(pairs.map { (Double($0.0.tilt), $0.1) }).rounded())
            let zoom = Int(weightedMean(pairs.map { (Double($0.0.typicalZoom), $0.1) }).rounded())
            let panSpan = Int(weightedMean(pairs.map { (Double($0.0.panSpan), $0.1) }).rounded())
            let tiltSpan = Int(weightedMean(pairs.map { (Double($0.0.tiltSpan), $0.1) }).rounded())
            let roam = weightedMean(pairs.map { ($0.0.roamBodyHeights, $0.1) })
            let speeds = pairs.compactMap { p in p.0.subjectSpeed.map { ($0, p.1) } }
            let speed = speeds.isEmpty ? nil : weightedMean(speeds)
            let modes = Array(Set(g.flatMap { $0.hotspot.modes })).sorted { $0.rawValue < $1.rawValue }
            return ActionHotspot(
                id: "\(camera)-mem-a\(idx + 1)", camera: camera, pan: pan, tilt: tilt, typicalZoom: zoom,
                panSpan: panSpan, tiltSpan: tiltSpan,
                seconds: g.reduce(0) { $0 + $1.hotspot.seconds * $1.weight },
                sightings: g.reduce(0) { $0 + $1.hotspot.sightings },
                modes: modes, roamBodyHeights: roam, subjectSpeed: speed)
        }.sorted { $0.seconds > $1.seconds }.prefix(8).map { $0 }
    }

    public func bounds(for camera: String) -> CameraBounds? {
        var entries: [(b: CameraBounds, w: Double)] = []
        for (i, s) in sessions.enumerated() {
            if let b = s.bounds[camera] {
                let sampleFactor = min(1.0, Double(max(1, b.sampleCount)) / 40.0)
                entries.append((b, recencyWeight(at: i) * sampleFactor))
            }
        }
        guard !entries.isEmpty else { return nil }
        let panMin = entries.map(\.b.panMin).min()!
        let panMax = entries.map(\.b.panMax).max()!
        let tiltMin = entries.map(\.b.tiltMin).min()!
        let tiltMax = entries.map(\.b.tiltMax).max()!
        let zoomMin = entries.map(\.b.zoomMin).min()!
        let zoomMax = entries.map(\.b.zoomMax).max()!

        let wPanMin = Int(weightedMean(entries.map { (Double($0.b.workingPanMin), $0.w) }).rounded())
        let wPanMax = Int(weightedMean(entries.map { (Double($0.b.workingPanMax), $0.w) }).rounded())
        let wTiltMin = Int(weightedMean(entries.map { (Double($0.b.workingTiltMin), $0.w) }).rounded())
        let wTiltMax = Int(weightedMean(entries.map { (Double($0.b.workingTiltMax), $0.w) }).rounded())
        let wZoomMin = Int(weightedMean(entries.map { (Double($0.b.workingZoomMin), $0.w) }).rounded())
        let wZoomMax = Int(weightedMean(entries.map { (Double($0.b.workingZoomMax), $0.w) }).rounded())

        let invEntries = entries.compactMap { e -> (CameraBounds, Double)? in
            guard e.b.invitationPanMin != nil else { return nil }
            return (e.b, e.w)
        }
        let invPanMin = invEntries.isEmpty ? nil : Int(weightedMean(invEntries.map { (Double($0.0.invitationPanMin!), $0.1) }).rounded())
        let invPanMax = invEntries.isEmpty ? nil : Int(weightedMean(invEntries.map { (Double($0.0.invitationPanMax!), $0.1) }).rounded())
        let invTiltMin = invEntries.isEmpty ? nil : Int(weightedMean(invEntries.map { (Double($0.0.invitationTiltMin!), $0.1) }).rounded())
        let invTiltMax = invEntries.isEmpty ? nil : Int(weightedMean(invEntries.map { (Double($0.0.invitationTiltMax!), $0.1) }).rounded())
        let invZoomMax = invEntries.isEmpty ? nil : Int(weightedMean(invEntries.map { (Double($0.0.invitationZoomMax!), $0.1) }).rounded())

        let stageEntries = entries.compactMap { e -> (PinnedStage, Double)? in
            e.b.inferredStage.map { ($0, e.w) }
        }
        let stage: PinnedStage?
        if stageEntries.isEmpty {
            stage = nil
        } else {
            let left = Int(weightedMean(stageEntries.map { (Double(min($0.0.panLeft, $0.0.panRight)), $0.1) }).rounded())
            let right = Int(weightedMean(stageEntries.map { (Double(max($0.0.panLeft, $0.0.panRight)), $0.1) }).rounded())
            let floor = Int(weightedMean(stageEntries.map { (Double($0.0.tiltFloor), $0.1) }).rounded())
            stage = PinnedStage(panLeft: left, panRight: right, tiltFloor: floor)
        }

        return CameraBounds(
            panMin: panMin, panMax: panMax, workingPanMin: min(wPanMin, wPanMax), workingPanMax: max(wPanMin, wPanMax),
            tiltMin: tiltMin, tiltMax: tiltMax, workingTiltMin: min(wTiltMin, wTiltMax), workingTiltMax: max(wTiltMin, wTiltMax),
            zoomMin: zoomMin, zoomMax: zoomMax, workingZoomMin: min(wZoomMin, wZoomMax), workingZoomMax: max(wZoomMin, wZoomMax),
            invitationPanMin: invPanMin, invitationPanMax: invPanMax,
            invitationTiltMin: invTiltMin, invitationTiltMax: invTiltMax,
            invitationZoomMax: invZoomMax, inferredStage: stage,
            sampleCount: entries.reduce(0) { $0 + $1.b.sampleCount })
    }

    public func defaultPosition(for camera: String, mode: ServiceMode? = nil) -> DefaultPosition? {
        var entries: [(d: DefaultPosition, w: Double)] = []
        for (i, s) in sessions.enumerated() {
            let rw = recencyWeight(at: i)
            for d in s.defaults where d.camera == camera && d.mode == mode {
                entries.append((d, rw))
            }
        }
        guard !entries.isEmpty else { return nil }
        var same = RoomLearner.Rules()
        same.panTilt = same.samePlacePanTilt
        same.zoom = same.samePlaceZoom

        var clusters: [[(d: DefaultPosition, w: Double)]] = []
        for e in entries {
            if let i = clusters.firstIndex(where: { g in
                g.contains { RoomLearner.close($0.d.position, e.d.position, rules: same) }
            }) {
                clusters[i].append(e)
            } else {
                clusters.append([e])
            }
        }
        let ranked = clusters.map { g -> DefaultPosition in
            let weights = g.map { ($0.d, max(1.0, $0.d.seconds) * $0.w * (1 + Double($0.d.visits) * 0.25)) }
            let pan = Int(weightedMean(weights.map { (Double($0.0.position.pan), $0.1) }).rounded())
            let tilt = Int(weightedMean(weights.map { (Double($0.0.position.tilt), $0.1) }).rounded())
            let zoom = Int(weightedMean(weights.map { (Double($0.0.position.zoom), $0.1) }).rounded())
            let totalVisits = g.reduce(0) { $0 + $1.d.visits }
            let totalSecs = g.reduce(0) { $0 + $1.d.seconds * $1.w }
            let offSecs = g.reduce(0) { $0 + $1.d.offAirSeconds * $1.w }
            let landings = g.reduce(0) { $0 + $1.d.postMoveLandings }
            let baseConf = min(1.0, Double(max(0, totalVisits - 1)) * 0.18 + Double(g.count - 1) * 0.15 + min(0.35, totalSecs / 300.0))
            return DefaultPosition(
                id: "\(camera)-mem-\(mode?.rawValue ?? "home")", camera: camera, mode: mode,
                position: PTZPosition(pan: pan, tilt: tilt, zoom: zoom),
                visits: totalVisits, seconds: totalSecs, offAirSeconds: offSecs,
                postMoveLandings: landings, reading: g.first?.d.reading, pictureTime: g.first?.d.pictureTime,
                confidence: baseConf)
        }
        return ranked.max { ($0.confidence, $0.seconds) < ($1.confidence, $1.seconds) }
    }

    public func motionProfile(for camera: String) -> CameraMotionProfile? {
        var entries: [(mp: CameraMotionProfile, w: Double)] = []
        for (i, s) in sessions.enumerated() {
            if let mp = s.motionProfiles[camera] { entries.append((mp, recencyWeight(at: i))) }
        }
        guard !entries.isEmpty else { return nil }

        func mergeStats(_ picker: (CameraMotionProfile) -> SpeedStats?) -> SpeedStats? {
            let list = entries.compactMap { e in picker(e.mp).map { ($0, Double($0.count) * e.w) } }
            guard !list.isEmpty else { return nil }
            return SpeedStats(
                count: list.reduce(0) { $0 + $1.0.count },
                medianWidthsPerSecond: weightedMean(list.map { ($0.0.medianWidthsPerSecond, $0.1) }),
                p75WidthsPerSecond: weightedMean(list.map { ($0.0.p75WidthsPerSecond, $0.1) }),
                peakWidthsPerSecond: weightedMean(list.map { ($0.0.peakWidthsPerSecond, $0.1) }),
                medianZoomRate: weightedMean(list.map { ($0.0.medianZoomRate, $0.1) }),
                meanEaseScore: weightedMean(list.map { ($0.0.meanEaseScore, $0.1) }))
        }

        var byMode: [ServiceMode: SpeedStats] = [:]
        for mode in ServiceMode.allCases where mode != .manual {
            if let st = mergeStats({ $0.byMode[mode] }) { byMode[mode] = st }
        }

        // Merge spatial SpeedPoints across sessions.
        var ptEntries: [(pt: SpeedPoint, w: Double)] = []
        for e in entries {
            for pt in e.mp.atPoints { ptEntries.append((pt, Double(pt.moveCount) * e.w)) }
        }
        var ptClusters: [[(pt: SpeedPoint, w: Double)]] = []
        for pe in ptEntries {
            if let idx = ptClusters.firstIndex(where: { g in
                let gp = weightedMean(g.map { (Double($0.pt.pan), $0.w) })
                let gt = weightedMean(g.map { (Double($0.pt.tilt), $0.w) })
                return abs(Double(pe.pt.pan) - gp) <= 1280 && abs(Double(pe.pt.tilt) - gt) <= 960
            }) {
                ptClusters[idx].append(pe)
            } else {
                ptClusters.append([pe])
            }
        }
        let mergedPoints: [SpeedPoint] = ptClusters.sorted {
            $0.reduce(0) { $0 + $1.w } > $1.reduce(0) { $0 + $1.w }
        }.prefix(8).enumerated().map { idx, g in
            let pan = Int(weightedMean(g.map { (Double($0.pt.pan), $0.w) }).rounded())
            let tilt = Int(weightedMean(g.map { (Double($0.pt.tilt), $0.w) }).rounded())
            let onAirList = g.compactMap { e in e.pt.onAirWidthsPerSecond.map { ($0, e.w) } }
            let offAirList = g.compactMap { e in e.pt.offAirWidthsPerSecond.map { ($0, e.w) } }
            return SpeedPoint(
                id: "\(camera)-mem-sp\(idx + 1)", pan: pan, tilt: tilt,
                moveCount: g.reduce(0) { $0 + $1.pt.moveCount },
                medianWidthsPerSecond: weightedMean(g.map { ($0.pt.medianWidthsPerSecond, $0.w) }),
                peakWidthsPerSecond: weightedMean(g.map { ($0.pt.peakWidthsPerSecond, $0.w) }),
                onAirWidthsPerSecond: onAirList.isEmpty ? nil : weightedMean(onAirList),
                offAirWidthsPerSecond: offAirList.isEmpty ? nil : weightedMean(offAirList),
                medianZoomRate: weightedMean(g.map { ($0.pt.medianZoomRate, $0.w) }))
        }

        let startObs = entries.compactMap { e in e.mp.observedPanStart.map { ($0, e.w) } }
        let stopObs = entries.compactMap { e in e.mp.observedPanStop.map { ($0, e.w) } }

        return CameraMotionProfile(
            camera: camera,
            onAir: mergeStats(\.onAir),
            offAir: mergeStats(\.offAir),
            nudges: mergeStats(\.nudges),
            reframes: mergeStats(\.reframes),
            repositions: mergeStats(\.repositions),
            byMode: byMode,
            atPoints: mergedPoints,
            observedPanStart: startObs.isEmpty ? nil : weightedMean(startObs),
            observedPanStop: stopObs.isEmpty ? nil : weightedMean(stopObs))
    }

    public func framingAdvice(for camera: String, mode: ServiceMode, rules: LearnAnalyzer.Rules = LearnAnalyzer.Rules()) -> FramingAdvice? {
        guard mode != .manual else { return nil }
        var bySize: [ShotSize: [(d: HoldFramingDigest, w: Double)]] = [:]
        for (i, s) in sessions.enumerated() {
            let rw = recencyWeight(at: i)
            for d in s.holdDigests where d.camera == camera && d.mode == mode && d.size != .wide {
                bySize[d.size, default: []].append((d, rw))
            }
        }
        guard let (size, list) = bySize.max(by: { a, b in
            a.value.reduce(0) { $0 + $1.d.seconds * $1.w } < b.value.reduce(0) { $0 + $1.d.seconds * $1.w }
        }) else { return nil }
        let totalCount = list.reduce(0) { $0 + $1.d.count }
        let totalSeconds = list.reduce(0) { $0 + $1.d.seconds }
        guard totalCount >= rules.adoptCount, totalSeconds >= rules.adoptSeconds else { return nil }
        var heads: [Headroom: Double] = [:]
        for e in list { heads[e.d.headroom, default: 0] += e.d.seconds * e.w }
        let headroom = heads.max { $0.value < $1.value }?.key ?? .normal
        let wPairs = list.map { ($0.d, $0.d.seconds * $0.w) }
        let meanX = weightedMean(wPairs.map { ($0.0.meanX, $0.1) })
        let spreadX = weightedMean(wPairs.map { ($0.0.spreadX, $0.1) })
        let placement: Placement = spreadX > 0.09 ? .automatic : meanX < 0.43 ? .leftThird : meanX > 0.57 ? .rightThird : .centre
        return FramingAdvice(camera: camera, mode: mode, size: size,
                             framing: FollowFraming(headroom: headroom, placement: placement),
                             seconds: totalSeconds, count: totalCount)
    }

    public func worshipHoldSeconds() -> Int? {
        let entries = sessions.enumerated().compactMap { i, s -> (Int, Double)? in
            guard let h = s.worshipHold else { return nil }
            return (h, recencyWeight(at: i) * Double(max(1, s.worshipCuts)))
        }
        guard !entries.isEmpty else { return nil }
        return min(90, max(5, Int(weightedMean(entries.map { (Double($0.0), $0.1) }).rounded())))
    }

    public func directorInsight() -> DirectorInsight? {
        let entries = sessions.enumerated().compactMap { i, s -> (DirectorInsight, Double)? in
            s.directorInsight.map { ($0, recencyWeight(at: i)) }
        }
        guard !entries.isEmpty else { return nil }
        var holdByMode: [ServiceMode: Int] = [:]
        for mode in ServiceMode.allCases where mode != .manual {
            let hs = entries.compactMap { e -> (Double, Double)? in
                e.0.holdByMode[mode].map { (Double($0), e.1 * Double(max(1, e.0.totalCuts))) }
            }
            if !hs.isEmpty {
                holdByMode[mode] = min(90, max(5, Int(weightedMean(hs).rounded())))
            }
        }
        var cameraPref: [ServiceMode: [String: Double]] = [:]
        for mode in ServiceMode.allCases where mode != .manual {
            var sums: [String: Double] = [:]
            var totalW = 0.0
            for (ins, w) in entries {
                guard let prefs = ins.cameraPreference[mode] else { continue }
                for (cam, share) in prefs { sums[cam, default: 0] += share * w }
                totalW += w
            }
            if totalW > 0, !sums.isEmpty {
                cameraPref[mode] = sums.mapValues { $0 / totalW }
            }
        }
        var transitions: [String: [String: Int]] = [:]
        for (ins, _) in entries {
            for (from, tos) in ins.transitions {
                for (to, count) in tos { transitions[from, default: [:]][to, default: 0] += count }
            }
        }
        let totalCuts = entries.reduce(0) { $0 + $1.0.totalCuts }
        return DirectorInsight(holdByMode: holdByMode, cameraPreference: cameraPref,
                               transitions: transitions, totalCuts: totalCuts)
    }

    private func weightedMean(_ pairs: [(Double, Double)]) -> Double {
        let sumW = pairs.reduce(0) { $0 + $1.1 }
        guard sumW > 0 else { return pairs.first?.0 ?? 0 }
        return pairs.reduce(0) { $0 + $1.0 * $1.1 } / sumW
    }
}

/// Persists multi-session `LearnedMemory` beside `settings.json` in `Learn/memory.json`.
public final class LearnedStore: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()

    public init(url: URL) { self.url = url }

    public convenience init(settingsURL: URL) {
        self.init(url: LearnLog.root(settingsURL: settingsURL).appendingPathComponent("memory.json"))
    }

    public func load() -> LearnedMemory {
        lock.withLock {
            guard let data = try? Data(contentsOf: url),
                  let mem = try? JSONDecoder().decode(LearnedMemory.self, from: data) else {
                return LearnedMemory()
            }
            return mem
        }
    }

    public func save(_ memory: LearnedMemory) {
        lock.withLock {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            try? enc.encode(memory).write(to: url, options: .atomic)
        }
    }

    public func clear() {
        lock.withLock { try? FileManager.default.removeItem(at: url) }
    }
}
