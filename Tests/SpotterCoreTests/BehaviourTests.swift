import CoreGraphics
import XCTest
@testable import SpotterCore

final class TrackerTests: XCTestCase {
    func det(_ x: Double, _ y: Double = 0.3, h: Double = 0.4) -> Detection {
        Detection(box: CGRect(x: x - h * 0.3, y: y - h / 2, width: h * 0.6, height: h), confidence: 0.9)
    }

    func testKeepsNumbersWhilePeopleMove() {
        let t = PersonTracker()
        t.update([det(0.3), det(0.7)], at: 0)
        let ids = t.tracks.sorted { $0.box.midX < $1.box.midX }.map(\.id)
        for step in 1...10 {
            t.update([det(0.3 + Double(step) * 0.01), det(0.7 - Double(step) * 0.01)], at: Double(step) * 0.1)
        }
        let after = t.tracks.sorted { $0.box.midX < $1.box.midX }.map(\.id)
        XCTAssertEqual(ids, after)
        let left = t.track(ids[0])!
        XCTAssertGreaterThan(left.velocity.dx, 0.03)
    }

    func testForgetsAfterAWhileButSurvivesABriefGap() {
        let t = PersonTracker()
        t.update([det(0.5)], at: 0)
        let id = t.tracks[0].id
        t.update([], at: 0.8)
        t.update([det(0.52)], at: 1.0)
        XCTAssertEqual(t.tracks.map(\.id), [id])
        t.update([], at: 3.0)
        XCTAssertTrue(t.tracks.isEmpty)
    }

    func testIoU() {
        let a = CGRect(x: 0, y: 0, width: 1, height: 1)
        XCTAssertEqual(PersonTracker.iou(a, a), 1, accuracy: 1e-9)
        XCTAssertEqual(PersonTracker.iou(a, CGRect(x: 2, y: 2, width: 1, height: 1)), 0)
    }

    func testAnExpiredTrackCannotClaimANewDetectionAfterAVideoGap() {
        let tracker = PersonTracker()
        let oldID = tracker.update([det(0.5)], at: 0)[0].id
        let newID = tracker.update([det(0.5)], at: 2)[0].id
        XCTAssertNotEqual(oldID, newID)
    }
}

final class FramingTests: XCTestCase {
    /// By default a person framed right for waist up: the box (head to just above the hips)
    /// nearly fills the picture under 9% headroom.
    func box(x: Double, top: Double = 0.09, h: Double = 0.84) -> CGRect {
        CGRect(x: x - 0.1, y: top, width: 0.2, height: h)
    }

    func run(_ c: inout FramingController, _ b: CGRect, style: FramingStyle = .relaxed, steps: Int = 20, fov: Double = 1) -> MoveCommand {
        var out = MoveCommand.still
        for _ in 0..<steps { out = c.update(box: b, velocity: .zero, fieldOfView: fov, style: style, dt: 1.0 / 15) }
        return out
    }

    func testSmallDriftIsIgnored() {
        var c = FramingController(size: .medium)
        XCTAssertEqual(run(&c, box(x: 0.56)), .still)
    }

    func testPansTowardThePerson() {
        var c = FramingController(size: .medium)
        XCTAssertGreaterThan(run(&c, box(x: 0.8)).pan, 0.2)
        var d = FramingController(size: .medium)
        XCTAssertLessThan(run(&d, box(x: 0.2)).pan, -0.2)
    }

    func testEasesInRatherThanJumping() {
        var c = FramingController(size: .medium)
        let first = c.update(box: box(x: 0.9), velocity: .zero, fieldOfView: 1, style: .relaxed, dt: 1.0 / 15)
        XCTAssertLessThanOrEqual(abs(first.pan), FramingStyle.relaxed.acceleration / 15 + 1e-9)
    }

    func testOnAirIsSlowerAndToleratesMore() {
        var c = FramingController(size: .medium)
        XCTAssertEqual(run(&c, box(x: 0.63), style: .onAir), .still)  // would move off air
        var d = FramingController(size: .medium)
        XCTAssertGreaterThan(run(&d, box(x: 0.63)).pan, 0)
        var e = FramingController(size: .medium)
        XCTAssertLessThanOrEqual(run(&e, box(x: 0.85), style: .onAir, steps: 60).pan, FramingStyle.onAir.maxSpeed + 1e-9)
    }

    func testRescuesSomeoneLeavingThePictureEvenOnAir() {
        var c = FramingController(size: .medium)
        let out = run(&c, CGRect(x: 0.9, y: 0.1, width: 0.09, height: 0.5), style: .onAir, steps: 60)
        XCTAssertGreaterThan(out.pan, FramingStyle.onAir.maxSpeed)
    }

