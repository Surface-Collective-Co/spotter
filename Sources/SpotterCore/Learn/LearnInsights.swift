import CoreGraphics
import Foundation

/// A region in the room (in camera pan/tilt space) where people and camera action tend to take place.
public struct ActionHotspot: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var camera: String
    public var pan: Int
    public var tilt: Int
    public var typicalZoom: Int
    /// Spread of action around this hotspot in pan and tilt units (160 per degree).
    public var panSpan: Int
    public var tiltSpan: Int
    public var seconds: Double
    public var sightings: Int
    public var modes: [ServiceMode]
    /// How much people roamed here, in body heights (same scale as `SpeakerActivity`).
    public var roamBodyHeights: Double
    /// Average movement speed of subjects spotted here (picture widths / s), when observed.
    public var subjectSpeed: Double?

    public init(id: String, camera: String, pan: Int, tilt: Int, typicalZoom: Int, panSpan: Int, tiltSpan: Int,
                seconds: Double, sightings: Int, modes: [ServiceMode], roamBodyHeights: Double, subjectSpeed: Double? = nil) {
        self.id = id; self.camera = camera; self.pan = pan; self.tilt = tilt; self.typicalZoom = typicalZoom
        self.panSpan = panSpan; self.tiltSpan = tiltSpan; self.seconds = seconds; self.sightings = sightings
        self.modes = modes; self.roamBodyHeights = roamBodyHeights; self.subjectSpeed = subjectSpeed
    }
}

/// Operating and stage bounds observed for one camera.
public struct CameraBounds: Codable, Equatable, Sendable {
    public var panMin: Int
    public var panMax: Int
    public var workingPanMin: Int
    public var workingPanMax: Int
    public var tiltMin: Int
    public var tiltMax: Int
    public var workingTiltMin: Int
    public var workingTiltMax: Int
    public var zoomMin: Int
    public var zoomMax: Int
    public var workingZoomMin: Int
    public var workingZoomMax: Int
    /// Safe working bounds observed during the Invitation (excluding any congregation frames).
    public var invitationPanMin: Int?
    public var invitationPanMax: Int?
    public var invitationTiltMin: Int?
    public var invitationTiltMax: Int?
    public var invitationZoomMax: Int?
    /// Stage area inferred from where non-congregation stage subjects stood.
    public var inferredStage: PinnedStage?
    public var sampleCount: Int

    public init(panMin: Int, panMax: Int, workingPanMin: Int, workingPanMax: Int,
                tiltMin: Int, tiltMax: Int, workingTiltMin: Int, workingTiltMax: Int,
                zoomMin: Int, zoomMax: Int, workingZoomMin: Int, workingZoomMax: Int,
                invitationPanMin: Int? = nil, invitationPanMax: Int? = nil,
                invitationTiltMin: Int? = nil, invitationTiltMax: Int? = nil,
                invitationZoomMax: Int? = nil, inferredStage: PinnedStage? = nil, sampleCount: Int = 0) {
        self.panMin = panMin; self.panMax = panMax
        self.workingPanMin = workingPanMin; self.workingPanMax = workingPanMax
        self.tiltMin = tiltMin; self.tiltMax = tiltMax
        self.workingTiltMin = workingTiltMin; self.workingTiltMax = workingTiltMax
        self.zoomMin = zoomMin; self.zoomMax = zoomMax
        self.workingZoomMin = workingZoomMin; self.workingZoomMax = workingZoomMax
        self.invitationPanMin = invitationPanMin; self.invitationPanMax = invitationPanMax
        self.invitationTiltMin = invitationTiltMin; self.invitationTiltMax = invitationTiltMax
        self.invitationZoomMax = invitationZoomMax
        self.inferredStage = inferredStage; self.sampleCount = sampleCount
    }
}

/// A framing the operator repeatedly defaults back to (between speakers, off-air, or as a home base).
public struct DefaultPosition: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var camera: String
    /// Nil for the camera's overall home/default; set when specific to one service moment.
    public var mode: ServiceMode?
    public var position: PTZPosition
    /// Separate visits / returns to this framing after moving elsewhere.
    public var visits: Int
    public var seconds: Double
    public var offAirSeconds: Double
    public var postMoveLandings: Int
    public var reading: ShotReading?
    public var pictureTime: Double?
    public var confidence: Double

    public init(id: String, camera: String, mode: ServiceMode? = nil, position: PTZPosition,
                visits: Int, seconds: Double, offAirSeconds: Double, postMoveLandings: Int,
                reading: ShotReading? = nil, pictureTime: Double? = nil, confidence: Double) {
        self.id = id; self.camera = camera; self.mode = mode; self.position = position
        self.visits = visits; self.seconds = seconds; self.offAirSeconds = offAirSeconds
        self.postMoveLandings = postMoveLandings; self.reading = reading
        self.pictureTime = pictureTime; self.confidence = confidence
    }
}

