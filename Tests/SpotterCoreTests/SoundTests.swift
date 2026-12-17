import XCTest
@testable import SpotterCore

final class SoundWatchTests: XCTestCase {
    /// `quiet`: seconds since something was heard; nil if nothing ever was.
    private func facts(_ now: Double, quiet: Double?, out: Bool = true, _ mode: ServiceMode = .worship, rehearsal: Bool = false, black: Bool = false) -> SoundWatch.Facts {
        .init(sound: .init(level: -90, heardAt: quiet.map { now - $0 }, at: now), goingOut: out, mode: mode, rehearsal: rehearsal, isBlack: black)
    }

    func testSilenceWhileLive() {
        var w = SoundWatch()
        XCTAssertEqual(w.update(facts(0, quiet: 0), now: 0), [])
        _ = w.update(facts(29, quiet: 29), now: 29)
        XCTAssertNil(w.warning, "a pause in a prayer")
        XCTAssertEqual(w.update(facts(31, quiet: 31), now: 31), ["No sound from the ATEM for 30 seconds"])
        XCTAssertEqual(w.warning?.level, .serious)
        XCTAssertEqual(w.update(facts(32, quiet: 32), now: 32), [], "said once")
        XCTAssertEqual(w.update(facts(33, quiet: 0), now: 33), ["There's sound again"])
        XCTAssertNil(w.warning)
    }

    func testDeskNeverPluggedIn() {
        var w = SoundWatch()
        _ = w.update(facts(0, quiet: nil), now: 0)
        _ = w.update(facts(31, quiet: nil), now: 31)
        XCTAssertNotNil(w.warning, "live with no sound at all, ever")
        // Not live or recording: that church's sound may well go some other way.
        var other = SoundWatch()
        for t in [0.0, 100] { _ = other.update(facts(t, quiet: nil, out: false), now: t) }
        XCTAssertNil(other.warning)
    }

    func testServiceThatSpotterDoesntSendOut() {
        var w = SoundWatch()
        _ = w.update(facts(0, quiet: 0, out: false), now: 0)
        _ = w.update(facts(40, quiet: 40, out: false), now: 40)
        XCTAssertEqual(w.warning?.level, .notice)
        _ = w.update(facts(41, quiet: 41, out: false, .manual), now: 41)
        XCTAssertNil(w.warning, "the service is over")
        _ = w.update(facts(42, quiet: 42, out: false, rehearsal: true), now: 42)
        _ = w.update(facts(90, quiet: 90, out: false, rehearsal: true), now: 90)
        XCTAssertNil(w.warning)
    }

    func testStartingLateGetsTheFullTime() {
        var w = SoundWatch()
        _ = w.update(facts(100, quiet: 100, out: false, .manual), now: 100)
        _ = w.update(facts(101, quiet: 101), now: 101)
        XCTAssertNil(w.warning, "it was quiet before going live, which is fine")
        _ = w.update(facts(132, quiet: 132), now: 132)
        XCTAssertNotNil(w.warning)
    }

    func testFadedToBlackAndLostContact() {
        var w = SoundWatch()
        _ = w.update(facts(0, quiet: 0), now: 0)
        _ = w.update(facts(60, quiet: 60, black: true), now: 60)
        XCTAssertNil(w.warning)
        _ = w.update(facts(61, quiet: 61), now: 61)
        XCTAssertNil(w.warning, "just back from black")
        var lost = SoundWatch()
        let old = SoundReport(level: -90, heardAt: 0, at: 1)
        for t in [0.0, 60] { _ = lost.update(.init(sound: old, goingOut: true, mode: .worship), now: t) }
        XCTAssertNil(lost.warning, "levels that stopped coming say nothing")
        _ = lost.update(.init(sound: nil, goingOut: true, mode: .worship), now: 61)
        XCTAssertNil(lost.warning)
    }

    func testPuttingItAway() {
        var w = SoundWatch()
        _ = w.update(facts(0, quiet: 0), now: 0)
        _ = w.update(facts(40, quiet: 40), now: 40)
        w.dismiss()
        _ = w.update(facts(41, quiet: 41), now: 41)
        XCTAssertNil(w.warning)
        _ = w.update(facts(42, quiet: 42, .preaching), now: 42)
        XCTAssertNotNil(w.warning, "the next part of the service asks again")
        w.dismiss()
        _ = w.update(facts(43, quiet: 0, .preaching), now: 43)
        _ = w.update(facts(80, quiet: 37, .preaching), now: 80)
        XCTAssertNotNil(w.warning, "it went again")
    }
}

final class AtemSoundTests: XCTestCase {
    private func atem(_ setup: FakeAtem.Setup = .init(), listening: Bool = true) async throws -> (FakeAtem, AtemClient) {
        let fake = FakeAtem(setup)
        let ready = expectation(description: "listening")
        try fake.start { ready.fulfill() }
        await fulfillment(of: [ready], timeout: 5)
        let client = AtemClient(host: "127.0.0.1", port: fake.port)
        await client.listen(listening)
        await client.start()
        addTeardownBlock { await client.close(); fake.stop() }
        await wait("connects") { client.live.now.connected }
        return (fake, client)
    }

    private func wait(_ what: String, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(6)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done(), what)
    }

    func testHearsSoundAndSilence() async throws {
        let (fake, client) = try await atem()
        await wait("hears something") { client.live.now.sound?.heardAt != nil }
        let level = try XCTUnwrap(client.live.now.sound?.level)
        XCTAssertTrue((-25 ... -11).contains(level), "\(level)")
        fake.panel(hasSound: false)
        await wait("hears nothing") { client.live.now.sound?.level == -100 }
        let heard = client.live.now.sound?.heardAt
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(client.live.now.sound?.heardAt, heard)
        await client.listen(false)
        await wait("stops asking") { fake.received.filter { $0 == "SFLN" }.count == 2 }
        XCTAssertTrue(client.live.now.connected)
    }

    func testOnlyAsksWhenItShould() async throws {
        let (quiet, _) = try await atem(listening: false)
        var setup = FakeAtem.Setup()
        setup.tellsSound = false
        let (old, client) = try await atem(setup)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(quiet.received.contains("SFLN"))
        XCTAssertFalse(old.received.contains("SFLN"))
        XCTAssertFalse(client.live.now.state.tellsSound)
        XCTAssertNil(client.live.now.sound)
    }

    func testFadeToBlackIsKnown() {
        var s = AtemState()
        s.apply(AtemCommand("FtbS", [0, 0, 1, 12]))
        XCTAssertEqual(s.black, [0])
        s.apply(AtemCommand("FtbS", [0, 1, 0, 0]))
        XCTAssertEqual(s.black, [0])
        s.apply(AtemCommand("FtbS", [0, 0, 0, 0]))
        XCTAssertEqual(s.black, [])
    }

    func testSettings() throws {
        let old = try JSONDecoder().decode(RecordingConfig.self, from: Data(#"{"lowDiskMinutes":45}"#.utf8))
        XCTAssertTrue(old.warnsWhenSilent)
        XCTAssertEqual(old.silentSeconds, 30)
        var c = old
        _ = try ConnectorEdits.recording(&c, ToolArgs(["warn_when_silent": false, "silent_seconds": 60]))
        XCTAssertFalse(c.warnsWhenSilent)
        XCTAssertEqual(c.silentSeconds, 60)
        XCTAssertEqual(try JSONDecoder().decode(RecordingConfig.self, from: JSONEncoder().encode(c)), c)
    }
}
