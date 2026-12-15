import XCTest
@testable import SpotterCore

/// A pretend head that moves at the profile's step speeds, reacts a little late, and reports its
/// position a little late: roughly how the Marshall cameras behave on the network.
struct SimHead {
    var profile = CameraProfile.marshallCV630
    var position: [Double]
    var levels = [0, 0, 0]
    var pending: [(at: Double, levels: [Int])] = []
    var reactDelay = 0.08

    init(_ p: PTZPosition) { position = MovePlan.values(p) }

    mutating func command(_ l: [Int], at t: Double) { pending.append((t + reactDelay, l)) }

    mutating func advance(to t: Double, dt: Double) {
        while let first = pending.first, first.at <= t { levels = first.levels; pending.removeFirst() }
        for axis in CameraProfile.Axis.allCases {
            position[axis.rawValue] += profile.speed(axis, level: levels[axis.rawValue]) * dt
        }
    }

    var ptz: PTZPosition {
        PTZPosition(pan: Int(position[0].rounded()), tilt: Int(position[1].rounded()), zoom: Int(position[2].rounded()))
    }
}

final class MovePlanTests: XCTestCase {
    let profile = CameraProfile.marshallCV630

    func testPathStartsAndEndsStillAndArrivesOnTime() {
        let a = PTZPosition(pan: 0, tilt: 0, zoom: 4000), b = PTZPosition(pan: 3200, tilt: 0, zoom: 4000)
        let plan = MovePlan(from: a, to: b, seconds: 8, profile: profile)
        XCTAssertEqual(plan.seconds, 8, accuracy: 1e-9)
        XCTAssertEqual(plan.planned(at: 0).speed[0], 0, accuracy: 1e-9)
        XCTAssertEqual(plan.planned(at: 0).position[0], 0, accuracy: 1e-6)
        XCTAssertEqual(plan.planned(at: 8).position[0], 3200, accuracy: 1e-6)
        XCTAssertEqual(plan.planned(at: 8).speed[0], 0, accuracy: 1e-9)
        XCTAssertEqual(plan.planned(at: 4).position[0], 1600, accuracy: 1e-6, "symmetrical: halfway at half time")
        // Speed rises gently, holds, then falls: never above the peak, always forward.
        let speeds = stride(from: 0.0, through: 8, by: 0.1).map { plan.planned(at: $0).speed[0] }
        XCTAssertTrue(speeds.allSatisfy { $0 >= -1e-9 && $0 <= plan.axes[0].peak + 1e-9 })
        XCTAssertLessThan(speeds[3], speeds[15], "still easing in early on")
        // Positions are continuous (no jumps between the three parts).
        let pos = stride(from: 0.0, through: 8, by: 0.01).map { plan.planned(at: $0).position[0] }
        XCTAssertTrue(zip(pos, pos.dropFirst()).allSatisfy { abs($1 - $0) < plan.axes[0].peak * 0.011 })
    }

    func testDurationIsKeptWithinWhatTheCameraCanDo() {
        let a = PTZPosition(pan: 0, tilt: 0, zoom: 0), b = PTZPosition(pan: 1600, tilt: 0, zoom: 0)  // 10°
        let range = MovePlan.durationRange(from: a, to: b, profile: profile)
        // The slowest pan step (206 units/s) sets the longest: 1600 / (0.75 × 206) ≈ 10.4 s.
        XCTAssertEqual(range.upperBound, 1600 / (0.75 * 206), accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(range.lowerBound, 1)
        XCTAssertEqual(MovePlan(from: a, to: b, seconds: 60, profile: profile).seconds, range.upperBound, accuracy: 1e-9)
    }

    func testSmallZoomRunsAtItsSlowestInTheMiddleOfALongPan() {
        let a = PTZPosition(pan: 0, tilt: 0, zoom: 5000), b = PTZPosition(pan: 4800, tilt: 0, zoom: 6000)
        let plan = MovePlan(from: a, to: b, seconds: 20, profile: profile)
        XCTAssertEqual(plan.seconds, 20, accuracy: 1e-9)
        let zoom = plan.axes[2]
        XCTAssertLessThan(zoom.duration, 20)
        XCTAssertEqual(zoom.begin + zoom.duration / 2, 10, accuracy: 1e-9, "centred")
        XCTAssertEqual(zoom.peak, profile.slowest(.zoom), accuracy: 1e-6)
        XCTAssertEqual(plan.planned(at: 20).position[2], 6000, accuracy: 1e-6)
    }

    func testPicksTheNearestStepAndDoesNotFlickBetweenSteps() {
        XCTAssertEqual(profile.level(.pan, for: 0), 0)
        XCTAssertEqual(profile.level(.pan, for: 90), 0, "under half the slowest step: hold still")
        XCTAssertEqual(profile.level(.pan, for: 206), 1)
        XCTAssertEqual(profile.level(.pan, for: -320), -3)
        XCTAssertEqual(profile.level(.zoom, for: 1100), 3)
        XCTAssertEqual(profile.level(.pan, for: 290, current: 2), 2, "close enough to the current step: keep it")
        XCTAssertEqual(profile.level(.pan, for: 1_000_000), 14, "never above the top step used for moves")
    }
}

final class MovePlayerTests: XCTestCase {
    let profile = CameraProfile.marshallCV630