/// Summary of movement speed and smoothness across a group of good moves.
public struct SpeedStats: Codable, Equatable, Sendable {
    public var count: Int
    public var medianWidthsPerSecond: Double
    public var p75WidthsPerSecond: Double
    public var peakWidthsPerSecond: Double
    public var medianZoomRate: Double
    public var meanEaseScore: Double

    public init(count: Int, medianWidthsPerSecond: Double, p75WidthsPerSecond: Double,
                peakWidthsPerSecond: Double, medianZoomRate: Double, meanEaseScore: Double) {
        self.count = count; self.medianWidthsPerSecond = medianWidthsPerSecond
        self.p75WidthsPerSecond = p75WidthsPerSecond; self.peakWidthsPerSecond = peakWidthsPerSecond
        self.medianZoomRate = medianZoomRate; self.meanEaseScore = meanEaseScore
    }
}

/// How fast operators move near a specific pan/tilt point in the room.
public struct SpeedPoint: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var pan: Int
    public var tilt: Int
    public var moveCount: Int
    public var medianWidthsPerSecond: Double
    public var peakWidthsPerSecond: Double
    public var onAirWidthsPerSecond: Double?
    public var offAirWidthsPerSecond: Double?
    public var medianZoomRate: Double

    public init(id: String, pan: Int, tilt: Int, moveCount: Int, medianWidthsPerSecond: Double,
                peakWidthsPerSecond: Double, onAirWidthsPerSecond: Double? = nil,
                offAirWidthsPerSecond: Double? = nil, medianZoomRate: Double) {
        self.id = id; self.pan = pan; self.tilt = tilt; self.moveCount = moveCount
        self.medianWidthsPerSecond = medianWidthsPerSecond; self.peakWidthsPerSecond = peakWidthsPerSecond
        self.onAirWidthsPerSecond = onAirWidthsPerSecond; self.offAirWidthsPerSecond = offAirWidthsPerSecond
        self.medianZoomRate = medianZoomRate
    }
}

/// Everything learned about how fast and gently an operator moves a camera.
public struct CameraMotionProfile: Codable, Equatable, Sendable {
    public var camera: String
    public var onAir: SpeedStats?
    public var offAir: SpeedStats?
    /// Small framing nudges (< 0.4 screen widths).
    public var nudges: SpeedStats?
    /// Medium reframes (0.4...1.5 screen widths).
    public var reframes: SpeedStats?
    /// Larger pans across the stage (> 1.5 screen widths).
    public var repositions: SpeedStats?
    public var byMode: [ServiceMode: SpeedStats]
    /// Speed at different points in the room.
    public var atPoints: [SpeedPoint]
    /// How far a person drifted from centre (fraction of frame width) before the operator nudged.
    public var observedPanStart: Double?
    public var observedPanStop: Double?

    public init(camera: String, onAir: SpeedStats? = nil, offAir: SpeedStats? = nil,
                nudges: SpeedStats? = nil, reframes: SpeedStats? = nil, repositions: SpeedStats? = nil,
                byMode: [ServiceMode: SpeedStats] = [:], atPoints: [SpeedPoint] = [],
                observedPanStart: Double? = nil, observedPanStop: Double? = nil) {
        self.camera = camera; self.onAir = onAir; self.offAir = offAir
        self.nudges = nudges; self.reframes = reframes; self.repositions = repositions
        self.byMode = byMode; self.atPoints = atPoints
        self.observedPanStart = observedPanStart; self.observedPanStop = observedPanStop
    }
}

/// What was learned about switcher timing, camera choices, and transitions.
public struct DirectorInsight: Codable, Equatable, Sendable {
    public var holdByMode: [ServiceMode: Int]
    /// Mode -> camera key -> share of live time / cuts (0...1).
    public var cameraPreference: [ServiceMode: [String: Double]]
    /// From camera key -> to camera key -> count of cuts.
    public var transitions: [String: [String: Int]]
    public var totalCuts: Int

    public init(holdByMode: [ServiceMode: Int] = [:], cameraPreference: [ServiceMode: [String: Double]] = [:],
                transitions: [String: [String: Int]] = [:], totalCuts: Int = 0) {
        self.holdByMode = holdByMode; self.cameraPreference = cameraPreference
        self.transitions = transitions; self.totalCuts = totalCuts
    }
}

