import CoreGraphics
import XCTest
@testable import SpotterCore

final class SCurveTests: XCTestCase {
    /// Speeds over time when asked to go from still to `target`.
    func run(_ target: Double, maxPush: Double = 1.8, smoothness: Double = 6, seconds: Double = 3,
             from axis: SCurveAxis = SCurveAxis()) -> [Double] {
        var a = axis
        return stride(from: 0.0, to: seconds, by: 1.0 / 15).map { _ in
            a.step(toward: target, maxPush: maxPush, smoothness: smoothness, dt: 1.0 / 15)
        }
    }

    func testStartsSoftlyThenBuildsThenArrives() {
        let v = run(1)
        XCTAssertLessThan(v[0], 0.03, "the very first moment should barely move")
        XCTAssertEqual(v.last!, 1, accuracy: 1e-9)
        XCTAssertTrue(zip(v, v.dropFirst()).allSatisfy { $0 <= $1 + 1e-12 }, "never backs off on the way up")
        XCTAssertTrue(v.allSatisfy { $0 <= 1 + 1e-9 }, "never overshoots the speed")
        // An S: speed changes slowly at the start, fastest in the middle, slowly again at the end.
        let changes = zip(v, v.dropFirst()).map { $1 - $0 }
        let peak = changes.firstIndex(of: changes.max()!)!
        XCTAssertGreaterThan(peak, 1)
        XCTAssertGreaterThan(changes[peak], changes[0] * 2)
        let lastMoving = changes.lastIndex { $0 > 1e-9 }!
        XCTAssertLessThan(changes[lastMoving - 1], changes[peak])
    }

    func testPushChangesGraduallyWhichIsWhatRemovesTheJolt() {
        var a = SCurveAxis()
        var lastPush = 0.0
        for _ in 0..<60 {
            _ = a.step(toward: 0.8, maxPush: 1.8, smoothness: 6, dt: 1.0 / 15)
            if a.push != 0 { XCTAssertLessThanOrEqual(abs(a.push - lastPush), 6.0 / 15 + 1e-9) }
            lastPush = a.push
        }
    }

    func testEasesToAStopAndReversesSmoothly() {
        var a = SCurveAxis()
        for _ in 0..<45 { _ = a.step(toward: 0.6, maxPush: 1.8, smoothness: 6, dt: 1.0 / 15) }
        var v: [Double] = []
        for _ in 0..<60 { v.append(a.step(toward: -0.6, maxPush: 1.8, smoothness: 6, dt: 1.0 / 15)) }
        XCTAssertEqual(v.last!, -0.6, accuracy: 1e-9)
        XCTAssertGreaterThan(v[0], 0.55, "doesn't slam into reverse")
        XCTAssertTrue(zip(v, v.dropFirst()).allSatisfy { $0 >= $1 - 1e-12 })
    }

    func testStopsCompletely() {
        var a = SCurveAxis()
        for _ in 0..<30 { _ = a.step(toward: 0.5, maxPush: 1.8, smoothness: 6, dt: 1.0 / 15) }
        for _ in 0..<45 { _ = a.step(toward: 0, maxPush: 1.8, smoothness: 6, dt: 1.0 / 15) }
        XCTAssertEqual(a.speed, 0)
        XCTAssertEqual(a.push, 0)
    }

    func testOnAirIsGentlerThanOffAir() {
        let off = run(0.45, maxPush: FramingStyle.relaxed.acceleration, smoothness: FramingStyle.relaxed.smoothness)
        let on = run(0.45, maxPush: FramingStyle.onAir.acceleration, smoothness: FramingStyle.onAir.smoothness)
        XCTAssertLessThan(on[5], off[5])
    }
}

final class ActivityTests: XCTestCase {
    /// A person whose upper body is 0.3 of the picture high, with the camera fixed on fully wide.
    func feed(_ meter: inout SpeakerActivity, from t0: Double, seconds: Double, x: (Double) -> Double) {
        for t in stride(from: t0, to: t0 + seconds, by: 0.7) {
            meter.add(at: t, stageX: x(t), body: 0.3 * 9 / 16)
        }
    }

    func testStandingStillRoamsLittle() {
        var m = SpeakerActivity()
        feed(&m, from: 0, seconds: 15) { 0.5 + 0.01 * sin($0) }
        XCTAssertLessThan(m.roam(over: 15, now: 15)!, 0.5)
    }

    func testPacingRoamsALot() {
        var m = SpeakerActivity()
        feed(&m, from: 0, seconds: 15) { 0.5 + 0.35 * sin($0 * 2 * .pi / 8) }
        XCTAssertGreaterThan(m.roam(over: 15, now: 15)!, 3)
    }

    func testNeedsEnoughToJudge() {
        var m = SpeakerActivity()
        feed(&m, from: 0, seconds: 1.5) { $0 }
        XCTAssertNil(m.roam(over: 15, now: 1.5))
    }

    func testOneWildReadingDoesNotCount() {
        var m = SpeakerActivity()
        feed(&m, from: 0, seconds: 15) { _ in 0.5 }
        m.add(at: 15, stageX: 3, body: 0.3 * 9 / 16)
        XCTAssertLessThan(m.roam(over: 15, now: 15)!, 0.5)
    }

