import CoreGraphics
import Foundation
import XCTest
@testable import SpotterCore

final class LearnInsightsTests: XCTestCase {
    private let cam = "A", other = "B"
    private let home = PTZPosition(pan: 0, tilt: 0, zoom: 2000)

    private func samples(_ camera: String, from t0: Double,
                         _ steps: [(seconds: Double, to: PTZPosition, onAir: Bool?, eased: Bool, mode: ServiceMode?, people: [LearnPerson]?)],
                         start: PTZPosition) -> [LearnSample] {
        var out: [LearnSample] = []
        var t = t0, p = start
        for step in steps {
            let n = max(1, Int(step.seconds * 4))
            for i in 1...n {
                let f = Double(i) / Double(n)
                let g = step.eased ? (1 - cos(f * .pi)) / 2 : f
                let q = PTZPosition(pan: p.pan + Int(Double(step.to.pan - p.pan) * g),
                                    tilt: p.tilt + Int(Double(step.to.tilt - p.tilt) * g),
                                    zoom: p.zoom + Int(Double(step.to.zoom - p.zoom) * g))
                out.append(LearnSample(t: t + Double(i) * 0.25, camera: camera, position: q,
                                       onAir: step.onAir, mode: step.mode, people: step.people))
            }
            t += Double(n) * 0.25
            p = step.to
        }
        return out
    }

    // MARK: - Action Hotspots & Bounds & Stage Inference

    func testLearnsActionHotspotRoamAndStageBoundsFromPersonObservations() {
        // Camera sits near 0 pan, 0 tilt, zoom 0 (widest ~60 deg = 9600 units).
        // Speaker paces around center stage (x from 0.41 to 0.59 -> ~ -864 to +864 pan).
        let leftPerson = [LearnPerson(x: 0.41, y: 0.40, bottom: 0.65, height: 0.35, torso: 0.14, facing: 0.6, speed: 0.08)]
        let rightPerson = [LearnPerson(x: 0.59, y: 0.40, bottom: 0.65, height: 0.35, torso: 0.14, facing: -0.6, speed: 0.08)]
        let centerPerson = [LearnPerson(x: 0.50, y: 0.40, bottom: 0.65, height: 0.35, torso: 0.14, facing: 0.0, speed: 0.01)]
        let wide = PTZPosition(pan: 0, tilt: 0, zoom: 0)
        let ss = samples(cam, from: 0, [
            (6, wide, true, false, .preaching, leftPerson),
            (6, wide, true, false, .preaching, centerPerson),
            (6, wide, true, false, .preaching, rightPerson),
        ], start: wide)
        let info = LearnSessionInfo(kind: .service, started: Date(), cameras: [LearnCamera(key: cam, name: "Center")])
        let rec = LearnRecording(info: info, samples: ss)
        let r = LearnAnalyzer.analyze(rec, readings: [:])

        XCTAssertFalse(r.actionHotspots.isEmpty)
        let spot = r.actionHotspots[0]
        XCTAssertEqual(spot.pan, 0, accuracy: 400)
        XCTAssertGreaterThan(spot.panSpan, 1400)
        XCTAssertGreaterThan(spot.roamBodyHeights, 1.5)

        let bounds = r.bounds[cam]
        XCTAssertNotNil(bounds?.inferredStage)
        if let st = bounds?.inferredStage {
            XCTAssertLessThan(min(st.panLeft, st.panRight), -800)
            XCTAssertGreaterThan(max(st.panLeft, st.panRight), 800)
            // Waist at bottom=0.65 -> (0.5 - 0.65) * 5400 = -810, minus 160 margin = -970.
            XCTAssertLessThan(st.tiltFloor, -700)
        }
    }