/// Extracts action hotspots, operating/stage bounds, default return positions, speed profiles,
/// and switcher insights from one watched session. Pure and deterministic.
public enum LearnInsights {
    struct SpatialSighting {
        let pan: Int
        let tilt: Int
        let waistTilt: Int
        let zoom: Int
        let weight: Double
        let mode: ServiceMode?
        let bodyWideHeights: Double?
        let subjectSpeed: Double?
        let isPersonObservation: Bool
    }

    // MARK: - Action Hotspots & Sightings

    static func stageSightings(for cam: LearnCamera, samples: [LearnSample], readings: [String: ShotReading],
                               peopleReadings: [String: [LearnPerson]], pictureTimes: [Double],
                               findings: [LearnFinding], rec: LearnRecording) -> [SpatialSighting] {
        let lens = cam.lensOrGuess
        let congregationTimes: [(Double, Double)] = findings.filter {
            $0.camera == cam.key && $0.kind == .congregation
        }.map { ($0.t - 2, $0.t + 30) }

        func isExcludedInvitationCrowd(t: Double, mode: ServiceMode?, pos: PTZPosition, peopleCount: Int, reading: ShotReading?) -> Bool {
            if mode == .invitation {
                if congregationTimes.contains(where: { t >= $0.0 && t <= $0.1 }) { return true }
                if InvitationPrivacy.concern(mode: .invitation, job: .stayPut, shots: cam.shots, moves: [], position: pos) != nil {
                    return true
                }
            }
            if let r = reading, r.size == .wide, r.people >= ShotReader.crowd { return true }
            if peopleCount >= ShotReader.crowd + 2 { return true }
            return false
        }

        var out: [SpatialSighting] = []

        // 1. Live tracked people inside samples.
        for (idx, s) in samples.enumerated() {
            guard let people = s.people, !people.isEmpty else { continue }
            let mode = s.mode ?? rec.mode(at: s.t, camera: cam.key)
            let dt = idx + 1 < samples.count ? min(2.0, max(0.1, samples[idx + 1].t - s.t)) : 0.25
            let nearbyReading = pictureTimes.min(by: { abs($0 - s.t) < abs($1 - s.t) })
                .flatMap { abs($0 - s.t) <= 3.0 ? readings[LearnAnalyzer.key(cam.key, $0)] : nil }
            if isExcludedInvitationCrowd(t: s.t, mode: mode, pos: s.position, peopleCount: people.count, reading: nearbyReading) {
                continue
            }
            let fov = lens.fieldOfViewFraction(zoom: s.zoom)
            let liveBoost = s.onAir == true ? 1.5 : 1.0
            for p in people {
                let aim = RoomSurvey.position(of: CGPoint(x: p.x, y: p.y), at: s.position, lens: lens)
                let waist = RoomSurvey.position(of: CGPoint(x: p.x, y: p.bottom), at: s.position, lens: lens)
                let bodyH = (p.torso ?? p.height * 0.35) * fov * 9 / 16
                let activeBoost = (p.speed ?? 0) > 0.03 ? 1.25 : 1.0
                out.append(SpatialSighting(
                    pan: aim.pan, tilt: aim.tilt, waistTilt: waist.tilt, zoom: s.zoom,
                    weight: dt * liveBoost * activeBoost, mode: mode,
                    bodyWideHeights: bodyH > 0.005 ? bodyH : nil, subjectSpeed: p.speed,
                    isPersonObservation: true))
            }
        }

        // 2. Picture detections (for recordings without live tracks, or reinforcing sparse samples).
        if out.isEmpty {
            for t in pictureTimes {
                guard let people = peopleReadings[LearnAnalyzer.key(cam.key, t)], !people.isEmpty,
                      let sample = samples.min(by: { abs($0.t - t) < abs($1.t - t) }),
                      abs(sample.t - t) <= 3.0 else { continue }
                let mode = sample.mode ?? rec.mode(at: t, camera: cam.key)
                let reading = readings[LearnAnalyzer.key(cam.key, t)]
                if isExcludedInvitationCrowd(t: t, mode: mode, pos: sample.position, peopleCount: people.count, reading: reading) {
                    continue
                }
                let fov = lens.fieldOfViewFraction(zoom: sample.zoom)
                let liveBoost = sample.onAir == true ? 1.5 : 1.0
                for p in people {
                    let aim = RoomSurvey.position(of: CGPoint(x: p.x, y: p.y), at: sample.position, lens: lens)
                    let waist = RoomSurvey.position(of: CGPoint(x: p.x, y: p.bottom), at: sample.position, lens: lens)
                    let bodyH = (p.torso ?? p.height * 0.35) * fov * 9 / 16
                    out.append(SpatialSighting(
                        pan: aim.pan, tilt: aim.tilt, waistTilt: waist.tilt, zoom: sample.zoom,
                        weight: 3.0 * liveBoost, mode: mode,
                        bodyWideHeights: bodyH > 0.005 ? bodyH : nil, subjectSpeed: p.speed,
                        isPersonObservation: true))
                }
            }
        }

        return out
    }