    /// Plays a plan on the pretend head; returns where it ended and when the player finished.
    func play(_ plan: MovePlan, head start: PTZPosition, readEvery: Double = 0.15) -> (end: PTZPosition, finishedAt: Double?, samples: [(Double, [Double])]) {
        var head = SimHead(start)
        var player = MovePlayer(plan: plan, profile: profile, startedAt: 0)
        var reading: (value: PTZPosition, at: Double)? = (start, 0)
        var lastRead = 0.0
        var samples: [(Double, [Double])] = []
        let dt = 1.0 / 15
        var t = 0.0
        while t < plan.seconds + 6 {
            if t - lastRead >= readEvery { reading = (head.ptz, t - 0.03); lastRead = t }
            switch player.step(now: t, reading: reading) {
            case let .drive(p, ti, z): head.command([p, ti, z], at: t)
            case .finished:
                head.command([0, 0, 0], at: t)
                for _ in 0..<5 { t += dt; head.advance(to: t, dt: dt) }
                return (head.ptz, t, samples)
            case .failed: return (head.ptz, nil, samples)
            }
            t += dt
            head.advance(to: t, dt: dt)
            samples.append((t, head.position))
        }
        return (head.ptz, nil, samples)
    }

    func testAPanArrivesOnTimeAndFollowsThePath() {
        let a = PTZPosition(pan: -2000, tilt: 100, zoom: 6000), b = PTZPosition(pan: 2000, tilt: 100, zoom: 6000)
        let plan = MovePlan(from: a, to: b, seconds: 12, profile: profile)
        let r = play(plan, head: a)
        XCTAssertNotNil(r.finishedAt)
        XCTAssertEqual(Double(r.end.pan), 2000, accuracy: 80)
        XCTAssertEqual(r.finishedAt!, 12, accuracy: 1.5, "finishes about on time")
        // Stays close to the planned path all the way (within about a degree).
        for (t, p) in r.samples where t <= 12 {
            XCTAssertEqual(p[0], plan.planned(at: t).position[0], accuracy: 200, "at \(t)s")
        }
    }

    func testAPushInWithAPanAndTiltArrivesTogether() {
        let a = PTZPosition(pan: 500, tilt: -300, zoom: 2000), b = PTZPosition(pan: -900, tilt: 200, zoom: 9000)
        let plan = MovePlan(from: a, to: b, seconds: 14, profile: profile)
        let r = play(plan, head: a)
        XCTAssertNotNil(r.finishedAt)
        XCTAssertEqual(Double(r.end.pan), -900, accuracy: 80)
        XCTAssertEqual(Double(r.end.tilt), 200, accuracy: 80)
        XCTAssertEqual(Double(r.end.zoom), 9000, accuracy: 160)
    }