    func testTiltDirection() {
        var c = FramingController(size: .medium)
        // Head far too low in the picture: tilt down (negative).
        XCTAssertLessThan(run(&c, box(x: 0.5, top: 0.45)).tilt, 0)
        var d = FramingController(size: .medium)
        // Head cut off at the top: tilt up.
        XCTAssertGreaterThan(run(&d, box(x: 0.5, top: -0.1)).tilt, 0)
    }

    func testZoomsOnlyOnceCentred() {
        var c = FramingController(size: .medium)
        // Tiny and off to the side: pan first, no zoom.
        let swinging = run(&c, box(x: 0.85, h: 0.15), steps: 3)
        XCTAssertEqual(swinging.zoom, 0)
        var d = FramingController(size: .medium)
        XCTAssertGreaterThan(run(&d, box(x: 0.5, h: 0.15)).zoom, 0)   // too small: zoom in
        var e = FramingController(size: .medium)
        // Too big: only head and shoulders fit, the torso runs far off the bottom. Zoom out.
        let close = FramingSubject(box: box(x: 0.5, top: 0.05, h: 0.9),
                                   body: BodyMeasure(torso: 1.2, neckBelowBoxTop: 0.8, facing: 0))
        var out = MoveCommand.still
        for _ in 0..<20 { out = e.update(subject: close, velocity: .zero, fieldOfView: 1, style: .relaxed, dt: 1.0 / 15) }
        XCTAssertLessThan(out.zoom, 0)
    }

    func testEachShotCutsWhereItsNameSays() {
        // A person whose torso (neck to hips) is 0.2 of the picture, standing with their head at the top.
        let body = BodyMeasure(torso: 0.2, neckBelowBoxTop: 0.13, facing: 0)
        for size in ShotSize.allCases {
            let span = size.span
            // The zoom that would be right: head top to the cut fills its share of the picture.
            let right = span.torsos * 0.2 / span.fill
            XCTAssertGreaterThan(right, 0, "\(size)")
            _ = body
        }
        // Tighter shots show less of the person.
        let shown = ShotSize.allCases.map { $0.span.torsos / $0.span.fill }
        XCTAssertEqual(shown, shown.sorted())
        // Waist up cuts below the hips' top, cowboy around mid-thigh, full below the feet.
        XCTAssertEqual(ShotSize.medium.cutBelowNeck!, 1.05, accuracy: 0.001)
        XCTAssertGreaterThan(ShotSize.full.cutBelowNeck!, 2.95)
    }

    func testAutomaticPlacementLeavesRoomOnTheSideTheyFaceOnceSettled() {
        var c = FramingController(size: .close)
        // Facing the right of the picture, standing just left of centre (where room would put them).
        let facingRight = FramingSubject(box: CGRect(x: 0.28, y: 0.08, width: 0.2, height: 0.84),
                                         body: BodyMeasure(torso: 0.36, neckBelowBoxTop: 0.23, facing: 0.9))
        func pan(_ s: FramingSubject, _ c: inout FramingController, seconds: Double) -> Double {
            var out = MoveCommand.still
            for _ in 0..<Int(seconds * 15) { out = c.update(subject: s, velocity: .zero, fieldOfView: 1, style: .relaxed, dt: 1.0 / 15) }
            return out.pan
        }
        // At first they're left of centre: it starts easing them back to the middle...
        XCTAssertLessThan(pan(facingRight, &c, seconds: 0.5), 0)
        // ...but once they've kept facing right, the room on the right is kept: no more panning.
        _ = pan(facingRight, &c, seconds: 3)
        XCTAssertEqual(pan(facingRight, &c, seconds: 2), 0, accuracy: 0.001)
        // Pinned to the centre instead, it would bring them to the middle.
        var d = FramingController(size: .close)
        d.choices.placement = .centre
        XCTAssertLessThan(pan(facingRight, &d, seconds: 3), 0)
    }

    func testSlowerWhenZoomedIn() {
        var wide = FramingController(size: .medium)
        var tele = FramingController(size: .medium)
        let w = run(&wide, box(x: 0.8), steps: 60, fov: 1)
        let t = run(&tele, box(x: 0.8), steps: 60, fov: 0.1)
        XCTAssertLessThan(t.pan, w.pan)
    }

    func testCoastsToAStop() {
        var c = FramingController(size: .medium)
        _ = run(&c, box(x: 0.9), steps: 30)
        var out = MoveCommand.still
        for _ in 0..<30 { out = c.coast(style: .relaxed, dt: 1.0 / 15) }
        XCTAssertEqual(out, .still)
    }
}