    static func actionHotspots(for cam: LearnCamera, samples: [LearnSample], holds: [CameraHold],
                               sightings: [SpatialSighting], rec: LearnRecording) -> [ActionHotspot] {
        let lens = cam.lensOrGuess
        var points = sightings
        // Fall back to settled good camera aim when no person observations exist.
        if points.isEmpty {
            for h in holds where h.onAir != false {
                let w = h.seconds * (h.onAir == true ? 1.5 : 1.0)
                points.append(SpatialSighting(
                    pan: h.position.pan, tilt: h.position.tilt, waistTilt: h.position.tilt,
                    zoom: h.position.zoom, weight: w, mode: h.mode,
                    bodyWideHeights: nil, subjectSpeed: nil, isPersonObservation: false))
            }
        }
        guard !points.isEmpty else { return [] }

        var clusters: [[SpatialSighting]] = []
        func canMerge(_ a: [SpatialSighting], _ b: [SpatialSighting]) -> Bool {
            let bridged = a.contains { p in b.contains { abs(p.pan - $0.pan) <= 960 && abs(p.tilt - $0.tilt) <= 640 } }
            guard bridged else { return false }
            let allPans = a.map(\.pan) + b.map(\.pan)
            let allTilts = a.map(\.tilt) + b.map(\.tilt)
            return allPans.max()! - allPans.min()! <= 2800 && allTilts.max()! - allTilts.min()! <= 1600
        }
        for pt in points.sorted(by: { $0.weight > $1.weight }) {
            if let i = clusters.firstIndex(where: { canMerge($0, [pt]) }) {
                clusters[i].append(pt)
            } else {
                clusters.append([pt])
            }
        }
        var merged = true
        while merged {
            merged = false
            outer: for i in clusters.indices {
                for j in (i + 1)..<clusters.count where canMerge(clusters[i], clusters[j]) {
                    clusters[i] += clusters[j]
                    clusters.remove(at: j)
                    merged = true
                    break outer
                }
            }
        }

        let built: [ActionHotspot] = clusters.compactMap { g in
            let totalWeight = g.reduce(0) { $0 + $1.weight }
            guard totalWeight >= 4.0 || g.count >= 3 else { return nil }
            let pan = weightedInt(g.map { (Double($0.pan), $0.weight) })
            let tilt = weightedInt(g.map { (Double($0.tilt), $0.weight) })
            let zoom = weightedInt(g.map { (Double($0.typicalZoomOrZoom), $0.weight) })
            let pans = g.map(\.pan).sorted()
            let tilts = g.map(\.tilt).sorted()
            let pLo = quantile(pans, 0.1), pHi = quantile(pans, 0.9)
            let tLo = quantile(tilts, 0.1), tHi = quantile(tilts, 0.9)
            let panSpan = max(0, pHi - pLo)
            let tiltSpan = max(0, tHi - tLo)
            let bodies = g.compactMap(\.bodyWideHeights).sorted()
            let roam: Double
            if let body = bodies.isEmpty ? nil : bodies[bodies.count / 2], body > 0.005 {
                let stageSpanWidths = Double(panSpan) / max(1, lens.panUnitsPerWidth)
                roam = stageSpanWidths / body
            } else {
                roam = 0
            }
            let speeds = g.compactMap(\.subjectSpeed)
            let meanSpeed = speeds.isEmpty ? nil : speeds.reduce(0, +) / Double(speeds.count)
            let modes = Array(Set(g.compactMap(\.mode))).sorted { $0.rawValue < $1.rawValue }
            return ActionHotspot(
                id: "\(cam.key)-h\(pan)_\(tilt)", camera: cam.key, pan: pan, tilt: tilt, typicalZoom: zoom,
                panSpan: panSpan, tiltSpan: tiltSpan, seconds: totalWeight, sightings: g.count,
                modes: modes, roamBodyHeights: roam, subjectSpeed: meanSpeed)
        }
        return built.sorted { $0.seconds > $1.seconds }.prefix(8).enumerated().map { idx, h in
            var copy = h
            copy.id = "\(cam.key)-a\(idx + 1)"
            return copy
        }
    }

    // MARK: - Bounds & Inferred Stage Zone

