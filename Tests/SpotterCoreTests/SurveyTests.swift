import CoreGraphics
import Foundation
import XCTest
@testable import SpotterCore

final class SurveySafetyTests: XCTestCase {
    func testFreeCameraMayMove() {
        XCTAssertNil(SurveySafety.wait(.init(cameraName: "Camera 1")))
    }

    func testEachReason() {
        let c = "Camera 1"
        XCTAssertEqual(SurveySafety.wait(.init(cameraName: c, surveyRunning: false)), .stopCamera("The survey has stopped."))
        guard case .stopCamera? = SurveySafety.wait(.init(cameraName: c, onProgram: true)) else { return XCTFail() }
        guard case .stopCamera? = SurveySafety.wait(.init(cameraName: c, onPreview: true)) else { return XCTFail() }
        guard case .stopCamera? = SurveySafety.wait(.init(cameraName: c, rehearsal: true)) else { return XCTFail() }
        guard case .stopCamera? = SurveySafety.wait(.init(cameraName: c, pausedByVolunteer: true)) else { return XCTFail() }
        // A person steering it: send nothing that would fight them.
        guard case .leaveAlone? = SurveySafety.wait(.init(cameraName: c, joystickActive: true)) else { return XCTFail() }
        guard case .leaveAlone? = SurveySafety.wait(.init(cameraName: c, phoneSteering: true)) else { return XCTFail() }
        guard case .leaveAlone? = SurveySafety.wait(.init(cameraName: c, controlProblem: "no answer")) else { return XCTFail() }
    }

    func testPracticeCameraIgnoresRehearsalButNotTally() {
        XCTAssertNil(SurveySafety.wait(.init(cameraName: "Practice", isPractice: true, rehearsal: true)))
        XCTAssertNotNil(SurveySafety.wait(.init(cameraName: "Practice", isPractice: true, onPreview: true)))
    }

    func testSteeringOutranksTally() {
        // Someone on the joystick of a live camera: still leave it alone rather than send a stop.
        guard case .leaveAlone? = SurveySafety.wait(.init(cameraName: "C", onProgram: true, joystickActive: true)) else { return XCTFail() }
    }
}

final class RoomSurveyTests: XCTestCase {
    let lens = LensCalibration.marshallGuess

    func testLensMatchesTheOldGuess() {
        // Before measuring, following behaves exactly as it did.
        for z in [0, 4000, 8192, 16384] {
            XCTAssertEqual(lens.fieldOfViewFraction(zoom: z), 1.0 / exp(log(25.0) * Double(z) / 16384), accuracy: 1e-9)
        }
        XCTAssertEqual(lens.stageX(pan: 9600), 1, accuracy: 1e-9)
        XCTAssertEqual(lens.zoom(forFieldOfView: lens.fieldOfViewFraction(zoom: 5000)), 5000)
        XCTAssertEqual(lens.zoom(forFieldOfView: 2), 0)
    }

    func testLensFitRecoversALens() {
        // A camera whose picture is 9000 units across when wide, 4x zoom, turning left as pan grows.
        let truth = LensCalibration(panUnitsPerWidth: 9000, tiltUnitsPerHeight: 5000, zoomSlope: -log(4.0) / 16384,
                                    panSign: -1, tiltSign: 1)
        func panShift(_ zoom: Int, _ units: Int) -> LensCalibration.Measurement {
            // Turning left (pan sign -1, units > 0) slides the contents right.
            .init(zoom: zoom, units: units, shift: Double(units) / truth.panUnitsAcross(zoom: zoom))
        }
        let pans = [panShift(0, 600), panShift(8192, 300), panShift(16384, 150)]
        let tilts = [LensCalibration.Measurement(zoom: 0, units: 400, shift: 400 / 5000)]
        let fit = LensCalibration.fit(pan: pans, tilt: tilts)!
        XCTAssertEqual(fit.panUnitsPerWidth, 9000, accuracy: 1)
        XCTAssertEqual(fit.tiltUnitsPerHeight, 5000, accuracy: 1)
        XCTAssertEqual(fit.zoomSlope, truth.zoomSlope, accuracy: 1e-9)
        XCTAssertEqual(fit.panSign, -1)
        XCTAssertEqual(fit.tiltSign, 1)
    }