final class BrainTests: XCTestCase {
    func track(_ id: Int, x: Double, h: Double = 0.4, seen: Double = 10) -> Track {
        Track(id: id, box: CGRect(x: x - 0.1, y: 0.1, width: 0.2, height: h), velocity: .zero, firstSeen: 0, lastSeen: seen, hits: 5)
    }

    func inputs(_ job: CameraJob, now: Double = 10, onAir: Bool = false, tracks: [Track] = [],
                shots: [UUID: SavedShot] = [:], manual: Bool = false, paused: Bool = false,
                videoIsFresh: Bool = true, position: PTZPosition? = nil) -> OperatorBrain.Inputs {
        .init(now: now, dt: 1.0 / 15, job: job, onAir: onAir, tracks: tracks, fieldOfView: 1, shots: shots,
              manualHold: manual, paused: paused, videoIsFresh: videoIsFresh, position: position.map { ($0, now) })
    }

    /// Follows track 1 at the right of the picture for a few seconds, up to now = 10.
    func warmUp(_ b: inout OperatorBrain) {
        for t in stride(from: 7.0, to: 10, by: 0.1) { _ = b.step(inputs(.follow(.medium), now: t, tracks: [track(1, x: 0.9, seen: t)])) }
    }

    func testPicksTheProminentCentralPersonOnceTheyHaveStoodThere() {
        var b = OperatorBrain()
        let job = CameraJob.follow(.medium)
        func people(_ t: Double) -> [Track] {
            [track(1, x: 0.1, h: 0.3, seen: t), track(2, x: 0.5, h: 0.4, seen: t), track(3, x: 0.9, h: 0.45, seen: t)]
        }
        // Nobody is picked the moment they appear.
        XCTAssertNil(b.step(inputs(job, now: 10, tracks: people(10))).1.targetID)
        XCTAssertNil(b.step(inputs(job, now: 11, tracks: people(11))).1.targetID)
        XCTAssertEqual(b.step(inputs(job, now: 12.1, tracks: people(12.1))).1.targetID, 2)
        // Sticks with the current person even if someone else is more prominent.
        let moved = [track(1, x: 0.1, h: 0.3, seen: 13), track(2, x: 0.2, h: 0.2, seen: 13), track(3, x: 0.5, h: 0.6, seen: 13)]
        XCTAssertEqual(b.step(inputs(job, now: 13, tracks: moved)).1.targetID, 2)
        // A tapped person wins straight away.
        b.tap(3)
        XCTAssertEqual(b.step(inputs(job, now: 13.1, tracks: moved)).1.targetID, 3)
    }

    func testFollowDrivesAndReportsTarget() {
        var b = OperatorBrain()
        var last: (OperatorAction, OperatorStatus) = (.none, OperatorStatus("", .idle))
        for k in 0..<40 {
            let t = 10 + Double(k) * 0.1
            last = b.step(inputs(.follow(.medium), now: t, tracks: [track(7, x: 0.85, seen: t)]))
        }
        guard case .drive(let m) = last.0 else { return XCTFail("expected drive") }
        XCTAssertGreaterThan(m.pan, 0)
        XCTAssertEqual(last.1.targetID, 7)
    }

    func testFrozenVideoStopsEvenWithALockedDetectionAndMotionResumesWithFreshVideo() {
        var brain = OperatorBrain()
        let job = CameraJob.follow(.medium)
        warmUp(&brain)
        brain.lockedTargetID = 1
        XCTAssertEqual(brain.step(inputs(job, tracks: [track(1, x: 0.9)], videoIsFresh: false)).0, .stop)
        XCTAssertEqual(brain.step(inputs(job, now: 11, videoIsFresh: false)).0, .none)
        XCTAssertEqual(brain.step(inputs(job, now: 11, tracks: [track(1, x: 0.9, seen: 11)])).1.targetID, 1)
    }

    func testLostManualLockWaitsInsteadOfFollowingAnotherPerson() {
        var brain = OperatorBrain()
        let job = CameraJob.follow(.medium)
        _ = brain.step(inputs(job, tracks: [track(1, x: 0.7)]))
        brain.tap(1)
        for t in stride(from: 11.0, through: 25, by: 0.5) {
            let tracks = [track(1, x: 0.7), track(2, x: 0.5, seen: t)]
            XCTAssertNil(brain.step(inputs(job, now: t, onAir: true, tracks: tracks)).1.targetID)
        }
        brain.releaseTarget()
        var picked: Int?
        for t in stride(from: 25.5, through: 28, by: 0.5) {
            picked = brain.step(inputs(job, now: t, onAir: true, tracks: [track(2, x: 0.5, seen: t)])).1.targetID
        }
        XCTAssertEqual(picked, 2)
    }

