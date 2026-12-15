import XCTest
@testable import SpotterCore

final class InvitationPrivacyTests: XCTestCase {
    let room = SavedShot(name: "Seats", position: PTZPosition(pan: 4000, tilt: -500, zoom: 0), place: .congregation)
    let piano = SavedShot(name: "Piano", position: PTZPosition(pan: -3000, tilt: 0, zoom: 6000), place: .instrument)

    func concern(_ mode: ServiceMode = .invitation, job: CameraJob, moves: [SavedMove] = [],
                 at p: PTZPosition? = nil) -> String? {
        InvitationPrivacy.concern(mode: mode, job: job, shots: [room, piano], moves: moves, position: p)
    }

    func testCongregationShotsAreUnsafeOnlyInTheInvitation() {
        XCTAssertNotNil(concern(job: .holdShot(room.id)))
        XCTAssertNotNil(concern(job: .rotate([piano.id, room.id], seconds: 15)))
        // Worship (and every other part) may show the room.
        XCTAssertNil(concern(.worship, job: .holdShot(room.id)))
        XCTAssertNil(concern(.preaching, job: .holdShot(room.id), at: room.position))
        // Other places are fine.
        XCTAssertNil(concern(job: .holdShot(piano.id), at: piano.position))
        XCTAssertNil(concern(job: .follow(.close)))
    }

    func testPointingNearTheCongregationIsUnsafeWhateverTheJob() {
        XCTAssertNotNil(concern(job: .follow(.close), at: PTZPosition(pan: 4500, tilt: -200, zoom: 9000)))
        XCTAssertNil(concern(job: .follow(.close), at: PTZPosition(pan: 5000, tilt: -500, zoom: 0)))
    }

    func testMovesThatTakeInTheRoomAreUnsafe() {
        let sweep = SavedMove(name: "Sweep", start: piano.position, end: room.position, seconds: 20)
        let push = SavedMove(name: "Push", start: piano.position, end: PTZPosition(pan: -3000, tilt: 0, zoom: 9000), seconds: 20)
        XCTAssertNotNil(concern(job: .move(sweep.id, start: .whenLive), moves: [sweep, push]))
        XCTAssertNil(concern(job: .move(push.id, start: .whenLive), moves: [sweep, push]))
    }

    func testNoCongregationPlacesMeansNoConcern() {
        XCTAssertNil(InvitationPrivacy.concern(mode: .invitation, job: .holdShot(nil), shots: [piano], moves: [],
                                               position: room.position))
    }

    func testFollowIsNeverWideInTheInvitation() {
        var s = SpotterSettings.starter()
        s.setJob(.follow(.wide), mode: .invitation, camera: s.cameras[2].id)
        s.setJob(.follow(.wide), mode: .worship, camera: s.cameras[2].id)
        XCTAssertEqual(s.job(for: .invitation, camera: s.cameras[2]), .follow(.medium))
        XCTAssertEqual(s.job(for: .worship, camera: s.cameras[2]), .follow(.wide))
        XCTAssertEqual(s.job(for: .invitation, camera: s.cameras[0]), .follow(.close))
        XCTAssertEqual(s.job(for: .invitation, camera: s.cameras[1]), .follow(.medium))
    }

    func testDirectorNeverSuggestsOrTakesAnUnsafeCamera() {
        var d = AutoDirector(holdSeconds: 5)
        let live = AutoDirector.Candidate(input: 1, onAir: true, hasFreshVideo: true, isMovingToShot: false,
                                          isReady: true, hasTarget: true, job: .follow(.close))
        let seats = AutoDirector.Candidate(input: 2, onAir: false, hasFreshVideo: true, isMovingToShot: false,
                                           isReady: true, hasTarget: true, job: .follow(.close), privacySafe: false)
        let pianist = AutoDirector.Candidate(input: 3, onAir: false, hasFreshVideo: true, isMovingToShot: false,
                                             isReady: true, hasTarget: false, job: .holdShot(nil))
        let modes: Set<ServiceMode> = [.worship, .invitation]
        _ = d.step(now: 0, mode: .invitation, autoTakeEnabled: true, autoTakeModes: modes, candidates: [live, seats, pianist])
        let take = d.step(now: 10, mode: .invitation, autoTakeEnabled: true, autoTakeModes: modes,
                          candidates: [live, seats, pianist])
        XCTAssertEqual(take.suggestedInput, 3)
        XCTAssertTrue(take.shouldAutoTake)

        // With only the unsafe camera ready there is nothing to suggest.
        var d2 = AutoDirector(holdSeconds: 5)
        let none = d2.step(now: 10, mode: .invitation, autoTakeEnabled: true, autoTakeModes: modes, candidates: [live, seats])
        XCTAssertNil(none.suggestedInput)
        XCTAssertFalse(none.shouldAutoTake)

        // Auto-switching in the invitation only when it's turned on for it.
        var d3 = AutoDirector(holdSeconds: 5)
        _ = d3.step(now: 0, mode: .invitation, autoTakeEnabled: true, candidates: [live, pianist])
        XCTAssertFalse(d3.step(now: 10, mode: .invitation, autoTakeEnabled: true, candidates: [live, pianist]).shouldAutoTake)
    }
}

final class InvitationSettingsTests: XCTestCase {
    func testOlderSettingsLoadAndResponseMovesToTheInvitation() throws {
        let old = try JSONDecoder().decode(CueSyncConfig.self,
                                           from: Data(#"{"prayerKeywords":"prayer, communion, response"}"#.utf8))
        XCTAssertEqual(old.prayerKeywords, "prayer, communion")
        XCTAssertEqual(old.invitationKeywords, "invitation, response, altar call")
        // Someone's own prayer words stay as they wrote them.
        let own = try JSONDecoder().decode(CueSyncConfig.self, from: Data(#"{"prayerKeywords":"pray, response"}"#.utf8))
        XCTAssertEqual(own.prayerKeywords, "pray, response")
        let switcher = try JSONDecoder().decode(SwitcherConfig.self, from: Data(#"{"autoSwitchWorship":true}"#.utf8))
        XCTAssertEqual(switcher.autoSwitchModes, [.worship])
        // Shots from before places existed, and kinds from a newer Spotter.
        let shots = try JSONDecoder().decode([SavedShot].self, from: Data("""
        [{"id":"\(UUID())","name":"Pulpit","position":{"pan":1,"tilt":2,"zoom":3}},
         {"id":"\(UUID())","name":"Balcony","position":{"pan":1,"tilt":2,"zoom":3},"place":"balcony"},
         {"id":"\(UUID())","name":"Seats","position":{"pan":1,"tilt":2,"zoom":3},"place":"congregation"}]
        """.utf8))
        XCTAssertEqual(shots.map(\.place), [nil, .other, .congregation])
    }

    func testProPresenterTitlesSelectTheInvitation() {
        let cfg = CueSyncConfig()
        XCTAssertEqual(CueMatcher.mode(forTitle: "Invitation", config: cfg), .invitation)
        XCTAssertEqual(CueMatcher.mode(forTitle: "Response Time", config: cfg), .invitation)
        XCTAssertEqual(CueMatcher.mode(forTitle: "Altar Call", config: cfg), .invitation)
        XCTAssertEqual(CueMatcher.mode(forTitle: "Closing Prayer", config: cfg), .prayer)
        XCTAssertEqual(ServiceMode.serviceModes.firstIndex(of: .invitation), 2)
    }
}
