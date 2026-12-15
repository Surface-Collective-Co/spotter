import CoreGraphics
import Foundation
import XCTest
@testable import SpotterCore

/// Framing measured from body landmarks: shot presets cut where their names say, whatever part
/// of the person is in the picture.
final class SmartFramingTests: XCTestCase {
    func testMeasuresTheTorsoFromLandmarksEvenWhenTheBoxIsCutOff() {
        // A headshot: the box runs off the bottom of the picture, so only landmarks can say how big they are.
        let box = CGRect(x: 0.3, y: 0.05, width: 0.4, height: 0.95)
        let pose = BodyPoints(nose: CGPoint(x: 0.5, y: 0.35), neck: CGPoint(x: 0.5, y: 0.53),
                              leftShoulder: CGPoint(x: 0.33, y: 0.6), rightShoulder: CGPoint(x: 0.67, y: 0.6))
        let m = BodyMeasure.measure(box: box, pose: pose)!
        // Nose 0.18 above the neck = 0.5 torsos; shoulders 0.34 wide * 16/9 / 0.62 = 0.97. Both guesses kept.
        XCTAssertEqual(m.torso, (0.18 / 0.36 + 0.34 * 16 / 9 / 0.62) / 2, accuracy: 0.001)
        XCTAssertEqual(m.neckBelowBoxTop, 0.48, accuracy: 0.001)
        // Without landmarks, a cut-off box says nothing.
        XCTAssertNil(BodyMeasure.measure(box: box, pose: nil))
    }

    func testHipsWinWhenSeenAndFacingComesFromTheNose() {
        let box = CGRect(x: 0.4, y: 0.2, width: 0.2, height: 0.3)
        let pose = BodyPoints(nose: CGPoint(x: 0.53, y: 0.27), neck: CGPoint(x: 0.5, y: 0.32),
                              leftShoulder: CGPoint(x: 0.46, y: 0.34), rightShoulder: CGPoint(x: 0.54, y: 0.34),
                              leftHip: CGPoint(x: 0.47, y: 0.51), rightHip: CGPoint(x: 0.53, y: 0.51))
        let m = BodyMeasure.measure(box: box, pose: pose)!
        XCTAssertEqual(m.torso, 0.19, accuracy: 0.001)
        XCTAssertGreaterThan(m.facing, 0.5)   // nose well to the right of the neck: facing right
    }

    func testFromTheBoxAloneMatchesMeasuredProportions() {
        let m = BodyMeasure.fromBox(CGRect(x: 0.4, y: 0.2, width: 0.2, height: 0.316))
        XCTAssertEqual(m.torso, 0.2, accuracy: 0.001)
        XCTAssertEqual(FramingSubject(box: CGRect(x: 0.4, y: 0.2, width: 0.2, height: 0.316)).headTop, 0.198, accuracy: 0.002)
    }

    func testPosesGoToTheRightPeople() {
        let a = CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.4), b = CGRect(x: 0.6, y: 0.2, width: 0.2, height: 0.4)
        let pb = BodyPoints(neck: CGPoint(x: 0.7, y: 0.36)), pa = BodyPoints(neck: CGPoint(x: 0.2, y: 0.37))
        let attached = BodyPoints.attach([pb, pa], to: [a, b])
        XCTAssertEqual(attached[0], pa)
        XCTAssertEqual(attached[1], pb)
        // A pose nowhere near a box isn't given to it.
        XCTAssertEqual(BodyPoints.attach([BodyPoints(neck: CGPoint(x: 0.5, y: 0.9))], to: [a]), [nil])
    }

    func testTrackerKeepsASmoothedMeasureAndFacingOnlyFromLandmarks() {
        let tracker = PersonTracker()
        let box = CGRect(x: 0.4, y: 0.2, width: 0.2, height: 0.316)
        let pose = BodyPoints(nose: CGPoint(x: 0.53, y: 0.27), neck: CGPoint(x: 0.5, y: 0.33),
                              leftShoulder: CGPoint(x: 0.46, y: 0.35), rightShoulder: CGPoint(x: 0.54, y: 0.35))
        tracker.update([Detection(box: box, confidence: 0.9, pose: pose)], at: 0)
        let facing = tracker.tracks[0].body!.facing
        XCTAssertGreaterThan(facing, 0.5)
        tracker.update([Detection(box: box, confidence: 0.9)], at: 0.1)
        XCTAssertEqual(tracker.tracks[0].body!.facing, facing, accuracy: 0.001)
    }

    func testFramingSettingsAreKeptAndOlderSettingsStillLoad() throws {
        var s = SpotterSettings(cameras: [CameraConfig(name: "Centre")])
        let cam = s.cameras[0].id
        XCTAssertEqual(s.framing(for: .preaching, camera: cam), FollowFraming())
        s.setFraming(FollowFraming(headroom: .more, placement: .leftThird), mode: .preaching, camera: cam)
        let back = try JSONDecoder().decode(SpotterSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.framing(for: .preaching, camera: cam), FollowFraming(headroom: .more, placement: .leftThird))
        XCTAssertEqual(back.framing(for: .worship, camera: cam), FollowFraming())
        // A saved follow job from before keeps its size; an unknown headroom falls back to normal.
        let job = try JSONDecoder().decode(CameraJob.self, from: Data(#"{"follow":{"_0":"close"}}"#.utf8))
        XCTAssertEqual(job, .follow(.close))
        let f = try JSONDecoder().decode(FollowFraming.self, from: Data(#"{"headroom":"lots"}"#.utf8))
        XCTAssertEqual(f, FollowFraming())
    }

    func testTheInvitationNeverGetsAShotThatTakesInTheRoom() {
        XCTAssertEqual(InvitationPrivacy.adjusted(.follow(.full), for: .invitation), .follow(.medium))
        XCTAssertEqual(InvitationPrivacy.adjusted(.follow(.wide), for: .invitation), .follow(.medium))
        XCTAssertEqual(InvitationPrivacy.adjusted(.follow(.cowboy), for: .invitation), .follow(.cowboy))
        XCTAssertEqual(InvitationPrivacy.adjusted(.follow(.full), for: .preaching), .follow(.full))
    }

    func testMoreHeadroomTiltsToLeaveMoreSpaceAboveTheHead() {
        // Framed right for waist up with normal headroom...
        let subject = FramingSubject(box: CGRect(x: 0.4, y: 0.09, width: 0.2, height: 0.84))
        var normal = FramingController(size: .medium)
        var more = FramingController(size: .medium)
        var a = MoveCommand.still, b = MoveCommand.still
        for _ in 0..<30 {
            a = normal.update(subject: subject, velocity: .zero, fieldOfView: 1, style: .relaxed, dt: 1.0 / 15)
            _ = more.update(subject: subject, velocity: .zero, fieldOfView: 1, style: .relaxed, dt: 1.0 / 15)
        }
        XCTAssertEqual(a.tilt, 0)
        // Choosing more headroom reframes even though the difference is small: tilt up, so the
        // head comes down the picture.
        more.choices.headroom = .more
        for _ in 0..<10 { b = more.update(subject: subject, velocity: .zero, fieldOfView: 1, style: .relaxed, dt: 1.0 / 15) }
        XCTAssertGreaterThan(b.tilt, 0)
    }
}