    func testWidensOutToSearchOnlyWhenOffAir() {
        var b = OperatorBrain()
        var s = b.step(.init(now: 0, dt: 0.07, job: .follow(.medium), onAir: false, tracks: [], fieldOfView: 0.3))
        s = b.step(.init(now: 5, dt: 0.07, job: .follow(.medium), onAir: false, tracks: [], fieldOfView: 0.3))
        guard case .drive(let m) = s.0 else { return XCTFail() }
        XCTAssertLessThan(m.zoom, 0)
        var c = OperatorBrain()
        _ = c.step(.init(now: 0, dt: 0.07, job: .follow(.medium), onAir: true, tracks: [], fieldOfView: 0.3))
        let live = c.step(.init(now: 5, dt: 0.07, job: .follow(.medium), onAir: true, tracks: [], fieldOfView: 0.3))
        guard case .drive(let n) = live.0 else { return XCTFail() }
        XCTAssertEqual(n.zoom, 0)
    }

    func testHoldShotWaitsUntilOffAir() {
        let shot = SavedShot(name: "Band", position: PTZPosition(pan: 100, tilt: 0, zoom: 0))
        var b = OperatorBrain()
        let onAir = b.step(inputs(.holdShot(shot.id), onAir: true, shots: [shot.id: shot]))
        XCTAssertEqual(onAir.0, .none)
        XCTAssertEqual(onAir.1.tone, .waiting)
        let off = b.step(inputs(.holdShot(shot.id), onAir: false, shots: [shot.id: shot]))
        XCTAssertEqual(off.0, .glide(shot.position, speed: b.glideSpeed))
        XCTAssertTrue(b.isMovingToShot)
        let arrived = b.step(inputs(.holdShot(shot.id), now: 11, shots: [shot.id: shot], position: shot.position))
        XCTAssertEqual(arrived.0, .none)
        XCTAssertEqual(arrived.1.text, "Holding “Band”")
        XCTAssertFalse(b.isMovingToShot)
    }

    func testSavedShotStopsWhenTakenLiveAndRetriesOffAir() {
        let shot = SavedShot(name: "Band", position: PTZPosition(pan: 100, tilt: 0, zoom: 0))
        let shots = [shot.id: shot]
        let job = CameraJob.holdShot(shot.id)
        var brain = OperatorBrain()
        XCTAssertEqual(brain.step(inputs(job, shots: shots)).0, .glide(shot.position, speed: brain.glideSpeed))
        XCTAssertEqual(brain.step(inputs(job, now: 11, onAir: true, shots: shots)).0, .stop)
        XCTAssertEqual(brain.step(inputs(job, now: 12, onAir: true, shots: shots)).0, .none)
        XCTAssertEqual(brain.step(inputs(job, now: 13, shots: shots)).0, .glide(shot.position, speed: brain.glideSpeed))
        XCTAssertEqual(brain.step(inputs(.stayPut, now: 14, shots: shots)).0, .stop)
    }

    func testUnconfirmedSavedShotTimesOutAndPauseResumeAllowsRetry() {
        let shot = SavedShot(name: "Band", position: PTZPosition(pan: 100, tilt: 0, zoom: 0))
        let shots = [shot.id: shot]
        let job = CameraJob.holdShot(shot.id)
        var brain = OperatorBrain()
        _ = brain.step(inputs(job, shots: shots, position: shot.position))
        XCTAssertTrue(brain.isMovingToShot)
        let timeout = brain.step(inputs(job, now: 31, shots: shots))
        XCTAssertEqual(timeout.0, .stop)
        XCTAssertEqual(timeout.1.tone, .problem)
        XCTAssertEqual(brain.step(inputs(job, now: 32, shots: shots)).0, .none)
        _ = brain.step(inputs(job, now: 33, shots: shots, paused: true))
        XCTAssertEqual(brain.step(inputs(job, now: 34, shots: shots)).0, .glide(shot.position, speed: brain.glideSpeed))
    }

    func testRotationTimingAndOnAirPause() {
        let a = SavedShot(name: "A", position: PTZPosition(pan: 1, tilt: 0, zoom: 0))
        let c = SavedShot(name: "C", position: PTZPosition(pan: 2, tilt: 0, zoom: 0))
        let shots = [a.id: a, c.id: c]
        let job = CameraJob.rotate([a.id, c.id], seconds: 10)
        var b = OperatorBrain()
        XCTAssertEqual(b.step(inputs(job, now: 0, shots: shots)).0, .glide(a.position, speed: b.rotateSpeed))
        XCTAssertEqual(b.step(inputs(job, now: 5, shots: shots, position: a.position)).0, .none)
        XCTAssertEqual(b.step(inputs(job, now: 14, shots: shots)).0, .none)
        XCTAssertEqual(b.step(inputs(job, now: 15, onAir: true, shots: shots)).0, .none)
        XCTAssertEqual(b.step(inputs(job, now: 16, shots: shots)).0, .glide(c.position, speed: b.rotateSpeed))
        XCTAssertEqual(b.step(inputs(job, now: 17, shots: shots, position: c.position)).0, .none)
        XCTAssertEqual(b.step(inputs(job, now: 28, shots: shots)).0, .glide(a.position, speed: b.rotateSpeed))
    }