    static func bounds(for cam: LearnCamera, samples: [LearnSample], sightings: [SpatialSighting],
                       findings: [LearnFinding], rec: LearnRecording) -> CameraBounds? {
        let congregationWindows = findings.filter { $0.camera == cam.key && $0.kind == .congregation }
            .map { ($0.t - 2, $0.t + 30) }
        let safeSamples = samples.filter { s in
            let mode = s.mode ?? rec.mode(at: s.t, camera: cam.key)
            if mode == .invitation && congregationWindows.contains(where: { s.t >= $0.0 && s.t <= $0.1 }) {
                return false
            }
            return true
        }
        guard !safeSamples.isEmpty else { return nil }

        let pans = safeSamples.map(\.pan).sorted()
        let tilts = safeSamples.map(\.tilt).sorted()
        let zooms = safeSamples.map(\.zoom).sorted()
        let useQuantiles = safeSamples.count >= 10
        let wPanMin = useQuantiles ? quantile(pans, 0.05) : pans.first!
        let wPanMax = useQuantiles ? quantile(pans, 0.95) : pans.last!
        let wTiltMin = useQuantiles ? quantile(tilts, 0.05) : tilts.first!
        let wTiltMax = useQuantiles ? quantile(tilts, 0.95) : tilts.last!
        let wZoomMin = useQuantiles ? quantile(zooms, 0.05) : zooms.first!
        let wZoomMax = useQuantiles ? quantile(zooms, 0.95) : zooms.last!

        let invSamples = safeSamples.filter { ($0.mode ?? rec.mode(at: $0.t, camera: cam.key)) == .invitation }
        var invPanMin: Int?, invPanMax: Int?, invTiltMin: Int?, invTiltMax: Int?, invZoomMax: Int?
        if invSamples.count >= 8 {
            let ip = invSamples.map(\.pan).sorted()
            let it = invSamples.map(\.tilt).sorted()
            let iz = invSamples.map(\.zoom).sorted()
            invPanMin = quantile(ip, 0.05)
            invPanMax = quantile(ip, 0.95)
            invTiltMin = quantile(it, 0.05)
            invTiltMax = quantile(it, 0.95)
            invZoomMax = quantile(iz, 0.95)
        }

        // Infer stage zone from real stage person sightings.
        let personSightings = sightings.filter(\.isPersonObservation)
        var inferredStage: PinnedStage?
        if personSightings.count >= 5 {
            let sPans = personSightings.map(\.pan).sorted()
            let sWaists = personSightings.map(\.waistTilt).sorted()
            let pLo = quantile(sPans, 0.05)
            let pHi = quantile(sPans, 0.95)
            if pHi - pLo >= 320 {
                let lens = cam.lensOrGuess
                let margin = 240
                let left = max(-Visca.panLimit, pLo - margin)
                let right = min(Visca.panLimit, pHi + margin)
                let tiltMargin = 160
                let floor: Int
                if lens.tiltSign >= 0 {
                    floor = max(Visca.tiltMin, quantile(sWaists, 0.05) - tiltMargin)
                } else {
                    floor = min(Visca.tiltMax, quantile(sWaists, 0.95) + tiltMargin)
                }
                inferredStage = PinnedStage(panLeft: max(-Visca.panLimit, left), panRight: right, tiltFloor: floor)
            }
        }

        return CameraBounds(
            panMin: pans.first!, panMax: pans.last!, workingPanMin: wPanMin, workingPanMax: wPanMax,
            tiltMin: tilts.first!, tiltMax: tilts.last!, workingTiltMin: wTiltMin, workingTiltMax: wTiltMax,
            zoomMin: zooms.first!, zoomMax: zooms.last!, workingZoomMin: wZoomMin, workingZoomMax: wZoomMax,
            invitationPanMin: invPanMin, invitationPanMax: invPanMax,
            invitationTiltMin: invTiltMin, invitationTiltMax: invTiltMax,
            invitationZoomMax: invZoomMax, inferredStage: inferredStage, sampleCount: safeSamples.count)
    }

    // MARK: - Default Return Positions

