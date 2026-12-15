import Foundation
import XCTest
@testable import SpotterCore

final class LearnAdoptionTests: XCTestCase {
    private func setup() -> (SpotterSettings, CameraConfig, CameraConfig) {
        let a = CameraConfig(name: "Center", host: "10.0.0.1")
        let b = CameraConfig(name: "Left", host: "10.0.0.2")
        var s = SpotterSettings(cameras: [a, b], jobs: [:], switcher: SwitcherConfig(), mode: .preaching)
        s.setJob(.follow(.medium), mode: .preaching, camera: a.id)
        s.setJob(.stayPut, mode: .preaching, camera: b.id)
        s.worshipHoldSeconds = 16
        return (s, a, b)
    }

    private func result(_ s: SpotterSettings, framing: [FramingAdvice], hold: Int? = nil) -> LearnResult {
        LearnResult(info: LearnSessionInfo(kind: .service, started: Date(), cameras: s.cameras.map(LearnCamera.init)),
                    knowsOnAir: true, start: 0, end: 100, findings: [], styles: [], moveStyles: [], framing: framing,
                    worshipHold: hold, jobs: [], usage: [], holds: [], moves: [])
    }

    func testOnlyChangesCamerasAlreadyFollowing() {
        let (s, a, b) = setup()
        let r = result(s, framing: [
            FramingAdvice(camera: a.id.uuidString, mode: .preaching, size: .cowboy, framing: FollowFraming(placement: .rightThird), seconds: 600, count: 10),
            FramingAdvice(camera: b.id.uuidString, mode: .preaching, size: .close, framing: FollowFraming(), seconds: 600, count: 10),
        ], hold: 24)
        let plan = LearnAdoption.plan(r, settings: s)
        XCTAssertEqual(plan.count, 2, "the following camera's framing and the worship hold; never the held camera")
        var t = s
        for c in plan { XCTAssertTrue(LearnAdoption.apply(c, to: &t)) }
        XCTAssertEqual(t.job(for: .preaching, camera: t.cameras[0]), .follow(.cowboy))
        XCTAssertEqual(t.framing(for: .preaching, camera: a.id).placement, .rightThird)
        XCTAssertEqual(t.job(for: .preaching, camera: t.cameras[1]), .stayPut)
        XCTAssertEqual(t.worshipHoldSeconds, 24)
    }

    func testNoChangeWhenAlreadyTheSame() {
        let (s, a, _) = setup()
        let r = result(s, framing: [FramingAdvice(camera: a.id.uuidString, mode: .preaching, size: .medium, framing: FollowFraming(), seconds: 600, count: 10)], hold: 17)
        XCTAssertTrue(LearnAdoption.plan(r, settings: s).isEmpty, "same framing, and a hold within 2 seconds")
    }

    func testNeverWideInTheInvitation() {
        var (s, a, _) = setup()
        s.setJob(.follow(.medium), mode: .invitation, camera: a.id)
        let r = result(s, framing: [FramingAdvice(camera: a.id.uuidString, mode: .invitation, size: .wide, framing: FollowFraming(), seconds: 600, count: 10)])
        XCTAssertTrue(LearnAdoption.plan(r, settings: s).isEmpty)
    }

    func testUndoPutsBackAndRefusesAfterALaterEdit() {
        let (s, a, _) = setup()
        let r = result(s, framing: [FramingAdvice(camera: a.id.uuidString, mode: .preaching, size: .cowboy, framing: FollowFraming(headroom: .more), seconds: 600, count: 10)], hold: 30)
        let plan = LearnAdoption.plan(r, settings: s)
        var t = s
        for c in plan { LearnAdoption.apply(c, to: &t) }

        var undone = t
        for c in plan { XCTAssertTrue(LearnAdoption.undo(c, in: &undone)) }
        XCTAssertEqual(undone.job(for: .preaching, camera: undone.cameras[0]), .follow(.medium))
        XCTAssertEqual(undone.framing(for: .preaching, camera: a.id), FollowFraming())
        XCTAssertEqual(undone.worshipHoldSeconds, 16)

        // Someone changed them again since: undo leaves them alone.
        var edited = t
        edited.setJob(.follow(.close), mode: .preaching, camera: a.id)
        edited.worshipHoldSeconds = 40
        for c in plan { XCTAssertFalse(LearnAdoption.undo(c, in: &edited)) }
        XCTAssertEqual(edited.job(for: .preaching, camera: edited.cameras[0]), .follow(.close))
        XCTAssertEqual(edited.worshipHoldSeconds, 40)
    }

