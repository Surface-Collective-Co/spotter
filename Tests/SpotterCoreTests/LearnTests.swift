import CoreGraphics
import XCTest
@testable import SpotterCore

final class LearnTests: XCTestCase {
    // MARK: Helpers

    /// A person whose neck is at `neckY` with a torso `torso` picture heights long, centred at `x`.
    private func person(neckY: Double, torso: Double, x: Double = 0.5, knees: [CGPoint] = []) -> Detection {
        let box = CGRect(x: x - 0.1, y: neckY - BodyMeasure.boxTopAboveNeck * torso, width: 0.2,
                         height: (BodyMeasure.boxTopAboveNeck + BodyMeasure.boxBottomBelowNeck) * torso)
        let pose = BodyPoints(neck: CGPoint(x: x, y: neckY), leftHip: CGPoint(x: x - 0.03, y: neckY + torso),
                              rightHip: CGPoint(x: x + 0.03, y: neckY + torso), knees: knees)
        return Detection(box: box, confidence: 0.9, pose: pose)
    }

    private let cam = "A", other = "B"

    /// Samples at 4 a second: holds at `still` positions and moves between them.
    private func samples(_ camera: String, from t0: Double, _ steps: [(seconds: Double, to: PTZPosition, onAir: Bool?, eased: Bool)],
                         start: PTZPosition) -> [LearnSample] {
        var out: [LearnSample] = []
        var t = t0, p = start
        for step in steps {
            let n = max(1, Int(step.seconds * 4))
            for i in 1...n {
                let f = Double(i) / Double(n)
                let g = step.eased ? (1 - cos(f * .pi)) / 2 : f
                let q = PTZPosition(pan: p.pan + Int(Double(step.to.pan - p.pan) * g), tilt: p.tilt + Int(Double(step.to.tilt - p.tilt) * g),
                                    zoom: p.zoom + Int(Double(step.to.zoom - p.zoom) * g))
                out.append(LearnSample(t: t + Double(i) * 0.25, camera: camera, position: q, onAir: step.onAir))
            }
            t += Double(n) * 0.25
            p = step.to
        }
        return out
    }

    private func recording(_ samples: [LearnSample], mode: ServiceMode = .worship, cameras: [String] = ["A"],
                           pictures: [String: [Double]] = [:], shots: [SavedShot] = []) -> LearnRecording {
        let info = LearnSessionInfo(kind: .recording, started: Date(timeIntervalSince1970: 0),
                                    cameras: cameras.map { LearnCamera(key: $0, name: "Camera \($0)", shots: shots) })
        return LearnRecording(info: info, samples: samples, events: [LearnEvent(t: 0, kind: .mode, mode: mode)], pictures: pictures)
    }

    private let home = PTZPosition(pan: 0, tilt: 0, zoom: 0)

    // MARK: Reading shots

    func testClassifyBySizeOfCut() {
        XCTAssertEqual(ShotSize.classify(cutBelowNeck: 0.45), .headshot)
        XCTAssertEqual(ShotSize.classify(cutBelowNeck: 1.0), .medium)
        XCTAssertEqual(ShotSize.classify(cutBelowNeck: 1.6), .cowboy)
        XCTAssertEqual(ShotSize.classify(cutBelowNeck: 3.0), .full)
        XCTAssertEqual(ShotSize.classify(cutBelowNeck: 6), .wide)
    }

    func testReadsCowboyAndIgnoresFrontRowBacks() {
        let main = person(neckY: 0.4, torso: 0.4)
        let back = Detection(box: CGRect(x: 0.1, y: 0.6, width: 0.4, height: 0.4), confidence: 0.9)
        let r = ShotReader.read([back, main])
        XCTAssertEqual(r.size, .cowboy)
        XCTAssertEqual(r.headroom ?? 0, 0.4 - 0.66 * 0.4, accuracy: 0.001)
        XCTAssertEqual(r.placement, .centre)
        XCTAssertEqual(r.people, 1, "backs of the front rows aren't counted")
        XCTAssertNil(r.cutAt)
    }