    func testGivesUpWhenTheCameraDoesNotMove() {
        let a = PTZPosition(pan: 0, tilt: 0, zoom: 0), b = PTZPosition(pan: 3000, tilt: 0, zoom: 0)
        var player = MovePlayer(plan: MovePlan(from: a, to: b, seconds: 8, profile: profile), profile: profile, startedAt: 0)
        var out = MovePlayer.Output.drive(pan: 0, tilt: 0, zoom: 0)
        for k in 0..<300 {
            let t = Double(k) / 15
            out = player.step(now: t, reading: (a, t))
            if out == .failed { break }
        }
        XCTAssertEqual(out, .failed)
    }
}

final class MoveJobTests: XCTestCase {
    let start = PTZPosition(pan: -1600, tilt: 0, zoom: 4000)
    let end = PTZPosition(pan: 1600, tilt: 0, zoom: 4000)

    func inputs(_ now: Double, job: CameraJob, onAir: Bool = false, at p: PTZPosition?, move: SavedMove,
                paused: Bool = false, manual: Bool = false) -> OperatorBrain.Inputs {
        OperatorBrain.Inputs(now: now, dt: 1.0 / 15, job: job, onAir: onAir, tracks: [], fieldOfView: 0.5,
                             moves: [move.id: move], manualHold: manual, paused: paused,
                             position: p.map { ($0, now) })
    }

    func testWhenLiveWaitsAtTheStartThenPlaysWhenTakenLive() {
        let move = SavedMove(name: "Pan band", start: start, end: end, seconds: 10)
        let job = CameraJob.move(move.id, start: .whenLive)
        var brain = OperatorBrain()
        // Off air, away from the start: glides to the start.
        var (action, status) = brain.step(inputs(0, job: job, at: PTZPosition(pan: 0, tilt: 500, zoom: 0), move: move))
        XCTAssertEqual(action, .glide(start, speed: brain.glideSpeed))
        XCTAssertTrue(brain.isMovingToShot, "not ready to take live while heading to the start")
        // Arrives: waits.
        (action, status) = brain.step(inputs(1, job: job, at: start, move: move))
        XCTAssertEqual(action, .none)
        XCTAssertTrue(status.text.contains("Ready at the start"))
        XCTAssertFalse(brain.isMovingToShot)
        // Taken live: plays.
        _ = brain.step(inputs(2, job: job, onAir: true, at: start, move: move))
        (action, status) = brain.step(inputs(4, job: job, onAir: true, at: start, move: move))
        guard case .driveLevels(let pan, _, _) = action else { return XCTFail("expected the move to drive, got \(action)") }
        XCTAssertGreaterThan(pan, 0)
        XCTAssertTrue(status.text.contains("Playing"))
        // Off air again: stops and heads back to the start for next time.
        (action, _) = brain.step(inputs(5, job: job, onAir: false, at: PTZPosition(pan: -900, tilt: 0, zoom: 4000), move: move))
        XCTAssertEqual(action, .stop)
        (action, _) = brain.step(inputs(5.1, job: job, onAir: false, at: PTZPosition(pan: -900, tilt: 0, zoom: 4000), move: move))
        XCTAssertEqual(action, .glide(start, speed: brain.glideSpeed))
    }

    func testNeverJumpsALiveCameraToTheStart() {
        let move = SavedMove(name: "Push", start: start, end: end, seconds: 10)
        let job = CameraJob.move(move.id, start: .rightAway)
        var brain = OperatorBrain()
        let here = PTZPosition(pan: 0, tilt: 0, zoom: 4000)
        let (action, status) = brain.step(inputs(0, job: job, onAir: true, at: here, move: move))
        if case .glide = action { XCTFail("must not glide while live") }
        guard case .driveLevels(let pan, _, _) = action else {
            // The first tick may be too early in the ease to move yet; the next must drive.
            let (next, _) = brain.step(inputs(2, job: job, onAir: true, at: here, move: move))
            guard case .driveLevels(let p2, _, _) = next else { return XCTFail("expected a smooth move from here, got \(next)") }
            XCTAssertGreaterThan(p2, 0, "plays from where it is toward the end")
            return
        }
        XCTAssertGreaterThanOrEqual(pan, 0)
        XCTAssertTrue(status.text.contains("Playing"))
    }