    func testApplyRefusesWhenSettingChangedBeforeAdopting() {
        let (s, a, _) = setup()
        let r = result(s, framing: [FramingAdvice(camera: a.id.uuidString, mode: .preaching, size: .cowboy, framing: FollowFraming(), seconds: 600, count: 10)])
        let plan = LearnAdoption.plan(r, settings: s)
        var t = s
        t.setJob(.follow(.close), mode: .preaching, camera: a.id)
        XCTAssertFalse(LearnAdoption.apply(plan[0], to: &t))
        XCTAssertEqual(t.job(for: .preaching, camera: t.cameras[0]), .follow(.close))
    }

    func testLearnConfigDecodesForgivingly() throws {
        let old = try JSONDecoder().decode(SpotterSettings.self, from: Data(#"{"cameras":[]}"#.utf8))
        XCTAssertEqual(old.learn, LearnConfig())
        XCTAssertTrue(old.learn.adoptChanges)
        XCTAssertFalse(old.learn.quietLearning)
        let partial = try JSONDecoder().decode(SpotterSettings.self, from: Data(#"{"learn":{"quietLearning":true,"adoptChanges":"yes"}}"#.utf8))
        XCTAssertTrue(partial.learn.quietLearning)
        XCTAssertTrue(partial.learn.adoptChanges)
        var s = SpotterSettings(cameras: [])
        s.learn = LearnConfig(quietLearning: true, adoptChanges: false)
        let back = try JSONDecoder().decode(SpotterSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.learn, s.learn)
    }

    func testOutcomeSavesAndReads() throws {
        let (s, a, _) = setup()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = LearnLog(folder: dir)
        log.write(info: LearnSessionInfo(kind: .quiet, started: Date(), cameras: s.cameras.map(LearnCamera.init)))
        let r = result(s, framing: [FramingAdvice(camera: a.id.uuidString, mode: .preaching, size: .cowboy, framing: FollowFraming(), seconds: 600, count: 10)])
        let changes = LearnAdoption.plan(r, settings: s)
        let o = LearnOutcome(result: r, report: LearnReport.make(r, changes: changes), changes: changes, names: ["x": "Pulpit"])
        log.save(o)
        XCTAssertEqual(log.outcome(), o)
        XCTAssertEqual(log.info()?.kind, .quiet)
    }

    func testPhoneLearnAction() {
        XCTAssertEqual(CompanionAction.decode(Data(#"{"action":"learn","on":true}"#.utf8)), .learn(true))
        XCTAssertEqual(CompanionAction.decode(Data(#"{"action":"learn","on":false}"#.utf8)), .learn(false))
        XCTAssertNil(CompanionAction.decode(Data(#"{"action":"learn"}"#.utf8)))
    }

    func testStreamDeckLearnPaths() {
        XCTAssertEqual(RemoteControlRouter.parse(requestLine: "POST /learn/on HTTP/1.1"), .learn(true))
        XCTAssertEqual(RemoteControlRouter.parse(requestLine: "GET /learn/off HTTP/1.1"), .learn(false))
        XCTAssertNil(RemoteControlRouter.parse(requestLine: "GET /learn/maybe HTTP/1.1"))
    }

    func testLearnToolsAreListed() {
        let names = Set(SpotterTools.list.compactMap { $0["name"] as? String })
        for n in ["learn_mode", "get_learn_report", "list_shot_styles", "save_shot_style", "undo_learned_change", "use_suggested_job"] {
            XCTAssertTrue(names.contains(n), n)
        }
    }
}