    func testLearnsDefaultReturnPositionAcrossVisits() {
        let wideHome = PTZPosition(pan: 0, tilt: 0, zoom: 1000)
        let pulpit = PTZPosition(pan: 2400, tilt: 150, zoom: 8000)
        let piano = PTZPosition(pan: -3200, tilt: -100, zoom: 6000)
        let ss = samples(cam, from: 0, [
            (10, wideHome, false, false, .worship, nil),
            (3, pulpit, false, true, .worship, nil),
            (12, pulpit, true, false, .worship, nil),
            (3, wideHome, false, true, .worship, nil),
            (10, wideHome, false, false, .worship, nil),
            (3, piano, false, true, .worship, nil),
            (12, piano, true, false, .worship, nil),
            (3, wideHome, false, true, .worship, nil),
            (10, wideHome, false, false, .worship, nil),
        ], start: wideHome)
        let info = LearnSessionInfo(kind: .service, started: Date(), cameras: [LearnCamera(key: cam, name: "Center")])
        let r = LearnAnalyzer.analyze(LearnRecording(info: info, samples: ss), readings: [:])

        let def = r.defaults.first { $0.camera == cam && $0.mode == nil }
        XCTAssertNotNil(def)
        XCTAssertEqual(def?.visits, 3)
        XCTAssertEqual(def?.position.pan ?? 999, wideHome.pan, accuracy: 200)
        XCTAssertGreaterThan(def?.postMoveLandings ?? 0, 0)
        XCTAssertGreaterThan(def?.confidence ?? 0, 0.5)
    }

    func testLearnsSpeedsAtDifferentPointsAndOnAirVsOffAir() {
        // Near left (-3000): slow on-air moves (~0.2 widths/s).
        // Near right (+3000): faster off-air repositions (~0.9 widths/s).
        let leftA = PTZPosition(pan: -3400, tilt: 0, zoom: 0)
        let leftB = PTZPosition(pan: -2200, tilt: 0, zoom: 0) // 1200 units = 0.125 widths
        let rightA = PTZPosition(pan: 2000, tilt: 0, zoom: 0)
        let rightB = PTZPosition(pan: 6800, tilt: 0, zoom: 0) // 4800 units = 0.5 widths

        let ss = samples(cam, from: 0, [
            (4, leftA, true, false, .preaching, nil),
            (2, leftB, true, true, .preaching, nil),
            (4, leftB, true, false, .preaching, nil),
            (2, leftA, true, true, .preaching, nil),
            (4, leftA, true, false, .preaching, nil),
            (3, rightA, false, true, .worship, nil),
            (4, rightA, false, false, .worship, nil),
            (1.5, rightB, false, true, .worship, nil),
            (4, rightB, false, false, .worship, nil),
            (1.5, rightA, false, true, .worship, nil),
            (4, rightA, false, false, .worship, nil),
        ], start: leftA)

        let info = LearnSessionInfo(kind: .service, started: Date(), cameras: [LearnCamera(key: cam, name: "Center")])
        let r = LearnAnalyzer.analyze(LearnRecording(info: info, samples: ss), readings: [:])

        let mp = r.motionProfiles[cam]
        XCTAssertNotNil(mp)
        XCTAssertNotNil(mp?.onAir)
        XCTAssertNotNil(mp?.offAir)
        XCTAssertLessThan(mp!.onAir!.medianWidthsPerSecond, mp!.offAir!.medianWidthsPerSecond)
        XCTAssertGreaterThanOrEqual(mp!.atPoints.count, 2)

        let leftPoint = mp!.atPoints.min { abs($0.pan - (-2800)) < abs($1.pan - (-2800)) }!
        let rightPoint = mp!.atPoints.min { abs($0.pan - 4400) < abs($1.pan - 4400) }!
        XCTAssertLessThan(leftPoint.medianWidthsPerSecond, rightPoint.medianWidthsPerSecond)
    }

    // MARK: - Multi-Session Cumulative Memory

    func testCumulativeMemoryAccumulatesAcrossShortSessions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mem-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LearnedStore(url: dir.appendingPathComponent("memory.json"))
        var mem = store.load()
        XCTAssertTrue(mem.sessions.isEmpty)

