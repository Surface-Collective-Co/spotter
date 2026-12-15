import CoreGraphics
import Foundation
import XCTest
@testable import SpotterCore

/// Following stays on the stage and on one person: passers-by, people crossing in front and
/// people in the seats can't take the shot.
final class StageLockTests: XCTestCase {
    let job = CameraJob.follow(.medium)

    func person(_ id: Int, x: Double, y: Double = 0.2, h: Double = 0.3, seen: Double, vx: Double = 0) -> Track {
        Track(id: id, box: CGRect(x: x - 0.05, y: y, width: 0.1, height: h), velocity: CGVector(dx: vx, dy: 0),
              firstSeen: 0, lastSeen: seen, hits: 5)
    }

    func look(_ colour: Int) -> AppearanceSignature {
        var bins = [Double](repeating: 0, count: 48)
        for part in 0..<2 {
            bins[part * 24 + colour] = 1
            bins[part * 24 + 8 + colour] = 1
            bins[part * 24 + 16 + (7 - colour)] = 1
        }
        return AppearanceSignature(bins: bins)
    }

    func step(_ b: inout OperatorBrain, _ t: Double, _ tracks: [Track], looks: [Int: AppearanceSignature]? = nil,
              onAir: Bool = false, zone: StageZone? = nil, camera: PTZPosition? = nil,
              shots: [UUID: SavedShot] = [:], idle: UUID? = nil) -> (OperatorAction, OperatorStatus) {
        if let looks { b.noteLooks(looks, at: t) }
        return b.step(.init(now: t, dt: 0.1, job: job, onAir: onAir, tracks: tracks, fieldOfView: 1, shots: shots,
                            position: camera.map { ($0, t) }, stageZone: zone, idleShotID: idle))
    }

    /// Runs until `until`, returning the last status.
    @discardableResult
    func run(_ b: inout OperatorBrain, from: Double, until: Double,
             looks: [Int: AppearanceSignature]? = nil, onAir: Bool = false, zone: StageZone? = nil,
             camera: PTZPosition? = nil, shots: [UUID: SavedShot] = [:], idle: UUID? = nil,
             _ tracks: (Double) -> [Track]) -> OperatorStatus {
        var status = OperatorStatus("", .idle)
        for t in stride(from: from, through: until, by: 0.1) {
            status = step(&b, t, tracks(t), looks: looks, onAir: onAir, zone: zone, camera: camera, shots: shots, idle: idle).1
        }
        return status
    }

    func testSomeoneWalkingAcrossNeverEarnsTheShot() {
        var b = OperatorBrain()
        // Walking: two body heights a second, the whole time.
        let walker = run(&b, from: 0, until: 6) { t in [self.person(1, x: 0.1 + t * 0.13, seen: t, vx: 0.25)] }
        XCTAssertNil(walker.targetID)
        // Then they stop at a microphone, and are picked.
        XCTAssertEqual(step(&b, 6.1, [person(1, x: 0.82, seen: 6.1)]).1.targetID, 1)
    }

    func testAnAutomaticPickIsLetGoOffTheStageButATappedOneIsFollowed() {
        let zone = StageZone(minX: 0, maxX: 1, minY: 0, maxY: 0.6)
        var b = OperatorBrain()
        let pastor = [1: look(1)]
        XCTAssertEqual(run(&b, from: 0, until: 3, looks: pastor, zone: zone) { t in [self.person(1, x: 0.5, seen: t)] }.targetID, 1)
        // They step down off the stage (box centre below the stage area).
        XCTAssertEqual(step(&b, 3.1, [person(1, x: 0.5, y: 0.6, seen: 3.1)], looks: pastor, zone: zone).1.targetID, 1)
        let gone = run(&b, from: 3.2, until: 5.5, looks: pastor, zone: zone) { t in [self.person(1, x: 0.5, y: 0.6, seen: t)] }
        XCTAssertNil(gone.targetID)
        XCTAssertTrue(gone.text.contains("Waiting"), gone.text)

        var c = OperatorBrain()
        _ = step(&c, 0, [], zone: zone)
        c.tap(1)
        XCTAssertEqual(run(&c, from: 0.1, until: 5, zone: zone) { t in [self.person(1, x: 0.5, y: 0.6, seen: t)] }.targetID, 1)
    }