    func testWideFullAndCrowd() {
        XCTAssertEqual(ShotReader.read([person(neckY: 0.3, torso: 0.07)]).size, .wide, "small in the picture")
        XCTAssertEqual(ShotReader.read([person(neckY: 0.35, torso: 0.2)]).size, .wide, "whole body with room around it")
        XCTAssertEqual(ShotReader.read([person(neckY: 0.2, torso: 0.24)]).size, .full)
        let crowd = (0..<6).map { person(neckY: 0.4, torso: 0.2, x: 0.1 + Double($0) * 0.15) }
        XCTAssertEqual(ShotReader.read(crowd).size, .wide)
        XCTAssertEqual(ShotReader.read([]).size, .wide)
        XCTAssertFalse(ShotReader.read([]).hasPerson)
    }

    func testFindsKneeCuts() {
        let r = ShotReader.read([person(neckY: 0.3, torso: 0.36, knees: [CGPoint(x: 0.5, y: 0.96)])])
        XCTAssertEqual(r.cutAt, "knees")
    }

    func testHeadroomAndPlacementChoices() {
        XCTAssertEqual(ShotReading(size: .medium, cutTorsos: 1, headroom: 0.04, x: 0.3).headroomChoice, .less)
        XCTAssertEqual(ShotReading(size: .medium, cutTorsos: 1, headroom: 0.09, x: 0.5).headroomChoice, .normal)
        XCTAssertEqual(ShotReading(size: .medium, cutTorsos: 1, headroom: 0.2, x: 0.7).headroomChoice, .more)
        XCTAssertEqual(ShotReading(size: .medium, cutTorsos: 1, headroom: 0.09, x: 0.3).placement, .leftThird)
        XCTAssertEqual(ShotReading(size: .medium, cutTorsos: 1, headroom: 0.09, x: 0.7).placement, .rightThird)
    }

    // MARK: Moves

    func testSlowEasedMoveIsGood() {
        let ss = samples(cam, from: 0, [(5, home, true, false), (4, PTZPosition(pan: 1600, tilt: 0, zoom: 0), true, true),
                                        (5, PTZPosition(pan: 1600, tilt: 0, zoom: 0), true, false)], start: home)
        let r = LearnAnalyzer.analyze(recording(ss), readings: [:])
        XCTAssertEqual(r.moves.count, 1)
        XCTAssertTrue(r.moves[0].eased)
        XCTAssertLessThan(r.moves[0].peakWidthsPerSecond, 0.5)
        XCTAssertTrue(r.findings.contains { $0.kind == .goodMove && !$0.weak })
    }

    func testFastLiveMoveIsWeak() {
        let ss = samples(cam, from: 0, [(5, home, true, false), (1, PTZPosition(pan: 9600, tilt: 0, zoom: 0), true, true),
                                        (5, PTZPosition(pan: 9600, tilt: 0, zoom: 0), true, false)], start: home)
        let r = LearnAnalyzer.analyze(recording(ss), readings: [:])
        XCTAssertTrue(r.findings.contains { $0.kind == .fastMove && $0.weak })
    }

    func testSuddenStartIsWeakButFastOffAirMoveIsFine() {
        let sudden = samples(cam, from: 0, [(5, home, true, false), (3, PTZPosition(pan: 3000, tilt: 0, zoom: 0), true, false),
                                            (5, PTZPosition(pan: 3000, tilt: 0, zoom: 0), true, false)], start: home)
        XCTAssertTrue(LearnAnalyzer.analyze(recording(sudden), readings: [:]).findings.contains { $0.kind == .abruptMove })
        let offAir = samples(cam, from: 0, [(5, home, false, false), (1, PTZPosition(pan: 9600, tilt: 0, zoom: 0), false, true),
                                            (5, PTZPosition(pan: 9600, tilt: 0, zoom: 0), false, false)], start: home)
        XCTAssertFalse(LearnAnalyzer.analyze(recording(offAir), readings: [:]).findings.contains { $0.weak })
    }

    // MARK: Cuts

    func testShortShotAndUnsettledCut() {
        let p2 = PTZPosition(pan: 2000, tilt: 0, zoom: 0)
        // A is live 0–20 s and again from 23 s; B is taken at 19 s while still moving. Later B is
        // live again for only 2.5 s.
        var ss = samples(cam, from: 0, [(20, home, true, false), (3, home, false, false), (17, home, true, false),
                                        (1.5, home, false, false), (20, home, true, false)], start: home)
        ss += samples(other, from: 0, [(19, home, false, false), (2, p2, true, true), (1, p2, true, false), (17, p2, false, false),
                                       (2, p2, true, false), (20, p2, false, false)], start: home)
        let r = LearnAnalyzer.analyze(recording(ss.sorted { $0.t < $1.t }, cameras: [cam, other]), readings: [:])
        XCTAssertTrue(r.findings.contains { $0.camera == other && $0.kind == .unsettledCut }, "\(r.findings.map(\.kind))")
        XCTAssertTrue(r.findings.contains { $0.camera == other && $0.kind == .shortShot })
        XCTAssertTrue(r.knowsOnAir)
    }