        // Two short sessions (2 shots + 70 s each) neither enough on its own, combined >= 3 shots & >= 120 s.
        for i in 1...2 {
            let d = HoldFramingDigest(camera: cam, mode: .preaching, size: .cowboy, headroom: .more,
                                      meanX: 0.63, spreadX: 0.02, count: 2, seconds: 70)
            let spot = ActionHotspot(id: "a1", camera: cam, pan: 500, tilt: 100, typicalZoom: 6000,
                                     panSpan: 800, tiltSpan: 200, seconds: 70, sightings: 10, modes: [.preaching], roamBodyHeights: 1.5)
            let digest = LearnedSessionDigest(
                sessionKey: "s\(i)", date: Date(timeIntervalSince1970: Double(i) * 86400), kind: .quiet,
                actionHotspots: [spot], holdDigests: [d], worshipHold: i == 1 ? 10 : 12, worshipCuts: 4)
            mem.ingest(digest)
        }
        store.save(mem)
        let loaded = store.load()
        let advice = loaded.framingAdvice(for: cam, mode: .preaching)
        XCTAssertEqual(advice?.size, .cowboy)
        XCTAssertEqual(advice?.framing.headroom, .more)
        XCTAssertEqual(advice?.framing.placement, .rightThird)
        XCTAssertEqual(loaded.hotspots(for: cam).count, 1)
        XCTAssertEqual(loaded.worshipHoldSeconds(), 11)
    }

    // MARK: - Adoption & Undo for Bounds, Stage, Idle Shot, Motion, Director

    func testAdoptsAndUndoesBoundsStageIdleShotMotionAndDirector() {
        let camCfg = CameraConfig(name: "Center", host: "10.0.0.1", switcherInput: 1)
        let cam2 = CameraConfig(name: "Left", host: "10.0.0.2", switcherInput: 2)
        let key = camCfg.id.uuidString
        var s = SpotterSettings(cameras: [camCfg, cam2], jobs: [:], switcher: SwitcherConfig(), mode: .preaching)
        s.setJob(.follow(.medium), mode: .preaching, camera: camCfg.id)

        let bounds = CameraBounds(
            panMin: -2000, panMax: 2000, workingPanMin: -1600, workingPanMax: 1600,
            tiltMin: -500, tiltMax: 500, workingTiltMin: -400, workingTiltMax: 400,
            zoomMin: 1000, zoomMax: 10000, workingZoomMin: 1500, workingZoomMax: 9000,
            inferredStage: PinnedStage(panLeft: -1800, panRight: 1800, tiltFloor: -300),
            sampleCount: 80)
        let def = DefaultPosition(id: "d1", camera: key, mode: nil, position: PTZPosition(pan: 0, tilt: 0, zoom: 1500),
                                  visits: 3, seconds: 120, offAirSeconds: 80, postMoveLandings: 2,
                                  reading: ShotReading(size: .wide, people: 1), confidence: 0.75)
        let mp = CameraMotionProfile(
            camera: key,
            onAir: SpeedStats(count: 4, medianWidthsPerSecond: 0.22, p75WidthsPerSecond: 0.28, peakWidthsPerSecond: 0.34, medianZoomRate: 0.10, meanEaseScore: 0.85),
            offAir: SpeedStats(count: 4, medianWidthsPerSecond: 0.60, p75WidthsPerSecond: 0.70, peakWidthsPerSecond: 0.85, medianZoomRate: 0.20, meanEaseScore: 0.75),
            atPoints: [
                SpeedPoint(id: "p1", pan: -1200, tilt: 0, moveCount: 3, medianWidthsPerSecond: 0.15, peakWidthsPerSecond: 0.22, onAirWidthsPerSecond: 0.15, medianZoomRate: 0.05),
                SpeedPoint(id: "p2", pan: 1200, tilt: 0, moveCount: 3, medianWidthsPerSecond: 0.30, peakWidthsPerSecond: 0.40, onAirWidthsPerSecond: 0.28, medianZoomRate: 0.10),
            ],
            observedPanStart: 0.14)
        let dir = DirectorInsight(
            holdByMode: [.worship: 12, .invitation: 20],
            cameraPreference: [.worship: [key: 0.65, cam2.id.uuidString: 0.35]],
            transitions: [key: [cam2.id.uuidString: 4]],
            totalCuts: 8)
        let hotspot = ActionHotspot(id: "a1", camera: key, pan: 200, tilt: 50, typicalZoom: 5000,
                                    panSpan: 900, tiltSpan: 200, seconds: 120, sightings: 20, modes: [.preaching], roamBodyHeights: 1.8)

        let result = LearnResult(
            info: LearnSessionInfo(kind: .service, started: Date(), cameras: s.cameras.map(LearnCamera.init)),
            knowsOnAir: true, start: 0, end: 600, findings: [], styles: [], moveStyles: [], framing: [],
            worshipHold: 12, jobs: [], usage: [], holds: [], moves: [],
            actionHotspots: [hotspot], bounds: [key: bounds], defaults: [def],
            motionProfiles: [key: mp], directorInsight: dir)

        let changes = LearnAdoption.plan(result, settings: s)
        XCTAssertTrue(changes.contains { if case .stageZone = $0.what { return true }; return false })
        XCTAssertTrue(changes.contains { if case .idleShot = $0.what { return true }; return false })
        XCTAssertTrue(changes.contains { if case .operatingBounds = $0.what { return true }; return false })
        XCTAssertTrue(changes.contains { if case .motionTuning = $0.what { return true }; return false })
        XCTAssertTrue(changes.contains { if case .directorPreferences = $0.what { return true }; return false })

        var applied = s
        for c in changes { XCTAssertTrue(LearnAdoption.apply(c, to: &applied)) }
        XCTAssertNotNil(applied.cameras[0].stageZone?.pinned)
        XCTAssertNotNil(applied.cameras[0].idleShotID)
        XCTAssertEqual(applied.cameras[0].shots.count, 1)
        XCTAssertNotNil(applied.cameras[0].operatingBounds)
        XCTAssertNotNil(applied.cameras[0].learnedMotion)
        XCTAssertEqual(applied.cameras[0].learnedMotion?.actionPan, 200)
        XCTAssertFalse(applied.cameras[0].learnedMotion?.speedZones.isEmpty ?? true)
        XCTAssertNotNil(applied.directorPreferences)
        XCTAssertEqual(applied.directorPreferences?.modeHoldSeconds["invitation"], 20)

        let report = LearnReport.make(result, changes: changes)
        XCTAssertTrue(report.direct.contains("ROOM, BOUNDS & DEFAULTS"))
        XCTAssertTrue(report.direct.contains("MOVEMENT & SPEED PROFILE"))

        var undone = applied
        for c in changes { XCTAssertTrue(LearnAdoption.undo(c, in: &undone)) }
        XCTAssertEqual(undone, s)
    }

    // MARK: - OperatorBrain & AutoDirector Integration

    func testBrainRespectsLearnedBoundsUnlessTargetIsManuallyTapped() {
        var brain = OperatorBrain()
        let bounds = CameraBoundsConfig(panMin: -1000, panMax: 1000, tiltMin: -500, tiltMax: 500, zoomMin: 1000, zoomMax: 9000)
        // Person far to the right, while camera is already at panMax (1000): auto-follow stops panning right.
        let tr = Track(id: 1, box: CGRect(x: 0.78, y: 0.2, width: 0.2, height: 0.4),
                       velocity: .zero, firstSeen: 0, lastSeen: 5, hits: 10)
        let inputs = OperatorBrain.Inputs(
            now: 5, dt: 1.0 / 15, job: .follow(.medium), onAir: false, tracks: [tr], fieldOfView: 0.5,
            position: (PTZPosition(pan: 1000, tilt: 0, zoom: 5000), 5.0),
            operatingBounds: bounds)
        let (action, _) = brain.step(inputs)
        if case .drive(let cmd) = action {
            XCTAssertEqual(cmd.pan, 0, accuracy: 1e-6, "auto follow should not drive past learned panMax")
        } else {
            XCTFail("expected drive command")
        }

        // If a volunteer explicitly taps that person, bounds yield to the volunteer's pick.
        brain.tap(1)
        let (manualAction, _) = brain.step(inputs)
        if case .drive(let cmd2) = manualAction {
            XCTAssertGreaterThan(cmd2.pan, 0, "tapped person overrides learned bounds")
        } else {
            XCTFail("expected drive command")
        }
    }

    func testBrainUsesLearnedMotionSpeedZonesAndGlideSpeed() {
        var brain = OperatorBrain()
        let motion = LearnedMotionConfig(
            onAirMaxSpeed: 0.28,
            relaxedMaxSpeed: 0.65,
            glideSpeed: 0.52,
            speedZones: [LearnedSpeedZone(pan: 0, radius: 1000, speedScale: 0.6)])
        let shot = SavedShot(name: "Pulpit", position: PTZPosition(pan: 500, tilt: 0, zoom: 4000))
        let (glideAction, _) = brain.step(OperatorBrain.Inputs(
            now: 1, dt: 1.0 / 15, job: .holdShot(shot.id), onAir: false, tracks: [], fieldOfView: 1,
            shots: [shot.id: shot], learnedMotion: motion))
        if case .glide(_, let speed) = glideAction {
            XCTAssertEqual(speed, 0.52, accuracy: 1e-6)
        } else {
            XCTFail("expected glide with learned speed")
        }

        var slowBrain = OperatorBrain()
        var fastBrain = OperatorBrain()
        var slowPan = 0.0, fastPan = 0.0
        for step in 0..<45 {
            let t = 5.0 + Double(step) / 15.0
            let tr = Track(id: 1, box: CGRect(x: 0.70, y: 0.2, width: 0.2, height: 0.4),
                           velocity: .zero, firstSeen: 0, lastSeen: t, hits: 10 + step)
            if case .drive(let c) = slowBrain.step(OperatorBrain.Inputs(
                now: t, dt: 1.0 / 15, job: .follow(.medium), onAir: true, tracks: [tr], fieldOfView: 0.5,
                position: (PTZPosition(pan: 0, tilt: 0, zoom: 5000), t), learnedMotion: motion)).0 {
                slowPan = c.pan
            }
            if case .drive(let c) = fastBrain.step(OperatorBrain.Inputs(
                now: t, dt: 1.0 / 15, job: .follow(.medium), onAir: true, tracks: [tr], fieldOfView: 0.5,
                position: (PTZPosition(pan: 3000, tilt: 0, zoom: 5000), t), learnedMotion: motion)).0 {
                fastPan = c.pan
            }
        }
        XCTAssertGreaterThan(fastPan, 0.05)
        XCTAssertLessThan(slowPan, fastPan, "speed zone near pan=0 should make on-air speed gentler")

        // Mode-specific speed scaling (e.g., slower in worship than announcements).
        let modeMotion = LearnedMotionConfig(onAirMaxSpeed: 0.30, modeSpeedScales: ["worship": 0.70, "announcements": 1.20])
        var worshipBrain = OperatorBrain()
        var annBrain = OperatorBrain()
        var worshipPan = 0.0, annPan = 0.0
        for step in 0..<45 {
            let t = 5.0 + Double(step) / 15.0
            let tr = Track(id: 1, box: CGRect(x: 0.70, y: 0.2, width: 0.2, height: 0.4),
                           velocity: .zero, firstSeen: 0, lastSeen: t, hits: 10 + step)
            if case .drive(let c) = worshipBrain.step(OperatorBrain.Inputs(
                now: t, dt: 1.0 / 15, job: .follow(.medium), onAir: true, tracks: [tr], fieldOfView: 0.5,
                position: (PTZPosition(pan: 0, tilt: 0, zoom: 5000), t), learnedMotion: modeMotion, serviceMode: .worship)).0 {
                worshipPan = c.pan
            }
            if case .drive(let c) = annBrain.step(OperatorBrain.Inputs(
                now: t, dt: 1.0 / 15, job: .follow(.medium), onAir: true, tracks: [tr], fieldOfView: 0.5,
                position: (PTZPosition(pan: 0, tilt: 0, zoom: 5000), t), learnedMotion: modeMotion, serviceMode: .announcements)).0 {
                annPan = c.pan
            }
        }
        XCTAssertLessThan(worshipPan, annPan)
    }

    func testAutoDirectorUsesLearnedWeightsTransitionsAndModeHolds() {
        var dir = AutoDirector(holdSeconds: 16)
        dir.learnedWeights = [1: 0, 2: 8]
        dir.transitionWeights = [3: [2: 6]]
        dir.modeHoldSeconds = [.invitation: 24]

        let c1 = AutoDirector.Candidate(input: 1, onAir: false, hasFreshVideo: true, isMovingToShot: false,
                                        isReady: true, hasTarget: false, job: .holdShot(UUID()))
        let c2 = AutoDirector.Candidate(input: 2, onAir: false, hasFreshVideo: true, isMovingToShot: false,
                                        isReady: true, hasTarget: false, job: .holdShot(UUID()))
        let c3 = AutoDirector.Candidate(input: 3, onAir: true, hasFreshVideo: true, isMovingToShot: false,
                                        isReady: true, hasTarget: false, job: .holdShot(UUID()))

        let d1 = dir.step(now: 0, mode: .invitation, autoTakeEnabled: true, autoTakeModes: [.worship, .invitation],
                          candidates: [c1, c2, c3])
        XCTAssertEqual(d1.suggestedInput, 2, "learned weight + transition from input 3 favors input 2")
        XCTAssertFalse(d1.shouldAutoTake)

        // At 18 s (past default 16 s, but before learned invitation hold 24 s), still waits.
        let d2 = dir.step(now: 18, mode: .invitation, autoTakeEnabled: true, autoTakeModes: [.worship, .invitation],
                          candidates: [c1, c2, c3])
        XCTAssertFalse(d2.shouldAutoTake)

        // Past 24 s, takes input 2.
        let d3 = dir.step(now: 25, mode: .invitation, autoTakeEnabled: true, autoTakeModes: [.worship, .invitation],
                          candidates: [c1, c2, c3])
        XCTAssertTrue(d3.shouldAutoTake)
    }

    func testOlderResultAndSettingsDecodeForgivingly() throws {
        let oldResult = """
        {"info":{"kind":"service","started":0,"cameras":[],"worshipHoldSeconds":16},
         "knowsOnAir":false,"start":0,"end":10,"findings":[],"styles":[],"moveStyles":[],
         "framing":[],"jobs":[],"usage":[],"holds":[],"moves":[
           {"camera":"A","start":0,"end":2,"from":{"pan":0,"tilt":0,"zoom":0},"to":{"pan":100,"tilt":0,"zoom":0},
            "peakWidthsPerSecond":0.2,"peakDegreesPerSecond":1.0,"peakZoomRate":0.0,"eased":true}
         ]}
        """
        let decoded = try JSONDecoder().decode(LearnResult.self, from: Data(oldResult.utf8))
        XCTAssertTrue(decoded.actionHotspots.isEmpty)
        XCTAssertTrue(decoded.bounds.isEmpty)
        XCTAssertEqual(decoded.moves.count, 1)
        XCTAssertEqual(decoded.moves[0].medianWidthsPerSecond, 0.14, accuracy: 1e-6)

        let oldSettings = try JSONDecoder().decode(SpotterSettings.self, from: Data(#"{"cameras":[{"name":"Cam 1"}]}"#.utf8))
        XCTAssertNil(oldSettings.directorPreferences)
        XCTAssertNil(oldSettings.cameras[0].operatingBounds)
        XCTAssertNil(oldSettings.cameras[0].learnedMotion)
    }
}