    func testAPersonCrossingInFrontCannotStealTheTrackNumber() {
        var b = OperatorBrain()
        let pastor = look(1), visitor = look(6)
        XCTAssertEqual(run(&b, from: 0, until: 3, looks: [1: pastor]) { t in [self.person(1, x: 0.5, seen: t)] }.targetID, 1)
        // The tracker swaps numbers as someone walks in front: track 1 now has the visitor's look.
        let swapped: (Double) -> [Track] = { t in [self.person(1, x: 0.55, seen: t), self.person(2, x: 0.45, seen: t)] }
        let s = run(&b, from: 3.1, until: 3.6, looks: [1: visitor, 2: pastor], swapped)
        XCTAssertEqual(s.targetID, 2)
    }

    func testWaitsForTheLostPersonAndKnowsThemWhenTheyComeBack() {
        var b = OperatorBrain()
        let pastor = look(1), singer = look(6)
        XCTAssertEqual(run(&b, from: 0, until: 3, looks: [1: pastor]) { t in [self.person(1, x: 0.5, seen: t)] }.targetID, 1)
        // The pastor goes behind the pulpit; a singer is standing on the stage.
        let singerOnly: (Double) -> [Track] = { t in [self.person(1, x: 0.5, seen: 3), self.person(5, x: 0.8, seen: t)] }
        let waiting = run(&b, from: 3.1, until: 8, looks: [5: singer], singerOnly)
        XCTAssertNil(waiting.targetID)
        XCTAssertTrue(waiting.text.contains("Waiting for them"), waiting.text)
        // They come back with a new track number and are known by their look straight away.
        let back: (Double) -> [Track] = { t in [self.person(9, x: 0.45, seen: t), self.person(5, x: 0.8, seen: t)] }
        XCTAssertEqual(run(&b, from: 8.1, until: 8.5, looks: [9: pastor, 5: singer], back).targetID, 9)
    }

    func testSomeoneElseTakesOverOnlyAfterStandingThereLonger() {
        var b = OperatorBrain()
        XCTAssertEqual(run(&b, from: 0, until: 3, looks: [1: look(1)]) { t in [self.person(1, x: 0.5, seen: t)] }.targetID, 1)
        let other: (Double) -> [Track] = { t in [self.person(5, x: 0.8, seen: t)] }
        XCTAssertNil(run(&b, from: 3.1, until: 8.5, looks: [5: look(6)], other).targetID)
        XCTAssertEqual(run(&b, from: 8.6, until: 9.5, looks: [5: look(6)], other).targetID, 5)
    }

    func testGoesToTheChosenShotWhenNobodyIsThereButNotOnAir() {
        let wide = SavedShot(name: "Stage wide", position: PTZPosition(pan: 0, tilt: 0, zoom: 0))
        let shots = [wide.id: wide]
        var b = OperatorBrain()
        let early = run(&b, from: 0, until: 19, shots: shots, idle: wide.id) { _ in [] }
        XCTAssertFalse(early.text.contains("Stage wide"), early.text)
        let (action, status) = step(&b, 20.1, [], shots: shots, idle: wide.id)
        XCTAssertEqual(action, .glide(wide.position, speed: b.glideSpeed))
        XCTAssertTrue(status.text.contains("Stage wide"), status.text)

        var live = OperatorBrain()
        _ = run(&live, from: 0, until: 19, onAir: true, shots: shots, idle: wide.id) { _ in [] }
        let (liveAction, liveStatus) = step(&live, 20.1, [], onAir: true, shots: shots, idle: wide.id)
        XCTAssertEqual(liveAction, .none)
        XCTAssertTrue(liveStatus.text.contains("once off air"), liveStatus.text)
    }