    /// Runs a brain + pretend head together for a while.
    func run(_ brain: inout OperatorBrain, job: CameraJob, move: SavedMove, head: inout SimHead,
             from t0: Double, seconds: Double, onAir: (Double) -> Bool) -> [String] {
        var statuses: [String] = []
        let dt = 1.0 / 15
        var t = t0
        while t < t0 + seconds {
            let (action, status) = brain.step(inputs(t, job: job, onAir: onAir(t), at: head.ptz, move: move))
            statuses.append(status.text)
            switch action {
            case let .driveLevels(p, ti, z): head.command([p, ti, z], at: t)
            case .stop: head.command([0, 0, 0], at: t)
            case .glide(let p, _): head.position = MovePlan.values(p); head.levels = [0, 0, 0]  // glides are the camera's own
            default: break
            }
            t += dt
            head.advance(to: t, dt: dt)
        }
        return statuses
    }

    func testEndings() {
        // Hold: stays at the end.
        var move = SavedMove(name: "Pan", start: start, end: end, seconds: 8, ending: .hold)
        var brain = OperatorBrain(), head = SimHead(start)
        var s = run(&brain, job: .move(move.id, start: .rightAway), move: move, head: &head, from: 0, seconds: 20) { _ in true }
        XCTAssertEqual(Double(head.ptz.pan), 1600, accuracy: 80)
        XCTAssertTrue(s.last!.contains("Holding the end"))

        // Back and forth: returns toward the start after resting at the end.
        move = SavedMove(id: move.id, name: "Pan", start: start, end: end, seconds: 8, ending: .backAndForth)
        brain = OperatorBrain(); head = SimHead(start)
        s = run(&brain, job: .move(move.id, start: .rightAway), move: move, head: &head, from: 0, seconds: 21) { _ in true }
        XCTAssertEqual(Double(head.ptz.pan), -1600, accuracy: 80, "back at the start after the return trip")

        // Start over while live: holds at the end instead of jumping back.
        move = SavedMove(id: move.id, name: "Pan", start: start, end: end, seconds: 8, ending: .startOver)
        brain = OperatorBrain(); head = SimHead(start)
        s = run(&brain, job: .move(move.id, start: .rightAway), move: move, head: &head, from: 0, seconds: 20) { _ in true }
        XCTAssertEqual(Double(head.ptz.pan), 1600, accuracy: 80)
        XCTAssertTrue(s.last!.contains("while live"))
        // …and once off air it goes back to the start and plays again.
        s = run(&brain, job: .move(move.id, start: .rightAway), move: move, head: &head, from: 20, seconds: 4) { _ in false }
        XCTAssertTrue(s.contains { $0.contains("Playing") || $0.contains("Going to the start") })
    }

    func testJoystickPauseAndJobChangeStopAMove() {
        let move = SavedMove(name: "Pan", start: start, end: end, seconds: 8)
        let job = CameraJob.move(move.id, start: .rightAway)
        var brain = OperatorBrain(), head = SimHead(start)
        _ = run(&brain, job: job, move: move, head: &head, from: 0, seconds: 3) { _ in true }
        XCTAssertTrue(brain.isRunningMove)
        var b2 = brain
        XCTAssertEqual(b2.step(inputs(3, job: job, onAir: true, at: head.ptz, move: move, paused: true)).0, .stop)
        XCTAssertFalse(b2.isRunningMove)
        b2 = brain
        _ = b2.step(inputs(3, job: job, onAir: true, at: head.ptz, move: move, manual: true))
        XCTAssertFalse(b2.isRunningMove)
        b2 = brain
        XCTAssertEqual(b2.step(inputs(3, job: .stayPut, onAir: true, at: head.ptz, move: move)).0, .stop)
    }

    func testOldSettingsLoadWithNoMovesAndMovesRoundTrip() throws {
        let old = #"{"cameras":[{"name":"Cam","shots":[]}]}"#
        let s = try JSONDecoder().decode(SpotterSettings.self, from: Data(old.utf8))
        XCTAssertEqual(s.cameras.first?.moves, [])
        var cam = CameraConfig(name: "Cam")
        let move = SavedMove(name: "Pan", start: start, end: end, seconds: 12, ending: .backAndForth)
        cam.moves = [move]
        var settings = SpotterSettings(cameras: [cam])
        settings.setJob(.move(move.id, start: .whenLive), mode: .worship, camera: cam.id)
        let back = try JSONDecoder().decode(SpotterSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(back.cameras.first?.moves, [move])
        XCTAssertEqual(back.job(for: .worship, camera: back.cameras[0]), .move(move.id, start: .whenLive))
    }
}