    func testRotateWithNoShotsExplainsItself() {
        var b = OperatorBrain()
        let s = b.step(inputs(.rotate([], seconds: 10)))
        XCTAssertEqual(s.1.tone, .problem)
    }

    func testJoystickAndPauseStopSpotter() {
        var b = OperatorBrain()
        warmUp(&b)
        let manual = b.step(inputs(.follow(.medium), tracks: [track(1, x: 0.9)], manual: true))
        XCTAssertEqual(manual.0, .none)
        XCTAssertEqual(manual.1.tone, .waiting)
        var c = OperatorBrain()
        warmUp(&c)
        XCTAssertEqual(c.step(inputs(.follow(.medium), tracks: [track(1, x: 0.9)], paused: true)).0, .stop)
        XCTAssertEqual(c.step(inputs(.follow(.medium), tracks: [track(1, x: 0.9)], paused: true)).0, .none)
    }

    func testChangingJobStopsAMovingCamera() {
        var b = OperatorBrain()
        warmUp(&b)
        XCTAssertEqual(b.step(inputs(.stayPut)).0, .stop)
    }
}

final class VirtualHeadTests: XCTestCase {
    func testPositionRoundTrip() {
        let p = VirtualPTZ.encode(cx: 0.7, cy: 0.4, zoomFactor: 2, maxZoom: 4)
        let d = VirtualPTZ.decode(p, maxZoom: 4)
        XCTAssertEqual(d.cx, 0.7, accuracy: 1e-3)
        XCTAssertEqual(d.cy, 0.4, accuracy: 1e-3)
        XCTAssertEqual(d.zoom, 2, accuracy: 1e-3)
    }

    func testDriveAndGlide() async {
        let h = VirtualPTZ(wideFactor: 1.5)
        await h.zoom(speed: 1)
        for _ in 0..<30 { h.advance(0.1) }
        await h.zoom(speed: 0)
        let start = h.cropRect.midX
        await h.drive(pan: 1, tilt: 0)
        h.advance(0.2)
        XCTAssertGreaterThan(h.cropRect.midX, start)
        await h.stopAll()
        let target = PTZPosition(pan: -5000, tilt: 1000, zoom: 4000)
        await h.move(to: target, speed: 1)
        for _ in 0..<100 { h.advance(0.1) }
        XCTAssertFalse(h.isMoving)
        XCTAssertEqual(h.position.pan, target.pan, accuracy: 30)
        XCTAssertEqual(h.position.zoom, target.zoom, accuracy: 30)
        // The crop never leaves the picture.
        await h.drive(pan: -1, tilt: 1)
        for _ in 0..<100 { h.advance(0.1) }
        XCTAssertGreaterThanOrEqual(h.cropRect.minX, -1e-9)
        XCTAssertGreaterThanOrEqual(h.cropRect.minY, -1e-9)
    }
}

final class SettingsTests: XCTestCase {
    func testRoundTripAndDefaults() throws {
        var s = SpotterSettings.starter()
        XCTAssertEqual(s.cameras.count, 3)
        XCTAssertEqual(s.job(for: .preaching, camera: s.cameras[0]), .follow(.medium))
        XCTAssertEqual(s.job(for: .prayer, camera: s.cameras[2]), .stayPut)
        XCTAssertEqual(s.job(for: .manual, camera: s.cameras[0]), .stayPut)
        let shot = SavedShot(name: "Band", position: PTZPosition(pan: 1, tilt: 2, zoom: 3))
        s.cameras[2].shots = [shot]
        s.setJob(.rotate([shot.id], seconds: 20), mode: .worship, camera: s.cameras[2].id)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("s.json")
        let store = SettingsStore(url: url)
        try store.save(s)
        let loaded = store.load()
        XCTAssertEqual(loaded, s)
        XCTAssertEqual(loaded.job(for: .worship, camera: loaded.cameras[2]), .rotate([shot.id], seconds: 20))
    }
}