    static func defaultPositions(for cam: LearnCamera, samples: [LearnSample], moves: [CameraMove],
                                 readings: [String: ShotReading], pictureTimes: [Double],
                                 findings: [LearnFinding], rec: LearnRecording) -> [DefaultPosition] {
        var stayRules = RoomLearner.Rules()
        stayRules.minSeconds = 3.0
        stayRules.maxGap = 3.0
        stayRules.panTilt = 200
        stayRules.zoom = 350
        let stays = RoomLearner.stays(samples.map { RoomSample(t: $0.t, position: $0.position) }, rules: stayRules)
        guard !stays.isEmpty else { return [] }

        let badKinds: Set<LearnFinding.Kind> = [.headCut, .emptyHeadroom, .congregation]
        var same = RoomLearner.Rules()
        same.panTilt = same.samePlacePanTilt
        same.zoom = same.samePlaceZoom

        struct Visit {
            let stay: RoomLearner.Stay
            let mode: ServiceMode?
            let offAirSeconds: Double
            let reading: ShotReading?
            let pictureTime: Double?
        }

        let goodVisits: [Visit] = stays.compactMap { s in
            let bad = findings.contains {
                $0.camera == cam.key && $0.weak && badKinds.contains($0.kind) && $0.t >= s.start - 0.5 && $0.t <= s.end + 0.5
            }
            if bad { return nil }
            let inside = samples.filter { $0.t >= s.start && $0.t <= s.end }
            var offAir = 0.0
            for (a, b) in zip(inside, inside.dropFirst()) where b.t - a.t <= 2 {
                if a.onAir != true { offAir += b.t - a.t }
            }
            if inside.count == 1 && inside[0].onAir != true { offAir = s.seconds }
            let mode = rec.mode(at: s.middle, camera: cam.key)
            let picTimes = pictureTimes.filter { $0 >= s.start - 0.5 && $0 <= s.end + 0.5 }
            let pick = picTimes.compactMap { t in readings[LearnAnalyzer.key(cam.key, t)].map { (t, $0) } }
                .min { abs($0.0 - s.middle) < abs($1.0 - s.middle) }
            return Visit(stay: s, mode: mode, offAirSeconds: offAir, reading: pick?.1, pictureTime: pick?.0)
        }

        func cluster(_ list: [Visit], mode: ServiceMode?, idPrefix: String) -> DefaultPosition? {
            guard !list.isEmpty else { return nil }
            var groups: [[Visit]] = []
            for v in list {
                if let i = groups.firstIndex(where: { g in
                    g.contains { RoomLearner.close($0.stay.position, v.stay.position, rules: same) }
                }) {
                    groups[i].append(v)
                } else {
                    groups.append([v])
                }
            }
            // Count distinct returns (visits separated by leaving to another spot).
            struct Candidate {
                let pos: PTZPosition
                let visits: Int
                let seconds: Double
                let offAirSeconds: Double
                let landings: Int
                let reading: ShotReading?
                let pictureTime: Double?
                let score: Double
            }

            let candidates: [Candidate] = groups.compactMap { g in
                let totalSecs = g.reduce(0) { $0 + $1.stay.seconds }
                let offSecs = g.reduce(0) { $0 + $1.offAirSeconds }
                let visits = g.count
                func wAvg(_ f: (Visit) -> Double) -> Int {
                    Int((g.reduce(0) { $0 + f($1) * $1.stay.seconds } / max(0.001, totalSecs)).rounded())
                }
                let pos = PTZPosition(pan: wAvg { Double($0.stay.position.pan) },
                                      tilt: wAvg { Double($0.stay.position.tilt) },
                                      zoom: wAvg { Double($0.stay.position.zoom) })
                let landings = moves.filter { m in
                    (mode == nil || m.mode == mode) && RoomLearner.close(m.to, pos, rules: same)
                }.count
                guard visits >= 2 || (totalSecs >= 60 && offSecs >= 20) || landings >= 2 else { return nil }

                let withPics = g.compactMap { v -> (Visit, ShotReading, Double)? in
                    guard let r = v.reading, let t = v.pictureTime else { return nil }
                    return (v, r, t)
                }
                let nearest = withPics.min {
                    LearnAnalyzer.distance($0.0.stay.position, pos) < LearnAnalyzer.distance($1.0.stay.position, pos)
                }
                let isWide = nearest?.1.size == .wide || nearest?.1.size == .full
                let score = Double(visits) * 35.0
                    + Double(landings) * 20.0
                    + min(totalSecs, 600) * 0.25
                    + min(offSecs, 300) * 0.30
                    + (isWide ? 18.0 : 0.0)
                return Candidate(pos: pos, visits: visits, seconds: totalSecs, offAirSeconds: offSecs,
                                 landings: landings, reading: nearest?.1, pictureTime: nearest?.2, score: score)
            }

            guard let best = candidates.max(by: { $0.score < $1.score }) else { return nil }
            let confidence = min(1.0, Double(max(0, best.visits - 1)) * 0.22 + Double(best.landings) * 0.12 + min(0.35, best.seconds / 300.0))
            return DefaultPosition(
                id: "\(cam.key)-\(idPrefix)", camera: cam.key, mode: mode, position: best.pos,
                visits: best.visits, seconds: best.seconds, offAirSeconds: best.offAirSeconds,
                postMoveLandings: best.landings, reading: best.reading, pictureTime: best.pictureTime,
                confidence: confidence)
        }

        var out: [DefaultPosition] = []
        if let overall = cluster(goodVisits, mode: nil, idPrefix: "home") {
            out.append(overall)
        }
        for m in ServiceMode.allCases where m != .manual {
            let modeVisits = goodVisits.filter { $0.mode == m }
            if let def = cluster(modeVisits, mode: m, idPrefix: m.rawValue), def.visits >= 2 {
                out.append(def)
            }
        }
        return out
    }