    func testWidensForAPacerAndTightensSlowlyOnceCalm() {
        var m = SpeakerActivity()
        var w = AdaptiveWidening()
        var t = 0.0
        while t < 20 {  // pacing
            m.add(at: t, stageX: 0.5 + 0.35 * sin(t * 2 * .pi / 8), body: 0.3 * 9 / 16)
            w.update(m, now: t)
            t += 0.7
        }
        XCTAssertGreaterThanOrEqual(w.extra, 1)
        var tightenedAt: Double?
        let calmFrom = t
        while t < 60 {  // standing still
            m.add(at: t, stageX: 0.5, body: 0.3 * 9 / 16)
            w.update(m, now: t)
            if w.extra == 0 && tightenedAt == nil { tightenedAt = t }
            t += 0.7
        }
        XCTAssertEqual(w.extra, 0)
        XCTAssertGreaterThan(tightenedAt! - calmFrom, 8, "doesn't snap back in the moment they stop")
    }

    func testAQuickDashAcrossWidensStraightAway() {
        var m = SpeakerActivity()
        var w = AdaptiveWidening()
        var t = 0.0
        while t < 10 { m.add(at: t, stageX: 0.3, body: 0.17); w.update(m, now: t); t += 0.7 }
        XCTAssertEqual(w.extra, 0)
        let start = t
        while t < start + 3.5 { m.add(at: t, stageX: 0.3 + (t - start) * 0.25, body: 0.17); w.update(m, now: t); t += 0.7 }
        XCTAssertEqual(w.extra, 1)
    }

    func testWiderSteps() {
        XCTAssertEqual(ShotSize.close.wider(by: 1), .medium)
        XCTAssertEqual(ShotSize.close.wider(by: 2), .cowboy)
        XCTAssertEqual(ShotSize.medium.wider(by: 3), .wide)
        XCTAssertEqual(ShotSize.wide.wider(by: 1), .wide)
        // Moving around: one size wider, then three (there are six sizes, closer together).
        XCTAssertEqual(AdaptiveWidening.sizeSteps, [0, 1, 3])
    }
}

final class AdaptiveFollowTests: XCTestCase {
    func track(x: Double, height: Double = 0.3, vx: Double = 0, t: Double) -> Track {
        Track(id: 1, box: CGRect(x: x - height * 0.3, y: 0.12, width: height * 0.6, height: height),
              velocity: CGVector(dx: vx, dy: 0), firstSeen: 0, lastSeen: t, hits: 50)
    }

    func testBrainFramesWiderForAPacingSpeakerThenBackIn() {
        var brain = OperatorBrain()
        var t = 0.0
        var aimAt = 0.0
        var lastStatus = ""
        func step(_ x: Double, _ vx: Double) {
            if t - aimAt >= 0.7 { aimAt = t }
            let (_, st) = brain.step(.init(now: t, dt: 0.1, job: .follow(.medium), onAir: false,
                                           tracks: [track(x: x, vx: vx, t: t)], fieldOfView: 1, aim: (0, aimAt)))
            lastStatus = st.text
            t += 0.1
        }
        while t < 20 { step(0.5 + 0.35 * sin(t * 2 * .pi / 8), 0.27 * cos(t * 2 * .pi / 8)) }
        let all = ShotSize.allCases
        XCTAssertGreaterThan(all.firstIndex(of: brain.framing.size)!, all.firstIndex(of: .medium)!)
        XCTAssertTrue(lastStatus.contains("wider"), lastStatus)
        while t < 60 { step(0.5, 0) }
        XCTAssertEqual(brain.framing.size, .medium)
        XCTAssertFalse(lastStatus.contains("wider"))
    }

    func testWideningZoomsOutEvenWhilePanning() {
        var f = FramingController(size: .medium)
        // Person far off to the right (so the camera is panning) and already the right size for medium.
        var cmd = MoveCommand.still
        for _ in 0..<10 {
            cmd = f.update(box: CGRect(x: 0.8, y: 0.1, width: 0.15, height: 0.5), velocity: .zero,
                           fieldOfView: 0.5, style: .relaxed, dt: 1.0 / 15)
        }
        XCTAssertGreaterThan(cmd.pan, 0)
        XCTAssertEqual(cmd.zoom, 0)
        f.size = .wide
        for _ in 0..<15 {
            cmd = f.update(box: CGRect(x: 0.8, y: 0.1, width: 0.15, height: 0.5), velocity: .zero,
                           fieldOfView: 0.5, style: .relaxed, dt: 1.0 / 15)
        }
        XCTAssertLessThan(cmd.zoom, 0, "zooms out while still panning")
    }

    func testDoesNotPushInWhilePanning() {
        var f = FramingController(size: .medium)
        var cmd = MoveCommand.still
        for _ in 0..<20 {
            cmd = f.update(box: CGRect(x: 0.8, y: 0.1, width: 0.06, height: 0.2), velocity: .zero,
                           fieldOfView: 0.5, style: .relaxed, dt: 1.0 / 15)
        }
        XCTAssertGreaterThan(cmd.pan, 0)
        XCTAssertLessThanOrEqual(cmd.zoom, 0)
    }
}