    func testAPinnedStageStaysPutWhileTheCameraTurns() {
        let lens = LensCalibration.marshallGuess
        let straight = PTZPosition(pan: 0, tilt: 0, zoom: 0)
        // Drawn with the camera pointing straight ahead: the middle half of the picture, front edge at 70%.
        let zone = StageZone(minX: 0.25, maxX: 0.75, minY: 0, maxY: 0.7).pinning(cameraAt: straight, lens: lens)
        XCTAssertNotNil(zone.pinned)
        let onStage = CGRect(x: 0.45, y: 0.3, width: 0.1, height: 0.3)   // waist at 60%
        XCTAssertTrue(zone.contains(box: onStage, cameraAt: straight, lens: lens))
        // Somebody in the front row: waist below the stage's front edge.
        XCTAssertFalse(zone.contains(box: CGRect(x: 0.45, y: 0.6, width: 0.1, height: 0.3), cameraAt: straight, lens: lens))
        // Somebody off to the side of the stage.
        XCTAssertFalse(zone.contains(box: CGRect(x: 0.85, y: 0.3, width: 0.1, height: 0.3), cameraAt: straight, lens: lens))
        // Turn the camera right by a quarter of the picture: the side person is now in the middle
        // of the picture, but still off the stage.
        let turned = PTZPosition(pan: Int(lens.panUnitsAcross(zoom: 0) * 0.35), tilt: 0, zoom: 0)
        XCTAssertFalse(zone.contains(box: CGRect(x: 0.45, y: 0.3, width: 0.1, height: 0.3), cameraAt: turned, lens: lens))
        // And the person on the stage has slid left in the picture, still on the stage.
        XCTAssertTrue(zone.contains(box: CGRect(x: 0.1, y: 0.3, width: 0.1, height: 0.3), cameraAt: turned, lens: lens))
        // The outline is drawn where the stage now is.
        let o = zone.pinned!.outline(cameraAt: turned, lens: lens)
        XCTAssertEqual(o.left, -0.1, accuracy: 0.01)
        XCTAssertEqual(o.right, 0.4, accuracy: 0.01)
        XCTAssertEqual(o.floor, 0.7, accuracy: 0.01)
    }

    func testSettingsKeepThePinAndTheIdleShot() throws {
        var c = CameraConfig(name: "Centre")
        c.stageZone = StageZone().pinning(cameraAt: PTZPosition(pan: 0, tilt: 0, zoom: 0), lens: .marshallGuess)
        c.idleShotID = UUID()
        let back = try JSONDecoder().decode(CameraConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back.stageZone, c.stageZone)
        XCTAssertEqual(back.idleShotID, c.idleShotID)
        // A stage area saved before pinning existed still loads.
        let old = try JSONDecoder().decode(StageZone.self, from: Data(#"{"minX":0.1,"maxX":0.9,"minY":0,"maxY":0.7}"#.utf8))
        XCTAssertNil(old.pinned)
        XCTAssertEqual(old.maxY, 0.7)
    }

    func testLooksCompareTopAndBottomSeparately() {
        // Dark jacket over a white shirt, against a white shirt over dark trousers: the same
        // colours overall, so a single histogram couldn't tell them apart.
        var a = [Double](repeating: 0, count: 48), b = a
        for c in [0, 8, 16] { a[c] = 1; a[24 + c + 7] = 1; b[c + 7] = 1; b[24 + c] = 1 }
        XCTAssertEqual(zip(a[0..<24], a[24...]).map(+), zip(b[0..<24], b[24...]).map(+))
        XCTAssertEqual(AppearanceSignature(bins: a).distance(to: AppearanceSignature(bins: b)), 1, accuracy: 0.001)
        XCTAssertEqual(AppearanceSignature(bins: a).distance(to: AppearanceSignature(bins: a)), 0)
        // Only the top differing counts half.
        var c = a
        for k in 0..<24 { c[k] = b[k] }
        XCTAssertEqual(AppearanceSignature(bins: a).distance(to: AppearanceSignature(bins: c)), 0.5, accuracy: 0.001)
    }
}