    // MARK: Framing and the invitation

    func testCongregationInTheInvitationIsSerious() {
        let ss = samples(cam, from: 0, [(30, home, true, false)], start: home)
        let crowd = ShotReading(size: .wide, people: 7)
        let rec = recording(ss, mode: .invitation, pictures: [cam: [10]])
        let r = LearnAnalyzer.analyze(rec, readings: [LearnAnalyzer.key(cam, 10): crowd])
        XCTAssertEqual(r.findings.first?.kind, .congregation)
        XCTAssertTrue(r.findings.first?.serious ?? false)
        XCTAssertTrue(LearnReport.make(r).direct.contains("IMPORTANT"))

        // A saved congregation shot near where the camera points counts too.
        let shot = SavedShot(name: "Seats", position: home, place: .congregation)
        let r2 = LearnAnalyzer.analyze(recording(ss, mode: .invitation, shots: [shot]), readings: [:])
        XCTAssertTrue(r2.findings.contains { $0.kind == .congregation })
    }

    func testFramingProblems() {
        let ss = samples(cam, from: 0, [(30, home, true, false)], start: home)
        let rec = recording(ss, pictures: [cam: [10]])
        func kinds(_ reading: ShotReading) -> [LearnFinding.Kind] {
            LearnAnalyzer.analyze(rec, readings: [LearnAnalyzer.key(cam, 10): reading]).findings.map(\.kind)
        }
        XCTAssertTrue(kinds(ShotReading(size: .medium, cutTorsos: 1, headroom: -0.05, x: 0.5, people: 1)).contains(.headCut))
        XCTAssertTrue(kinds(ShotReading(size: .medium, cutTorsos: 1, headroom: 0.4, x: 0.5, people: 1)).contains(.emptyHeadroom))
        XCTAssertTrue(kinds(ShotReading(size: .full, cutTorsos: 2.9, headroom: 0.08, x: 0.5, people: 1, cutAt: "ankles")).contains(.jointCut))
        XCTAssertEqual(kinds(ShotReading(size: .medium, cutTorsos: 1, headroom: 0.09, x: 0.5, people: 1)), [.goodShot])
    }

    // MARK: Styles and advice

    func testRepeatedFramingsAreAveragedIntoAStyle() {
        let a = PTZPosition(pan: 1000, tilt: 100, zoom: 5000), b = PTZPosition(pan: 1100, tilt: 120, zoom: 5200)
        let away = PTZPosition(pan: -5000, tilt: 0, zoom: 0)
        let ss = samples(cam, from: 0, [(1, a, nil, true), (40, a, nil, false), (3, away, nil, true), (20, away, nil, false),
                                        (3, b, nil, true), (40, b, nil, false), (3, away, nil, true), (20, away, nil, false),
                                        (3, a, nil, true), (40, a, nil, false)], start: a)
        var pictures: [Double] = []
        var readings: [String: ShotReading] = [:]
        let cowboy = ShotReading(size: .cowboy, cutTorsos: 1.5, headroom: 0.08, x: 0.62, people: 1)
        for t in [20.0, 87, 154] { pictures.append(t); readings[LearnAnalyzer.key(cam, t)] = cowboy }
        let r = LearnAnalyzer.analyze(recording(ss, mode: .preaching, pictures: [cam: pictures]), readings: readings)
        let style = r.styles.first { $0.reading.size == .cowboy }
        XCTAssertEqual(style?.count, 3)
        XCTAssertEqual(Double(style?.position.pan ?? 0), 1033, accuracy: 15)
        XCTAssertEqual(style?.moments, [.preaching])
        XCTAssertNotNil(style?.pictureTime)

        // Three good shots, two minutes: worth adopting (time held counts, since live is unknown).
        let advice = r.framing.first
        XCTAssertEqual(advice?.size, .cowboy)
        XCTAssertEqual(advice?.mode, .preaching)
        XCTAssertEqual(advice?.framing.placement, .rightThird)
        XCTAssertEqual(advice?.framing.headroom, .normal)
    }