    // MARK: - Speed & Motion Profiling

    static func motionProfile(for cam: LearnCamera, goodMoves: [CameraMove], allMoves: [CameraMove],
                              samples: [LearnSample], rules: LearnAnalyzer.Rules) -> CameraMotionProfile? {
        // Use good moves (not flagged fast or abrupt on air); also allow off-air eased/reasonable moves.
        let validMoves = goodMoves.isEmpty ? allMoves.filter {
            $0.onAir == false && $0.peakWidthsPerSecond <= 2.5 && $0.seconds >= 0.5
        } : goodMoves
        let source = validMoves.isEmpty ? allMoves.filter { $0.onAir != true && $0.peakWidthsPerSecond <= 2.5 } : validMoves
        guard !source.isEmpty else { return nil }

        func stats(_ list: [CameraMove]) -> SpeedStats? {
            guard !list.isEmpty else { return nil }
            let meds = list.map(\.medianWidthsPerSecond).sorted()
            let peaks = list.map(\.peakWidthsPerSecond).sorted()
            let zooms = list.map(\.peakZoomRate).sorted()
            let ease = list.map(\.easeScore).reduce(0, +) / Double(list.count)
            return SpeedStats(
                count: list.count,
                medianWidthsPerSecond: meds[meds.count / 2],
                p75WidthsPerSecond: quantileDouble(meds, 0.75),
                peakWidthsPerSecond: peaks[peaks.count / 2],
                medianZoomRate: zooms[zooms.count / 2],
                meanEaseScore: ease)
        }

        let onAir = stats(source.filter { $0.onAir == true && $0.peakWidthsPerSecond <= rules.fastWidths })
        let offAir = stats(source.filter { $0.onAir != true })
        let nudges = stats(source.filter { $0.distanceWidths < 0.4 })
        let reframes = stats(source.filter { $0.distanceWidths >= 0.4 && $0.distanceWidths <= 1.5 })
        let repositions = stats(source.filter { $0.distanceWidths > 1.5 })

        var byMode: [ServiceMode: SpeedStats] = [:]
        for mode in ServiceMode.allCases where mode != .manual {
            if let st = stats(source.filter { $0.mode == mode }) {
                byMode[mode] = st
            }
        }

        // Group moves by midpoint in room space (~8° pan × 6° tilt) to learn speed at different points.
        var pointClusters: [[CameraMove]] = []
        for m in source {
            let midPan = (m.from.pan + m.to.pan) / 2
            let midTilt = (m.from.tilt + m.to.tilt) / 2
            if let i = pointClusters.firstIndex(where: { g in
                let gp = g.map { ($0.from.pan + $0.to.pan) / 2 }.reduce(0, +) / g.count
                let gt = g.map { ($0.from.tilt + $0.to.tilt) / 2 }.reduce(0, +) / g.count
                return abs(midPan - gp) <= 1280 && abs(midTilt - gt) <= 960
            }) {
                pointClusters[i].append(m)
            } else {
                pointClusters.append([m])
            }
        }

        let points: [SpeedPoint] = pointClusters
            .filter { $0.count >= 2 || pointClusters.count <= 3 }
            .sorted { $0.count > $1.count }
            .prefix(8)
            .enumerated()
            .map { idx, g in
                let pan = g.map { ($0.from.pan + $0.to.pan) / 2 }.reduce(0, +) / g.count
                let tilt = g.map { ($0.from.tilt + $0.to.tilt) / 2 }.reduce(0, +) / g.count
                let meds = g.map(\.medianWidthsPerSecond).sorted()
                let peaks = g.map(\.peakWidthsPerSecond).sorted()
                let zooms = g.map(\.peakZoomRate).sorted()
                let liveMeds = g.filter { $0.onAir == true }.map(\.medianWidthsPerSecond).sorted()
                let offMeds = g.filter { $0.onAir != true }.map(\.medianWidthsPerSecond).sorted()
                return SpeedPoint(
                    id: "\(cam.key)-sp\(idx + 1)", pan: pan, tilt: tilt, moveCount: g.count,
                    medianWidthsPerSecond: meds[meds.count / 2],
                    peakWidthsPerSecond: peaks[peaks.count / 2],
                    onAirWidthsPerSecond: liveMeds.isEmpty ? nil : liveMeds[liveMeds.count / 2],
                    offAirWidthsPerSecond: offMeds.isEmpty ? nil : offMeds[offMeds.count / 2],
                    medianZoomRate: zooms[zooms.count / 2])
            }

        // Observe framing patience (deadband) from small follow/nudge moves when a person is visible.
        var startOffsets: [Double] = []
        var stopOffsets: [Double] = []
        for m in source where m.distanceWidths < 0.65 && abs(m.zoomDelta) < 600 {
            if let sStart = samples.min(by: { abs($0.t - m.start) < abs($1.t - m.start) }),
               abs(sStart.t - m.start) <= 0.6, let people = sStart.people, people.count == 1,
               let sEnd = samples.min(by: { abs($0.t - m.end) < abs($1.t - m.end) }),
               abs(sEnd.t - m.end) <= 0.6, let endPeople = sEnd.people, endPeople.count == 1 {
                let d0 = abs(people[0].x - 0.5)
                let d1 = abs(endPeople[0].x - 0.5)
                if d0 > d1 + 0.02 {
                    startOffsets.append(d0)
                    stopOffsets.append(d1)
                }
            }
        }
        let obsStart = startOffsets.count >= 3 ? startOffsets.sorted()[startOffsets.count / 2] : nil
        let obsStop = stopOffsets.count >= 3 ? stopOffsets.sorted()[stopOffsets.count / 2] : nil

        return CameraMotionProfile(
            camera: cam.key, onAir: onAir, offAir: offAir,
            nudges: nudges, reframes: reframes, repositions: repositions,
            byMode: byMode, atPoints: points,
            observedPanStart: obsStart, observedPanStop: obsStop)
    }