    func testLensFitNeedsMovement() {
        let still = LensCalibration.Measurement(zoom: 0, units: 600, shift: 0)
        XCTAssertNil(LensCalibration.fit(pan: [still], tilt: [still]))
        // One zoom only: keeps the guessed zoom curve.
        let fit = LensCalibration.fit(pan: [.init(zoom: 0, units: 960, shift: -0.1)], tilt: [.init(zoom: 0, units: 540, shift: 0.1)])!
        XCTAssertEqual(fit.zoomSlope, lens.zoomSlope)
        XCTAssertEqual(fit.panUnitsPerWidth, 9600, accuracy: 0.5)
    }

    func testPictureToCameraAndBack() {
        let at = PTZPosition(pan: 1000, tilt: -500, zoom: 4000)
        for point in [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.1, y: 0.8), CGPoint(x: 0.9, y: 0.2)] {
            let c = RoomSurvey.position(of: point, at: at, lens: lens)
            let back = RoomSurvey.point(ofPan: c.pan, tilt: c.tilt, at: at, lens: lens)
            XCTAssertEqual(back.x, point.x, accuracy: 0.001)
            XCTAssertEqual(back.y, point.y, accuracy: 0.001)
        }
        // Right of centre is a bigger pan; above centre is a bigger tilt.
        let right = RoomSurvey.position(of: CGPoint(x: 1, y: 0.5), at: at, lens: lens)
        XCTAssertEqual(right.pan, 1000 + Int((lens.panUnitsAcross(zoom: 4000) / 2).rounded()))
        XCTAssertGreaterThan(RoomSurvey.position(of: CGPoint(x: 0.5, y: 0), at: at, lens: lens).tilt, -500)
        // A camera that turns the other way.
        var flipped = lens
        flipped.panSign = -1
        XCTAssertLessThan(RoomSurvey.position(of: CGPoint(x: 1, y: 0.5), at: at, lens: flipped).pan, 1000)
    }

    func testSweepCoversTheArea() {
        let area = RoomSurvey.area(around: [], lens: lens)
        XCTAssertEqual(area.pan, -14400...14400)
        let stops = RoomSurvey.sweepStops(pan: area.pan, tilt: area.tilt, lens: lens)
        let zoom = stops[0].zoom
        let w = lens.panUnitsAcross(zoom: zoom), h = lens.tiltUnitsDown(zoom: zoom)
        XCTAssertTrue((8...15).contains(stops.count), "\(stops.count) stops")
        XCTAssertEqual(lens.fieldOfViewFraction(zoom: zoom), 0.6, accuracy: 0.001)
        XCTAssertTrue(stops.allSatisfy { $0.zoom == zoom })
        // The edges are covered.
        XCTAssertLessThanOrEqual(Double(stops.map(\.pan).min()!) - w / 2, Double(area.pan.lowerBound) + 1)
        XCTAssertGreaterThanOrEqual(Double(stops.map(\.pan).max()!) + w / 2, Double(area.pan.upperBound) - 1)
        XCTAssertGreaterThanOrEqual(Double(stops.map(\.tilt).max()!) + h / 2, Double(area.tilt.upperBound) - 1)
        // Neighbours overlap.
        let row = stops.filter { $0.tilt == stops[0].tilt }.map(\.pan).sorted()
        for (a, b) in zip(row, row.dropFirst()) { XCTAssertLessThan(Double(b - a), w) }
        // Top row first.
        XCTAssertEqual(stops[0].tilt, stops.map(\.tilt).max())
    }

    func testSmallAreaIsOnePicture() {
        let stops = RoomSurvey.sweepStops(pan: -100...100, tilt: -50...50, lens: lens, fieldOfView: 1)
        XCTAssertEqual(stops, [PTZPosition(pan: 0, tilt: 0, zoom: 0)])
    }

    func testAreaAroundSavedShots() {
        let area = RoomSurvey.area(around: [PTZPosition(pan: -2000, tilt: 0, zoom: 9000), PTZPosition(pan: 3000, tilt: 800, zoom: 0)], lens: lens)
        XCTAssertEqual(area.pan, (-2000 - 9600)...(3000 + 9600))
        XCTAssertEqual(area.tilt, Visca.tiltMin...(800 + 5400))  // the head can't look lower than -30°
    }

    func testMergeKeepsTheBestPlacedOne() {
        let a = FoundThing(name: "Piano", kind: .instrument, pan: 1000, tilt: 0, width: 800, height: 500, offCentre: 0.4)
        let b = FoundThing(name: "Keyboard", kind: .instrument, pan: 1200, tilt: 100, width: 800, height: 500, facesShow: true, offCentre: 0.1)
        let c = FoundThing(name: "Pulpit", kind: .speaker, pan: 1100, tilt: 0, width: 300, height: 600, offCentre: 0.2)
        let d = FoundThing(name: "Organ", kind: .instrument, pan: 5000, tilt: 0, width: 800, height: 500, offCentre: 0.3)
        let merged = RoomSurvey.merge([a, b, c, d])
        XCTAssertEqual(merged.map(\.name), ["Keyboard", "Pulpit", "Organ"])
        XCTAssertTrue(merged[0].facesShow)
    }

    func testBigThingsPlacedDifferentlyStillMerge() {
        // A pulpit placed 15° apart in height by two pictures, but it's 30° tall: the same pulpit.
        let a = FoundThing(name: "Pulpit", kind: .speaker, pan: -2200, tilt: 500, width: 2400, height: 5000, offCentre: 0.1)
        let b = FoundThing(name: "Pulpit", kind: .speaker, pan: -3250, tilt: -1900, width: 2400, height: 5000, offCentre: 0.3)
        XCTAssertEqual(RoomSurvey.merge([a, b]).count, 1)
        // Two small mic stands 5° apart stay two.
        let m1 = FoundThing(name: "Left mic", kind: .singers, pan: 0, tilt: 0, width: 300, height: 600)
        let m2 = FoundThing(name: "Right mic", kind: .singers, pan: 800, tilt: 0, width: 300, height: 600)
        XCTAssertEqual(RoomSurvey.merge([m1, m2]).count, 2)
    }

    func testSameShot() {
        let a = PTZPosition(pan: 0, tilt: 0, zoom: 0)
        XCTAssertTrue(RoomSurvey.sameShot(a, PTZPosition(pan: 300, tilt: -200, zoom: 500)))
        XCTAssertFalse(RoomSurvey.sameShot(a, PTZPosition(pan: 0, tilt: 0, zoom: 4000)))
        XCTAssertFalse(RoomSurvey.sameShot(a, PTZPosition(pan: 900, tilt: 0, zoom: 0)))
    }

    func testEmptyRoomShotList() {
        func t(_ name: String, _ kind: PlaceKind, size: Double = 1, off: Double = 0.1) -> FoundThing {
            FoundThing(name: name, kind: kind, pan: 0, tilt: 0, width: size, height: size, offCentre: off)
        }
        let things = [t("Seats left", .congregation, size: 2), t("Seats", .congregation, size: 5),
                      t("Pulpit", .speaker), t("Guitar", .instrument), t("Left screen", .screen),
                      t("Mic 1", .singers, off: 0.3), t("Mic 2", .singers, off: 0.1), t("Mic 3", .singers, off: 0.5),
                      t("Stage", .stageWide, size: 3), t("Door", .other, off: 0.4), t("Font", .other, off: 0.2)]
        // No instruments or screens; the list's order; the biggest seats; the best-placed mics.
        XCTAssertEqual(RoomSurvey.shotList(things).map(\.name), ["Pulpit", "Stage", "Mic 2", "Mic 1", "Seats", "Font"])
        XCTAssertEqual(RoomSurvey.sizes(for: .speaker).map(\.size), [.wide, .medium, .close])
        XCTAssertEqual(RoomSurvey.sizes(for: .speaker).filter(\.offer).map(\.size), [.medium, .close])
        XCTAssertEqual(RoomSurvey.sizes(for: .congregation).map(\.size), [.wide])
        XCTAssertTrue(RoomSurvey.sizes(for: .instrument).isEmpty)
        XCTAssertTrue(RoomSurvey.sizes(for: .screen).isEmpty)
    }

    func testFramingZoomsToFill() {
        // A piano a fifth of the wide picture across: a medium framing has it fill 40%.
        let piano = FoundThing(name: "Piano", kind: .instrument, pan: 500, tilt: -300, width: 9600 * 0.2, height: 300)
        let shot = RoomSurvey.framing(piano, size: .medium, lens: lens)
        XCTAssertEqual(shot.pan, 500)
        XCTAssertEqual(shot.tilt, -300)
        XCTAssertEqual(lens.fieldOfViewFraction(zoom: shot.zoom), 0.5, accuracy: 0.001)
        // Something bigger than the picture stays wide.
        let stage = FoundThing(name: "Stage", kind: .stageWide, pan: 0, tilt: 0, width: 20000, height: 4000)
        XCTAssertEqual(RoomSurvey.framing(stage, size: .wide, lens: lens).zoom, 0)
    }

    func testPersonSpots() {
        var sightings: [PersonSighting] = []
        for i in 0..<6 { sightings.append(.init(pan: 1000 + i * 20, tilt: 200, height: 900, t: Double(i))) }
        for i in 0..<3 { sightings.append(.init(pan: -3000, tilt: 150 + i * 10, height: 700, t: Double(i))) }
        sightings.append(.init(pan: 8000, tilt: 0, height: 500, t: 0))   // walked past once
        let spots = RoomSurvey.personSpots(sightings)
        XCTAssertEqual(spots.count, 2)
        XCTAssertEqual(spots[0].sightings, 6)
        XCTAssertEqual(spots[0].pan, 1050)
        XCTAssertEqual(spots[1].pan, -3000)
        XCTAssertEqual(spots[1].height, 700)
    }

    func testSightingFromABox() {
        let at = PTZPosition(pan: 0, tilt: 0, zoom: 0)
        let s = RoomSurvey.sighting(box: CGRect(x: 0.7, y: 0.3, width: 0.1, height: 0.2), at: at, lens: lens, t: 5)
        XCTAssertEqual(s.pan, Int((0.25 * 9600).rounded()))
        XCTAssertEqual(s.height, 0.2 * 5400, accuracy: 0.01)
        let shot = RoomSurvey.framing(PersonSpot(pan: s.pan, tilt: s.tilt, height: s.height, sightings: 3), size: .medium, lens: lens)
        // Waist up: head top to 1.05 torsos below the neck fills 91% of the picture; the box is 1.58 torsos.
        XCTAssertEqual(lens.fieldOfViewFraction(zoom: shot.zoom), 0.2 / 1.58 * 1.71 / 0.91, accuracy: 0.002)
    }

    func testNudgesStopAfterThree() {
        var attempt = FramingAttempt(start: PTZPosition(pan: 0, tilt: 0, zoom: 4000), lens: lens)
        let nudge = ShotCheck(verdict: "adjust", right: 0.1, down: 0, zoom: "in")
        var moves = 0
        while attempt.next(after: nudge) != nil { moves += 1 }
        XCTAssertEqual(moves, 3)
        XCTAssertGreaterThan(attempt.position.pan, 0)
        XCTAssertGreaterThan(attempt.position.zoom, 4000)
    }

    func testGoodOrMissingEndsTheAttempt() {
        var a = FramingAttempt(start: PTZPosition(pan: 0, tilt: 0, zoom: 0), lens: lens)
        XCTAssertNil(a.next(after: ShotCheck(verdict: "good")))
        XCTAssertFalse(a.missing)
        var b = FramingAttempt(start: PTZPosition(pan: 0, tilt: 0, zoom: 0), lens: lens)
        XCTAssertNil(b.next(after: ShotCheck(verdict: "missing")))
        XCTAssertTrue(b.missing)
        // Moving down and zooming out from fully wide.
        var c = FramingAttempt(start: PTZPosition(pan: 0, tilt: 0, zoom: 0), lens: lens)
        let p = c.next(after: ShotCheck(verdict: "adjust", right: 0, down: 0.2, zoom: "out"))!
        XCTAssertLessThan(p.tilt, 0)
        XCTAssertEqual(p.zoom, 0)
    }

    func testClaudeFindsBecomeThings() {
        let found = SurveyClaude.Found(things: [
            .init(name: " Piano ", kind: "instrument", x: 0.75, y: 0.5, width: 0.2, height: 0.1),
            .init(name: "Seats", kind: "other", x: 0.5, y: 0.9, width: 1, height: 0.2, seats: "faces"),
            .init(name: "Off the edge", kind: "screen", x: 1.4, y: 0.5, width: 0.1, height: 0.1),
            .init(name: "", kind: "screen", x: 0.5, y: 0.5, width: 0.1, height: 0.1),
        ])
        let things = SurveyClaude.things(found, at: PTZPosition(pan: 0, tilt: 0, zoom: 0), lens: lens)
        XCTAssertEqual(things.map(\.name), ["Piano", "Seats"])
        XCTAssertEqual(things[0].pan, 2400)
        XCTAssertEqual(things[0].width, 1920, accuracy: 0.01)
        XCTAssertEqual(things[0].offCentre, 0.25, accuracy: 0.001)
        XCTAssertEqual(things[1].kind, .congregation)
        XCTAssertTrue(things[1].facesShow)
    }

    func testSchemasAreJSON() throws {
        for s in [SurveyClaude.findSchema, SurveyClaude.checkSchema, SurveyClaude.spotSchema] {
            XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(s.utf8)))
        }
    }

    func testOldCameraSettingsLoadWithoutALens() throws {
        let old = #"{"id":"2F1C8E7A-1111-4C2B-9A0E-6B4F2D9C1A11","name":"Camera 1","host":"10.0.0.5"}"#
        let c = try JSONDecoder().decode(CameraConfig.self, from: Data(old.utf8))
        XCTAssertNil(c.lens)
        var withLens = c
        withLens.lens = LensCalibration(panUnitsPerWidth: 9000, tiltUnitsPerHeight: 5000, zoomSlope: -0.0001, panSign: -1)
        let again = try JSONDecoder().decode(CameraConfig.self, from: JSONEncoder().encode(withLens))
        XCTAssertEqual(again.lens, withLens.lens)
        // A lens saved with fields missing still loads.
        let partial = try JSONDecoder().decode(LensCalibration.self, from: Data(#"{"panUnitsPerWidth":8000}"#.utf8))
        XCTAssertEqual(partial.panUnitsPerWidth, 8000)
        XCTAssertEqual(partial.panSign, 1)
    }

    func testPlaceNoteLoadsAndDefaults() throws {
        var p = PlaceProposal(cameraAddress: "10.0.0.5", position: PTZPosition(pan: 0, tilt: 0, zoom: 0), seconds: 0, visits: 1,
                              name: "Piano · close", note: "Found by the room survey")
        let again = try JSONDecoder().decode(PlaceProposal.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(again.note, "Found by the room survey")
        p.note = nil
        XCTAssertNil(try JSONDecoder().decode(PlaceProposal.self, from: JSONEncoder().encode(p)).note)
    }
}

final class ImageShiftTests: XCTestCase {
    /// A picture of scattered squares, moved by (dx, dy) pixels.
    func picture(dx: Int, dy: Int) -> CGImage {
        let w = 320, h = 180
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(gray: 0.1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        var seed: UInt64 = 42
        for _ in 0..<60 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let x = Int(seed >> 33) % w, y = Int(seed >> 13) % h, s = 6 + Int(seed >> 50) % 14
            ctx.setFillColor(gray: Double(seed >> 58) / 64 + 0.2, alpha: 1)
            // CGContext's y grows upward; the picture's y grows downward, so moving down is -dy here.
            ctx.fill(CGRect(x: x + dx, y: y - dy, width: s, height: s))
        }
        return ctx.makeImage()!
    }

    func testShiftDirection() throws {
        let before = picture(dx: 0, dy: 0)
        let right = try XCTUnwrap(ImageShift.shift(from: before, to: picture(dx: 16, dy: 0)))
        XCTAssertEqual(right.dx, 16.0 / 320, accuracy: 0.01)
        XCTAssertEqual(right.dy, 0, accuracy: 0.01)
        let down = try XCTUnwrap(ImageShift.shift(from: before, to: picture(dx: 0, dy: 9)))
        XCTAssertEqual(down.dy, 9.0 / 180, accuracy: 0.01)
        XCTAssertEqual(down.dx, 0, accuracy: 0.01)
    }
}