    func testRushedMoveDoesNotSpoilTheShotsAroundIt() {
        let a = PTZPosition(pan: 1000, tilt: 100, zoom: 5000), b = PTZPosition(pan: 9000, tilt: 100, zoom: 5000)
        // Live: hold a, rush to b, hold b, rush back to a, hold a.
        let ss = samples(cam, from: 0, [(12, a, true, false), (0.5, b, true, false), (12, b, true, false),
                                        (0.5, a, true, false), (12, a, true, false)], start: a)
        var readings: [String: ShotReading] = [:]
        var pictures: [Double] = []
        for t in [6.0, 18, 31] { pictures.append(t); readings[LearnAnalyzer.key(cam, t)] = ShotReading(size: .medium, cutTorsos: 1.0, headroom: 0.12, x: 0.5, people: 1) }
        let r = LearnAnalyzer.analyze(recording(ss, mode: .preaching, pictures: [cam: pictures]), readings: readings)
        XCTAssertTrue(r.findings.contains { $0.kind == .fastMove && $0.weak })
        XCTAssertEqual(r.styles.first { $0.reading.size == .medium }?.count, 2, "the two shots at a still make a style")
    }

    func testTooLittleEvidenceAdoptsNothing() {
        let a = PTZPosition(pan: 1000, tilt: 100, zoom: 5000)
        let ss = samples(cam, from: 0, [(1, a, nil, true), (40, a, nil, false)], start: a)
        let r = LearnAnalyzer.analyze(recording(ss, mode: .preaching, pictures: [cam: [20]]),
                                      readings: [LearnAnalyzer.key(cam, 20): ShotReading(size: .cowboy, cutTorsos: 1.5, headroom: 0.08, x: 0.5, people: 1)])
        XCTAssertTrue(r.framing.isEmpty)
        XCTAssertNil(r.worshipHold)
    }

    // MARK: Reports and storage

    func testReportsArePlainAndCoachingHasNoTimes() {
        let ss = samples(cam, from: 0, [(5, home, true, false), (1, PTZPosition(pan: 9600, tilt: 0, zoom: 0), true, true),
                                        (30, PTZPosition(pan: 9600, tilt: 0, zoom: 0), true, false)], start: home)
        let r = LearnAnalyzer.analyze(recording(ss), readings: [:])
        let change = LearnedChange(what: .worshipHold(before: 16, after: 12))
        let report = LearnReport.make(r, changes: [change], timeZone: TimeZone(identifier: "Pacific/Honolulu")!)
        XCTAssertTrue(report.direct.contains("Camera A"))
        XCTAssertTrue(report.direct.contains("Better:"))
        XCTAssertTrue(report.direct.contains("now stay up 12 seconds"))
        XCTAssertNil(report.coaching.range(of: #"\d:\d\d"#, options: .regularExpression), "coaching notes have no times")
        XCTAssertFalse(report.coaching.contains("Camera A"), "coaching notes don't point at a camera (or its operator)")
        XCTAssertTrue(report.coaching.contains("move slowly"))
    }

    func testLogRoundTripAndPrune() throws {
        let settings = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: settings.deletingLastPathComponent()) }
        for i in 0..<3 {
            let log = LearnLog(folder: LearnLog.folder(settingsURL: settings, date: Date(timeIntervalSince1970: Double(i) * 86400)))
            log.write(info: LearnSessionInfo(kind: .service, started: Date(), cameras: [LearnCamera(key: "A", name: "Camera A")]))
            log.add(LearnSample(t: 1, camera: "A", position: home, onAir: true, mode: .worship))
            log.add(LearnSample(t: 2, camera: "A", position: home, onAir: false, mode: .worship))
            log.add(LearnEvent(t: 1.5, kind: .cut, camera: "A"))
            log.addPicture(Data([1, 2, 3]), camera: "A", at: 1.25)
        }
        let sessions = LearnLog.sessions(settingsURL: settings)
        XCTAssertEqual(sessions.count, 3)
        let rec = try XCTUnwrap(LearnLog(folder: sessions[0]).read())
        XCTAssertEqual(rec.samples.count, 2)
        XCTAssertEqual(rec.events.first?.kind, .cut)
        XCTAssertEqual(rec.pictures["A"], [1.25])
        XCTAssertEqual(LearnLog(folder: sessions[0]).picture(camera: "A", at: 1.25), Data([1, 2, 3]))
        LearnLog.prune(settingsURL: settings, keep: 2)
        XCTAssertEqual(LearnLog.sessions(settingsURL: settings).count, 2)
    }
}