final class SettingsCompatibilityTests: XCTestCase {
    func testOlderSettingsWithMissingFieldsStillLoad() throws {
        let json = """
        {"cameras":[{"name":"Pulpit cam","host":"192.168.1.101"}],"switcher":{"host":"192.168.1.50"}}
        """
        let s = try JSONDecoder().decode(SpotterSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.cameras.first?.name, "Pulpit cam")
        XCTAssertEqual(s.cameras.first?.viscaPort, 52381)
        XCTAssertEqual(s.switcher.host, "192.168.1.50")
        XCTAssertEqual(s.switcher.port, 7788)
        XCTAssertEqual(s.mode, .manual)
    }

    func testUpgradedSettingsGetTheLyricsButtonOnKeyOne() throws {
        let upgraded = try JSONDecoder().decode(SwitcherConfig.self, from: Data(#"{"host":"192.168.1.50"}"#.utf8))
        XCTAssertEqual(upgraded.extraKeys.map(\.name), ["Lyrics"])
        XCTAssertEqual(upgraded.extraKeys.map(\.keyNumber), [1])
        // Key 1 already used by the name/caption button: don't add a second button for it.
        let captions = try JSONDecoder().decode(SwitcherConfig.self, from: Data(#"{"lowerThirdKey":1}"#.utf8))
        XCTAssertTrue(captions.extraKeys.isEmpty)
        // Someone removed it on purpose: it stays removed.
        let removed = try JSONDecoder().decode(SwitcherConfig.self, from: Data(#"{"extraKeys":[]}"#.utf8))
        XCTAssertTrue(removed.extraKeys.isEmpty)
        XCTAssertEqual(RossTalk.keyAutoOn(me: 1, key: 1), "KEYAUTOON ME:1:1")
        XCTAssertEqual(RossTalk.keyAutoOff(me: 1, key: 1), "KEYAUTOOFF ME:1:1")
    }
}

final class SwitcherButtonEditTests: XCTestCase {
    func testEditsFindTheButtonByIdAndIgnoreARemovedOne() {
        var s = SwitcherConfig(extraSources: [SwitcherButtonConfig(name: "Slides", source: "IN:4"),
                                              SwitcherButtonConfig(name: "Video", source: "MS:1")])
        let slides = s.extraSources[0].id, video = s.extraSources[1].id
        s.setExtraSource(video, \.name, to: "Player")
        XCTAssertEqual(s.extraSource(video, \.name), "Player")
        XCTAssertEqual(s.extraSource(slides, \.source), "IN:4")

        // Removing a row while its name box is still being edited: the box keeps reading and
        // writing by id, gets "" and changes nothing, instead of reading past the end of the list.
        s.extraSources.removeAll { $0.id == video }
        XCTAssertEqual(s.extraSource(video, \.name), "")
        s.setExtraSource(video, \.name, to: "late keystroke")
        XCTAssertEqual(s.extraSources.map(\.name), ["Slides"])
    }
}

final class StageZoneTests: XCTestCase {
    func testIgnoresPeopleOutsideStageZoneUnlessManuallyPicked() {
        func people(_ t: Double) -> [Track] {
            [Track(id: 1, box: CGRect(x: 0.4, y: 0.7, width: 0.2, height: 0.3), velocity: .zero, firstSeen: 0, lastSeen: t, hits: 5),
             Track(id: 2, box: CGRect(x: 0.45, y: 0.2, width: 0.1, height: 0.3), velocity: .zero, firstSeen: 0, lastSeen: t, hits: 5)]
        }
        let zone = StageZone(minX: 0.1, maxX: 0.9, minY: 0.0, maxY: 0.7)
        func run(_ zone: StageZone?, tap: Int? = nil) -> Int? {
            var b = OperatorBrain()
            var id: Int?
            for t in stride(from: 10.0, through: 13, by: 0.5) {
                if t == 10.5, let tap { b.tap(tap) }
                id = b.step(.init(now: t, dt: 0.07, job: .follow(.medium), onAir: false, tracks: people(t),
                                  fieldOfView: 1, stageZone: zone)).1.targetID
            }
            return id
        }
        // Front row person is bigger, so without zone they'd win; with zone, preacher wins.
        XCTAssertEqual(run(nil), 1)
        XCTAssertEqual(run(zone), 2)
        // Manual tap overrides the stage zone.
        XCTAssertEqual(run(zone, tap: 1), 1)
    }
}

final class AutoDirectorTests: XCTestCase {
    func testSuggestsReadyCameraAndAutoSwitchesOnlyInWorship() {
        var d = AutoDirector(holdSeconds: 10)
        let c1 = AutoDirector.Candidate(input: 1, onAir: true, hasFreshVideo: true, isMovingToShot: false,
                                        isReady: true, hasTarget: true, job: .follow(.medium))
        let c2Moving = AutoDirector.Candidate(input: 2, onAir: false, hasFreshVideo: true, isMovingToShot: true,
                                              isReady: true, hasTarget: false, job: .rotate([], seconds: 15))
        let c3Ready = AutoDirector.Candidate(input: 3, onAir: false, hasFreshVideo: true, isMovingToShot: false,
                                             isReady: true, hasTarget: false, job: .holdShot(nil))

        let first = d.step(now: 0, mode: .worship, autoTakeEnabled: true, candidates: [c1, c2Moving, c3Ready])
        XCTAssertEqual(first.suggestedInput, 3)
        XCTAssertFalse(first.shouldAutoTake)
        XCTAssertEqual(first.secondsUntilAutoTake, 10)

        // Never auto-takes in preaching mode.
        let preaching = d.step(now: 20, mode: .preaching, autoTakeEnabled: true, candidates: [c1, c2Moving, c3Ready])
        XCTAssertFalse(preaching.shouldAutoTake)
        XCTAssertNil(preaching.secondsUntilAutoTake)

        // Auto-takes in worship once holdSeconds has passed.
        let take = d.step(now: 21, mode: .worship, autoTakeEnabled: true, candidates: [c1, c2Moving, c3Ready])
        XCTAssertTrue(take.shouldAutoTake)
        XCTAssertEqual(take.suggestedInput, 3)

        // Does not double-fire on the very next tick before tally catches up.
        let nextTick = d.step(now: 21.1, mode: .worship, autoTakeEnabled: true, candidates: [c1, c2Moving, c3Ready])
        XCTAssertFalse(nextTick.shouldAutoTake)
    }
}

final class FramingFineTuningTests: XCTestCase {
    func testOffsetsShiftHeadroomAndTightness() {
        var normal = FramingController(size: .medium)
        var looser = FramingController(size: .medium)
        let box = CGRect(x: 0.4, y: 0.1, width: 0.2, height: 0.5)
        let nCmd = normal.update(box: box, velocity: .zero, fieldOfView: 1, style: .relaxed, dt: 1.0 / 15)
        // More headroom (+0.15) means head at y=0.1 is too high -> tilt up (> 0) to give more space above.
        var lCmd = MoveCommand.still
        for _ in 0..<20 {
            lCmd = looser.update(box: box, velocity: .zero, fieldOfView: 1, style: .relaxed, dt: 1.0 / 15,
                                 verticalOffset: 0.15, sizeOffset: 0)
        }
        XCTAssertEqual(nCmd.tilt, 0)
        XCTAssertGreaterThan(lCmd.tilt, 0)
    }
}

final class AppearanceLockTests: XCTestCase {
    func testMatchesSameAppearanceAndRejectsDifferent() {
        var blueBins = [Double](repeating: 0, count: 24)
        blueBins[0] = 0.8; blueBins[8] = 0.8; blueBins[23] = 0.8
        let preacher = AppearanceSignature(bins: blueBins)

        var redBins = [Double](repeating: 0, count: 24)
        redBins[7] = 0.8; redBins[8] = 0.8; redBins[16] = 0.8
        let passerby = AppearanceSignature(bins: redBins)

        var mem = AppearanceMemory()
        mem.observe(preacher, at: 10)
        XCTAssertEqual(mem.bestMatch(in: [(id: 4, signature: passerby), (id: 9, signature: preacher)], at: 15), 9)
        XCTAssertNil(mem.bestMatch(in: [(id: 4, signature: passerby)], at: 15))
        // Expires after rememberFor.
        XCTAssertNil(mem.bestMatch(in: [(id: 9, signature: preacher)], at: 40))
    }
}

final class CueMatcherTests: XCTestCase {
    func testParsesProPresenterJSONAndMatchesKeywords() {
        let json = #"{"presentation":{"id":{"name":"Sunday Sermon - Hope"}}}"#
        let name = CueMatcher.parsePresentationName(from: Data(json.utf8))
        XCTAssertEqual(name, "Sunday Sermon - Hope")
        let cfg = CueSyncConfig()
        XCTAssertEqual(CueMatcher.mode(forTitle: name ?? "", config: cfg), .preaching)
        XCTAssertEqual(CueMatcher.mode(forTitle: "Opening Worship Song", config: cfg), .worship)
        XCTAssertEqual(CueMatcher.mode(forTitle: "Closing Prayer", config: cfg), .prayer)
        XCTAssertNil(CueMatcher.mode(forTitle: "Blank Slide", config: cfg))
        XCTAssertNil(CueMatcher.mode(forTitle: "Ghost Light", config: cfg))
        XCTAssertNil(CueMatcher.mode(forTitle: "Song after the Sermon", config: cfg))
    }
}

final class RemoteControlRouterTests: XCTestCase {
    func testParsesRoutes() {
        XCTAssertEqual(RemoteControlRouter.parse(requestLine: "GET /status HTTP/1.1"), .status)
        XCTAssertEqual(RemoteControlRouter.parse(requestLine: "POST /mode/preaching HTTP/1.1"), .setMode(.preaching))
        XCTAssertEqual(RemoteControlRouter.parse(requestLine: "GET /camera/1/pause HTTP/1.1"), .pauseCamera("1", true))
        XCTAssertEqual(RemoteControlRouter.parse(requestLine: "POST /camera/1/shot/Band%20Wide HTTP/1.1"),
                       .recallShot(camera: "1", shot: "Band Wide"))
        XCTAssertEqual(RemoteControlRouter.parse(requestLine: "POST /camera/2/move/Pan%20band HTTP/1.1"),
                       .playMove(camera: "2", move: "Pan band"))
        XCTAssertEqual(RemoteControlRouter.parse(requestLine: "POST /camera/2/stop HTTP/1.1"), .stopCamera("2"))
        XCTAssertEqual(RemoteControlRouter.parse(requestLine: "POST /switcher/take/IN:2 HTTP/1.1"), .take("IN:2"))
        XCTAssertEqual(RemoteControlRouter.parse(requestLine: "POST /switcher/ftb HTTP/1.1"), .fadeToBlack)
        XCTAssertEqual(RemoteControlRouter.parse(requestLine: "POST /auto-switch/on HTTP/1.1"), .autoSwitch(true))
        XCTAssertEqual(RemoteControlRouter.parse(requestLine: "POST /key/2/toggle HTTP/1.1"), .key(2, nil))
        XCTAssertEqual(RemoteControlRouter.parse(requestLine: "POST /key/1/on HTTP/1.1"), .key(1, true))
        XCTAssertEqual(RemoteControlRouter.parse(requestLine: "GET /lyrics/fix HTTP/1.1"), .fixLyrics)
        XCTAssertNil(RemoteControlRouter.parse(requestLine: "GET /unknown/path HTTP/1.1"))
    }

    func testRefusesRequestsFromWebPages() {
        XCTAssertTrue(RemoteControlRouter.cameFromBrowser(headerLines: ["Host: mac:52391", "Origin: https://example.com"]))
        XCTAssertTrue(RemoteControlRouter.cameFromBrowser(headerLines: ["Sec-Fetch-Mode: no-cors"]))
        XCTAssertTrue(RemoteControlRouter.cameFromBrowser(headerLines: ["referer: https://example.com/page"]))
        XCTAssertFalse(RemoteControlRouter.cameFromBrowser(headerLines: ["Host: mac:52391", "User-Agent: curl/8", "Accept: */*"]))
    }
}

final class RossCarboniteTests: XCTestCase {
    func testSpecialCommandsAndModeTransitionRates() {
        XCTAssertEqual(RossTalk.specialCommands(for: "CC:1:02", defaultME: 1), ["CC 1:02"])
        XCTAssertEqual(RossTalk.specialCommands(for: "MEM:5", defaultME: 1), ["MEM 05:ME:1"])
        XCTAssertEqual(RossTalk.specialCommands(for: "MEM:2:12", defaultME: 1), ["MEM 12:ME:2"])
        XCTAssertNil(RossTalk.specialCommands(for: "MEM:100", defaultME: 1))
        XCTAssertEqual(RossTalk.specialCommands(for: "AUX:1:IN:4", defaultME: 1), ["XPT AUX:1:IN:4"])
        XCTAssertNil(RossTalk.specialCommands(for: "IN:1", defaultME: 1))

        XCTAssertEqual(RossTalk.transitionFrames(for: .worship, defaultFrames: 30, modeBased: false), 30)
        XCTAssertEqual(RossTalk.transitionFrames(for: .worship, defaultFrames: 30, modeBased: true), 45)
        XCTAssertEqual(RossTalk.transitionFrames(for: .announcements, defaultFrames: 30, modeBased: true), 12)
    }

    func testTallyBoardDiscoversNonEmptyInputLabels() {
        let board = TallyBoard()
        board.apply(TallyEntry(address: 4, program: false, preview: false, label: "Slides"))
        board.apply(TallyEntry(address: 1, program: true, preview: false, label: "Cam 1"))
        board.apply(TallyEntry(address: 2, program: false, preview: true, label: ""))
        board.apply(TallyEntry(address: 30, program: false, preview: false, label: "OutOfRange"))
        let found = board.discoveredInputs
        XCTAssertEqual(found.map(\.input), [1, 4])
        XCTAssertEqual(found.map(\.label), ["Cam 1", "Slides"])
    }
}