    // MARK: - Switcher / Director Insights

    static func directorInsight(rec: LearnRecording, cuts: [String: [Double]], findings: [LearnFinding],
                                usage: [LearnUsage]) -> DirectorInsight? {
        let all = cuts.flatMap { cam, ts in ts.map { (cam, $0) } }.sorted { $0.1 < $1.1 }
        guard !all.isEmpty else { return nil }

        var holdByMode: [ServiceMode: Int] = [:]
        for mode in ServiceMode.allCases where mode != .manual {
            var lives: [Double] = []
            for (i, c) in all.enumerated() where rec.mode(at: c.1) == mode {
                guard let next = all.dropFirst(i + 1).first(where: { $0.0 != c.0 }) else { continue }
                let weak = findings.contains { $0.weak && $0.camera == c.0 && $0.t == c.1 }
                if !weak { lives.append(next.1 - c.1) }
            }
            if lives.count >= 4 {
                let med = lives.sorted()[lives.count / 2]
                holdByMode[mode] = min(90, max(5, Int(med.rounded())))
            }
        }

        var cameraPref: [ServiceMode: [String: Double]] = [:]
        for mode in ServiceMode.allCases where mode != .manual {
            let modeUsage = usage.filter { $0.mode == mode && $0.liveSeconds > 0 }
            let totalLive = modeUsage.reduce(0) { $0 + $1.liveSeconds }
            guard totalLive >= 30 else { continue }
            var shares: [String: Double] = [:]
            for u in modeUsage { shares[u.camera] = u.liveSeconds / totalLive }
            cameraPref[mode] = shares
        }

        var transitions: [String: [String: Int]] = [:]
        for (a, b) in zip(all, all.dropFirst()) where a.0 != b.0 {
            transitions[a.0, default: [:]][b.0, default: 0] += 1
        }

        return DirectorInsight(holdByMode: holdByMode, cameraPreference: cameraPref,
                               transitions: transitions, totalCuts: all.count)
    }

    // MARK: - Helpers

    static func weightedInt(_ pairs: [(Double, Double)]) -> Int {
        let sumW = pairs.reduce(0) { $0 + $1.1 }
        guard sumW > 0 else { return 0 }
        return Int((pairs.reduce(0) { $0 + $1.0 * $1.1 } / sumW).rounded())
    }

    static func quantile(_ sorted: [Int], _ q: Double) -> Int {
        guard !sorted.isEmpty else { return 0 }
        let idx = max(0, min(sorted.count - 1, Int((Double(sorted.count - 1) * q).rounded())))
        return sorted[idx]
    }

    static func quantileDouble(_ sorted: [Double], _ q: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = max(0, min(sorted.count - 1, Int((Double(sorted.count - 1) * q).rounded())))
        return sorted[idx]
    }
}

private extension LearnInsights.SpatialSighting {
    var typicalZoomOrZoom: Int { zoom }
}
