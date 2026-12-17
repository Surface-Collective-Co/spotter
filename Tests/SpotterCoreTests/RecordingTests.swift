import XCTest
@testable import SpotterCore

final class RecordingWatchTests: XCTestCase {
    private func report(_ recording: Bool = false, left: Int? = 7200, fault: RecorderReport.Fault? = nil, connected: Bool = true) -> RecorderReport {
        var r = RecorderReport()
        r.connected = connected; r.isRecording = recording; r.secondsLeft = left; r.fault = fault
        return r
    }
    private func facts(_ reports: [RecorderReport], _ mode: ServiceMode = .worship, rehearsal: Bool = false, stream: StreamReport? = nil) -> RecordingWatch.Facts {
        .init(recorders: reports.enumerated().map { .init(id: "\($0.offset)", name: "Deck \($0.offset + 1)", report: $0.element) },
              stream: stream, mode: mode, rehearsal: rehearsal)
    }
    private func stream(_ phase: StreamReport.Phase, connected: Bool = true) -> StreamReport {
        var s = StreamReport()
        s.phase = phase; s.connected = connected; s.service = "YouTube"
        return s
    }

    func testSaysWhenNothingIsRecordingInAService() {
        var w = RecordingWatch()
        _ = w.update(facts([report()], .manual), now: 0)
        _ = w.update(facts([report()], .manual), now: 500)
        XCTAssertEqual(w.warnings, [], "nothing to say before the service")
        _ = w.update(facts([report()]), now: 501)
        XCTAssertEqual(w.warnings, [], "time to press Record")
        _ = w.update(facts([report()]), now: 520)
        XCTAssertEqual(w.warnings.map(\.text), ["Nothing is recording. Press Record."])
        XCTAssertEqual(w.warnings.first?.level, .serious)
        // Moving on to the next part doesn't buy more time.
        _ = w.update(facts([report()], .preaching), now: 521)
        XCTAssertEqual(w.warnings.count, 1)
        XCTAssertEqual(w.update(facts([report(true)], .preaching), now: 522), ["Deck 1 started recording"])
        XCTAssertEqual(w.warnings, [])
        XCTAssertEqual(w.since("0"), 522)
    }

    func testQuietInRehearsalAndWithNoRecorders() {
        var w = RecordingWatch()
        for t in [0.0, 100] { _ = w.update(facts([report()], rehearsal: true), now: t) }
        XCTAssertEqual(w.warnings, [])
        var none = RecordingWatch()
        for t in [0.0, 100] { _ = none.update(facts([]), now: t) }
        XCTAssertEqual(none.warnings, [])
    }

    func testOneOfTwoNotRecordingAndWhy() {
        var w = RecordingWatch()
        for t in [0.0, 30] { _ = w.update(facts([report(true), report(left: nil, fault: .noDisk)]), now: t) }
        XCTAssertEqual(w.warnings.map(\.text), ["Deck 2 isn't recording: it has no disk."])
        XCTAssertNil(w.since("0"), "it was already going, so nobody knows since when")
    }

    func testAStopNobodyAskedFor() {
        var w = RecordingWatch()
        _ = w.update(facts([report(true)]), now: 0)
        let said = w.update(facts([report(left: 0, fault: .diskFull)]), now: 1)
        XCTAssertEqual(said, ["Deck 1 stopped recording, and nobody pressed Stop in Spotter"])
        XCTAssertEqual(w.warnings.map(\.text), ["Deck 1 stopped recording: it has a full disk."])
        XCTAssertTrue(w.warnings[0].canDismiss)
        _ = w.update(facts([report()]), now: 4000)
        XCTAssertEqual(w.warnings.count, 1, "it stays up as long as the service goes on")
        w.dismiss("0")
        _ = w.update(facts([report()]), now: 4001)
        XCTAssertEqual(w.warnings, [])
        _ = w.update(facts([report()], .prayer), now: 4002)
        XCTAssertEqual(w.warnings.map(\.text), ["Nothing is recording. Press Record."], "but the next part of the service asks again")
    }

    func testHandsOffForgetsAnOldStop() {
        var w = RecordingWatch()
        _ = w.update(facts([report(true)], .manual), now: 0)
        _ = w.update(facts([report()], .manual), now: 1)
        XCTAssertEqual(w.warnings.count, 1, "Hands Off can be in the middle of a service")
        _ = w.update(facts([report()], .manual), now: 400)
        XCTAssertEqual(w.warnings, [])
        _ = w.update(facts([report()]), now: 8000)
        _ = w.update(facts([report()]), now: 8020)
        XCTAssertEqual(w.warnings.map(\.text), ["Nothing is recording. Press Record."], "the next service starts afresh")
    }

    func testStopWithAnotherRecorderSwitchedOff() {
        var w = RecordingWatch()
        for t in [0.0, 20] { _ = w.update(facts([report(true), report(connected: false)]), now: t) }
        w.expectStop()
        w.stopFailed("1")
        _ = w.update(facts([report(), report(connected: false)]), now: 21)
        XCTAssertEqual(w.warnings.map(\.text), ["Can't reach Deck 2, so Spotter can't tell whether it's recording."])
    }

    func testPuttingOneWarningAwayLeavesTheRest() {
        var w = RecordingWatch()
        _ = w.update(facts([report(true), report(true)], stream: stream(.live)), now: 0)
        _ = w.update(facts([report(), report()], stream: stream(.off)), now: 20)
        XCTAssertEqual(w.warnings.count, 3)
        w.dismiss("0")
        _ = w.update(facts([report(), report()], stream: stream(.off)), now: 21)
        XCTAssertEqual(w.warnings.compactMap(\.about), ["1", RecordingWatch.streamID])
        // Putting the stream's away says nothing about a recording that's missing.
        var n = RecordingWatch()
        _ = n.update(facts([report()], stream: stream(.live)), now: 0)
        _ = n.update(facts([report()], stream: stream(.off)), now: 20)
        n.dismiss(RecordingWatch.streamID)
        n.dismiss("0")
        _ = n.update(facts([report()], stream: stream(.off)), now: 21)
        XCTAssertEqual(n.warnings.map(\.text), ["Nothing is recording. Press Record."])
    }

    func testRecordThatFailedIsMissedAgain() {
        var w = RecordingWatch()
        _ = w.update(facts([report(true)]), now: 0)
        w.expectStop()
        _ = w.update(facts([report()]), now: 20)
        XCTAssertEqual(w.warnings, [])
        w.expectStart()
        _ = w.update(facts([report(fault: .noDisk)]), now: 21)
        XCTAssertEqual(w.warnings.map(\.text), ["Nothing is recording. Deck 1 has no disk."])
    }

    func testANewAddressIsANewRecorder() {
        var w = RecordingWatch()
        _ = w.update(facts([report(true)], .manual), now: 0)
        w.forget("0")
        XCTAssertEqual(w.update(facts([report()], .manual), now: 1), [])
        XCTAssertEqual(w.warnings, [])
    }

    func testGivingUpOnGoingLive() {
        var w = RecordingWatch()
        _ = w.update(facts([], stream: stream(.off)), now: 0)
        _ = w.update(facts([], stream: stream(.connecting)), now: 1)
        XCTAssertEqual(w.update(facts([], stream: stream(.off)), now: 5), ["The ATEM stopped trying to go live"])
        XCTAssertTrue(w.warnings.first?.text.contains("not live") == true)
        _ = w.update(facts([], stream: stream(.connecting)), now: 6)
        w.expectStreamEnd()
        XCTAssertEqual(w.update(facts([], stream: stream(.off)), now: 7), [])
        XCTAssertEqual(w.warnings, [])
    }

    func testPressingStopIsNotAProblem() {
        var w = RecordingWatch()
        _ = w.update(facts([report(true)]), now: 0)
        w.expectStop()
        XCTAssertEqual(w.update(facts([report()]), now: 1), ["Deck 1 stopped recording"])
        _ = w.update(facts([report()]), now: 100)
        XCTAssertEqual(w.warnings, [])
        // When Stop didn't work, stopping it by hand soon after is no surprise.
        _ = w.update(facts([report(true)]), now: 101)
        w.expectStop()
        w.stopFailed("0")
        _ = w.update(facts([report(true)]), now: 102)
        XCTAssertEqual(w.update(facts([report()]), now: 160), ["Deck 1 stopped recording"])
        XCTAssertEqual(w.warnings, [])
        // Much later it is one.
        _ = w.update(facts([report(true)]), now: 170)
        w.expectStop()
        w.stopFailed("0")
        _ = w.update(facts([report(true)]), now: 171)
        _ = w.update(facts([report()]), now: 600)
        XCTAssertEqual(w.warnings.count, 1)
    }

    func testDiskFillingUp() {
        var w = RecordingWatch()
        _ = w.update(facts([report(true, left: 1801)]), now: 0)
        XCTAssertEqual(w.warnings, [])
        XCTAssertEqual(w.update(facts([report(true, left: 1500)]), now: 1), ["Deck 1 is running out of disk: 25 min left"])
        XCTAssertEqual(w.warnings, [RecordingWarning(level: .notice, text: "Deck 1 has room for only 25 min more.")])
        XCTAssertEqual(w.update(facts([report(true, left: 300)]), now: 2), [], "said once")
        XCTAssertEqual(w.warnings.first?.level, .serious)
        _ = w.update(facts([report(true, left: nil)]), now: 3)
        XCTAssertEqual(w.warnings, [], "a recorder that doesn't say isn't full")
    }

    func testLosingARecorder() {
        var w = RecordingWatch()
        _ = w.update(facts([report(true)], .manual), now: 0)
        _ = w.update(facts([report(connected: false)], .manual), now: 1)
        XCTAssertEqual(w.warnings, [], "a moment to come back")
        _ = w.update(facts([report(connected: false)], .manual), now: 10)
        XCTAssertEqual(w.warnings.map(\.text), ["Can't reach Deck 1, so Spotter can't tell whether it's recording."])
        // It recorded all along.
        XCTAssertEqual(w.update(facts([report(true)], .manual), now: 11), [])
        XCTAssertEqual(w.warnings, [])
        // It stopped while nobody could see it.
        _ = w.update(facts([report(connected: false)], .manual), now: 12)
        _ = w.update(facts([report()], .manual), now: 30)
        XCTAssertTrue(w.warnings.first?.text.hasPrefix("Deck 1 stopped recording") == true)
    }

    func testStillGoingAfterHandsOff() {
        var w = RecordingWatch()
        _ = w.update(facts([report(true)], stream: stream(.live)), now: 0)
        _ = w.update(facts([report(true)], .manual, stream: stream(.live)), now: 10)
        _ = w.update(facts([report(true)], .manual, stream: stream(.live)), now: 609)
        XCTAssertEqual(w.warnings, [])
        _ = w.update(facts([report(true)], .manual, stream: stream(.live)), now: 611)
        XCTAssertEqual(w.warnings.map(\.text), ["Still live and recording. If the service is over, press End stream and Stop."])
    }

    func testTheLiveStream() {
        var w = RecordingWatch()
        _ = w.update(facts([], stream: stream(.off)), now: 0)
        _ = w.update(facts([], stream: stream(.off)), now: 100)
        XCTAssertEqual(w.warnings, [], "not every service goes live")
        _ = w.update(facts([], stream: stream(.connecting)), now: 101)
        XCTAssertEqual(w.warnings, [])
        _ = w.update(facts([], stream: stream(.connecting)), now: 125)
        XCTAssertTrue(w.warnings.first?.text.contains("still can't reach YouTube") == true)
        XCTAssertEqual(w.update(facts([], stream: stream(.live)), now: 126), ["Live on YouTube"])
        XCTAssertEqual(w.warnings, [])
        XCTAssertEqual(w.update(facts([], stream: stream(.connecting)), now: 130), ["The live stream dropped"])
        XCTAssertTrue(w.warnings.first?.text.contains("trying to reconnect") == true)
        XCTAssertEqual(w.update(facts([], stream: stream(.live)), now: 135), ["The live stream is back"])
        _ = w.update(facts([], stream: stream(.live, connected: false)), now: 136)
        XCTAssertTrue(w.warnings.first?.text.hasPrefix("Lost contact") == true)
        _ = w.update(facts([], stream: stream(.off)), now: 140)
        XCTAssertEqual(w.warnings.map(\.text), ["The live stream stopped, and nobody ended it in Spotter."])
        // Ending it on purpose is fine.
        _ = w.update(facts([], stream: stream(.live)), now: 150)
        w.expectStreamEnd()
        _ = w.update(facts([], stream: stream(.stopping)), now: 151)
        _ = w.update(facts([], stream: stream(.off)), now: 152)
        XCTAssertEqual(w.warnings, [])
    }

    func testWords() {
        XCTAssertEqual([20, 1500, 3600, 11_400].map(RecordingWords.timeLeft), ["under a minute", "25 min", "1 h", "3 h 10 min"])
        XCTAssertEqual(RecordingWords.clock(2530), "0:42:10")
    }
}

final class HyperDeckTests: XCTestCase {
    func testReadsAnswersInPieces() {
        var r = HyperDeckReader()
        let text = "500 connection info:\r\nprotocol version: 1.11\r\nmodel: HyperDeck Studio HD Plus\r\n\r\n200 ok\r\n105 no disk\r\n202 slot info:\nslot id: 1\nurl: smb://a/b\n\n"
        var out: [HyperDeckReply] = []
        for b in text.utf8 { out += r.take(Data([b])) }
        XCTAssertEqual(out.map(\.code), [500, 200, 105, 202])
        XCTAssertEqual(out[0].values["model"], "HyperDeck Studio HD Plus")
        XCTAssertEqual(out[2].text, "no disk")
        XCTAssertEqual(out[3].values["url"], "smb://a/b")
        XCTAssertEqual(r.take(Data("hello\r\n999 what\r\n\r\n".utf8)), [])
    }

    func testDisksAddUp() {
        func slot(_ status: String, _ seconds: String?, blocked: String = "false") -> HyperDeckSlot {
            var v = ["status": status, "blocked": blocked]
            v["recording time"] = seconds
            return HyperDeckSlot(HyperDeckReply(code: 202, text: "slot info", values: v))!
        }
        var r = RecorderReport()
        r.set([slot("mounted", "100"), slot("mounted", "50"), slot("mounted", "999", blocked: "true")])
        XCTAssertEqual(r.secondsLeft, 150)
        XCTAssertNil(r.fault)
        r.set([slot("mounted", "100"), slot("mounted", nil)])
        XCTAssertNil(r.secondsLeft, "better not to say than to say too little")
        r.set([slot("empty", "0"), slot("empty", "0")])
        XCTAssertEqual(r.fault, .noDisk)
        r.set([slot("mounting", nil), slot("empty", "0")])
        XCTAssertNil(r.fault)
        r.set([slot("error", nil)])
        XCTAssertEqual(r.fault, .diskError)
        r.set([slot("mounted", "0")])
        XCTAssertEqual(r.fault, .diskFull)
        XCTAssertNil(HyperDeckSlot(HyperDeckReply(code: 102, text: "invalid value")))
        func numbered(_ n: Int, _ seconds: Int) -> HyperDeckSlot {
            HyperDeckSlot(HyperDeckReply(code: 202, text: "slot info", values: ["slot id": "\(n)", "status": "mounted", "recording time": "\(seconds)"]))!
        }
        let two = [numbered(1, 100), numbered(2, 50)]
        r.set(two, active: two[0])
        XCTAssertEqual(r.secondsLeft, 150)
        r.set(two, active: two[0], carriesOn: false)
        XCTAssertEqual(r.secondsLeft, 100, "it won't go on to the second")
        r.set(two, active: slot("mounted", "20"))
        XCTAssertEqual(r.secondsLeft, 20, "recording to a disk with no number")
    }

    // MARK: Against the pretend one

    private func deck(_ setup: FakeHyperDeck.Setup = .init()) async throws -> (FakeHyperDeck, HyperDeckClient) {
        let fake = FakeHyperDeck(setup)
        let ready = expectation(description: "listening")
        try fake.start { ready.fulfill() }
        await fulfillment(of: [ready], timeout: 5)
        let client = HyperDeckClient(host: "127.0.0.1", port: fake.port, patience: 1, pace: 0.1)
        await client.start()
        addTeardownBlock { await client.close(); fake.stop() }
        return (fake, client)
    }

    private func wait(_ what: String, _ seconds: Double = 6, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done(), what)
    }

    private func error(_ run: () async throws -> Void) async -> RecorderError? {
        do { try await run(); return nil } catch { return error as? RecorderError }
    }

    func testRecordsAndStops() async throws {
        let (fake, client) = try await deck()
        await wait("connects") { client.live.now.connected }
        XCTAssertEqual(client.live.now.model, "Pretend HyperDeck")
        XCTAssertEqual(client.live.now.secondsLeft, 10_800)
        try await client.record(true)
        XCTAssertTrue(fake.isRecording && client.live.now.isRecording)
        try await client.record(true)
        XCTAssertEqual(fake.orders, ["record"], "already recording, so nothing more is sent")
        fake.panel(recording: false)
        await wait("notices the recorder's own button") { !client.live.now.isRecording }
        fake.panel(recording: true)
        await wait("notices again") { client.live.now.isRecording }
        try await client.record(false)
        XCTAssertFalse(fake.isRecording)
    }

    func testSaysWhyItCant() async throws {
        var setup = FakeHyperDeck.Setup()
        setup.disks = [nil, nil]
        let (empty, a) = try await deck(setup)
        await wait("connects") { a.live.now.connected }
        XCTAssertEqual(a.live.now.fault, .noDisk)
        let noDisk = await error { try await a.record(true) }
        XCTAssertEqual(noDisk, .fault(.noDisk))
        empty.panel(secondsLeft: [600, nil])
        empty.panel(hasPicture: false)
        let noPicture = await error { try await a.record(true) }
        XCTAssertEqual(noPicture, .fault(.noPicture))
        empty.panel(hasPicture: true)
        empty.panelPlays()
        let playing = await error { try await a.record(true) }
        XCTAssertEqual(playing, .playing)
        XCTAssertFalse(empty.isRecording)

        setup = .init()
        setup.ignoresRecord = true
        let (_, b) = try await deck(setup)
        await wait("connects") { b.live.now.connected }
        let ignored = await error { try await b.record(true) }
        XCTAssertEqual(ignored, .didNotStart)
    }

    func testRemoteControlTurnedOff() async throws {
        var setup = FakeHyperDeck.Setup()
        setup.remoteOff = true
        let (fake, client) = try await deck(setup)
        await wait("connects") { client.live.now.connected }
        try await client.record(true)
        XCTAssertEqual(fake.orders, ["record", "remote: override: true", "record"])
        XCTAssertTrue(fake.isRecording)
    }

    func testFullRecorderTurnsSpotterAway() async throws {
        var setup = FakeHyperDeck.Setup()
        setup.isFull = true
        let (_, client) = try await deck(setup)
        await wait("says why") { client.live.now.problem == RecorderError.full.errorDescription }
        XCTAssertFalse(client.live.now.connected)
        let refused = await error { try await client.record(true) }
        XCTAssertEqual(refused, .full)
    }

    func testCableOutAndBackWhileRecording() async throws {
        let (fake, client) = try await deck()
        await wait("connects") { client.live.now.connected }
        try await client.record(true)
        fake.unplug()
        await wait("notices") { !client.live.now.connected }
        let gone = await error { try await client.record(false) }
        XCTAssertEqual(gone, .unreachable)
        fake.plugBackIn()
        await wait("comes back by itself", 12) { client.live.now.connected }
        XCTAssertTrue(client.live.now.isRecording && fake.isRecording, "the recording never stopped")
    }

    func testLettingGoLeavesItRecording() async throws {
        let (fake, client) = try await deck()
        await wait("connects") { client.live.now.connected }
        try await client.record(true)
        await client.close()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(fake.isRecording)
    }

    func testCarriesOnToTheNextDiskThenStops() async throws {
        var setup = FakeHyperDeck.Setup()
        setup.disks = [2, 3]
        setup.speed = 5
        let (fake, client) = try await deck(setup)
        await wait("connects") { client.live.now.connected }
        try await client.record(true)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(fake.isRecording, "on its second disk")
        await wait("stops when both are full") { client.live.now.fault == .diskFull && !client.live.now.isRecording }
    }

    func testFindsOneOnTheNetwork() async throws {
        let (fake, _) = try await deck()
        let model = await NWHyperDeckProber(port: fake.port).hyperDeck(host: "127.0.0.1", timeoutMs: 2000)
        XCTAssertEqual(model, "Pretend HyperDeck")
        let nobody = await NWHyperDeckProber(port: 1).hyperDeck(host: "127.0.0.1", timeoutMs: 500)
        XCTAssertNil(nobody)
    }
}

final class AtemRecordingTests: XCTestCase {
    private func state(_ commands: [(String, String)]) -> AtemState {
        var s = AtemState()
        for (name, hex) in commands {
            let h = Array(hex.utf8)
            s.apply(AtemCommand(name, stride(from: 0, to: h.count, by: 2).map { UInt8(String(decoding: h[$0..<($0 + 2)], as: UTF8.self), radix: 16)! }))
        }
        return s
    }

    /// What real ATEMs said, byte for byte (from the atem-connection library's recordings).
    func testUnderstandsRealOnes() {
        let pro = state([("RTMS", "00000000"), ("StRS", "00010000")])  // Mini Pro, 8.2, no disk
        XCTAssertEqual(pro.recorder, .init(isRecording: false, fault: .noDisk, secondsLeft: nil))
        XCTAssertEqual(pro.stream?.phase, .off)
        let iso = state([("RTMS", "0002000000005f58")])  // Mini Pro ISO, 8.4
        XCTAssertEqual(iso.recorder, .init(isRecording: false, fault: nil, secondsLeft: 24_408))
        let none = state([("RTMS", "00000800ffffffff"), ("StRS", "00010280")])  // Mini Extreme ISO, 9.5, no disk
        XCTAssertEqual(none.recorder, .init(isRecording: false, fault: .noDisk, secondsLeft: nil))
        XCTAssertNil(AtemState().recorder)
    }

    func testRecordingAndStreamingStates() {
        XCTAssertEqual(state([("RTMS", "0003000000000e10")]).recorder, .init(isRecording: true, fault: nil, secondsLeft: 3600))
        XCTAssertEqual(state([("RTMS", "0023000000000e10")]).recorder?.fault, .droppingFrames)
        XCTAssertEqual(state([("RTMS", "0004000000000000")]).recorder?.fault, .diskFull)
        XCTAssertEqual(state([("RTMS", "0080")]).recorder?.isStopping, true)
        for (bits, phase) in [("0002", StreamReport.Phase.connecting), ("0004", .live), ("0024", .stopping), ("0001", .off)] {
            XCTAssertEqual(state([("StRS", bits + "0000")]).stream?.phase, phase)
        }
        XCTAssertEqual(AtemCommand.record(true).data, [1, 0, 0, 0])
        XCTAssertEqual(AtemCommand.stream(false).data, [0, 0, 0, 0])
    }

    func testNeverKeepsTheStreamKey() {
        var s = AtemState()
        let name = Array("YouTube".utf8) + [UInt8](repeating: 0, count: 57)
        s.apply(AtemCommand("SRSU", name + Array("rtmp://secret-place".utf8) + [UInt8](repeating: 0, count: 493) + Array("secret-key".utf8) + [UInt8](repeating: 0, count: 510)))
        s.apply(AtemCommand("StRS", [0, 1, 0, 0]))
        XCTAssertEqual(s.stream?.service, "YouTube")
        XCTAssertFalse(String(describing: s).contains("secret"))
        XCTAssertFalse(String(reflecting: s).contains("secret"))
    }

    private func atem(_ setup: FakeAtem.Setup = .init()) async throws -> (FakeAtem, AtemClient) {
        let fake = FakeAtem(setup)
        let ready = expectation(description: "listening")
        try fake.start { ready.fulfill() }
        await fulfillment(of: [ready], timeout: 5)
        let client = AtemClient(host: "127.0.0.1", port: fake.port)
        await client.start()
        addTeardownBlock { await client.close(); fake.stop() }
        let end = Date().addingTimeInterval(5)
        while !client.live.now.connected, Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(client.live.now.connected)
        return (fake, client)
    }

    func testRecordsAndGoesLive() async throws {
        let (fake, client) = try await atem()
        XCTAssertEqual(client.live.now.recorder.secondsLeft, 7200)
        XCTAssertEqual(client.live.now.stream.service, "Pretend Tube")
        try await client.record(true)
        XCTAssertTrue(fake.isRecording)
        try await client.stream(true)
        XCTAssertNotEqual(client.live.now.stream.phase, .off)
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(client.live.now.stream.phase, .live)
        fake.internet(isUp: false)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(client.live.now.stream.phase, .connecting)
        try await client.stream(false)
        XCTAssertEqual(fake.streamPhase, .off)
        XCTAssertTrue(fake.isRecording, "ending the stream leaves the recording alone")
        try await client.record(false)
        XCTAssertFalse(fake.isRecording)
    }

    func testRecordingDoesntWaitForAKeyFade() async throws {
        let (fake, client) = try await atem()
        try await client.send([.key(1, on: true, frames: 30)])
        let before = Date()
        try await client.record(true)
        XCTAssertLessThan(Date().timeIntervalSince(before), 0.6)
        XCTAssertTrue(fake.isRecording)
    }

    func testAtemsThatCant() async throws {
        var setup = FakeAtem.Setup()
        setup.canRecord = false
        let (fake, client) = try await atem(setup)
        XCTAssertEqual(client.live.now.recorder.fault, .cantRecord)
        XCTAssertFalse(client.live.now.stream.canStream)
        do { try await client.record(true); XCTFail("should refuse") } catch { XCTAssertEqual(error as? RecorderError, .fault(.cantRecord)) }
        do { try await client.stream(true); XCTFail("should refuse") } catch { XCTAssertEqual(error as? RecorderError, .cantStream) }
        XCTAssertFalse(fake.received.contains("RcTM") || fake.received.contains("StrR"))
    }

    func testNoDiskInTheAtem() async throws {
        var setup = FakeAtem.Setup()
        setup.secondsLeft = nil
        let (_, client) = try await atem(setup)
        do { try await client.record(true); XCTFail("should fail") } catch { XCTAssertEqual(error as? RecorderError, .fault(.noDisk)) }
    }
}

final class RecordingSettingsTests: XCTestCase {
    func testOldSettingsStillLoad() throws {
        let old = try JSONDecoder().decode(SpotterSettings.self, from: Data(#"{"cameras":[],"mode":"manual"}"#.utf8))
        XCTAssertEqual(old.recording, RecordingConfig())
        XCTAssertFalse(old.recording.atemRecords || old.recording.atemStreams, "nothing appears until someone sets it up")
        var s = old
        s.recording = RecordingConfig(hyperDecks: [.init(name: "Deck", host: "10.0.0.5")], atemRecords: true, atemStreams: true, lowDiskMinutes: 45)
        XCTAssertEqual(try JSONDecoder().decode(SpotterSettings.self, from: JSONEncoder().encode(s)).recording, s.recording)
        let odd = try JSONDecoder().decode(RecordingConfig.self, from: Data(#"{"hyperDecks":[{"name":"A"}],"lowDiskMinutes":9999}"#.utf8))
        XCTAssertEqual(odd.hyperDecks.first?.port, 9993)
        XCTAssertEqual(odd.lowDiskMinutes, 120)
    }

    func testClaudeEdits() throws {
        var c = RecordingConfig(hyperDecks: [.init(name: "Deck", host: "10.0.0.5")])
        let id = c.hyperDecks[0].id
        _ = try ConnectorEdits.recording(&c, ToolArgs(["hyperdecks": [["name": "deck", "address": "10.0.0.6"], ["name": "Backup", "address": "10.0.0.7", "control_port": 9994]],
                                                       "record_on_atem": true, "stream_from_atem": "yes", "warn_when_minutes_left": 45]))
        XCTAssertEqual(c.hyperDecks.map(\.host), ["10.0.0.6", "10.0.0.7"])
        XCTAssertEqual(c.hyperDecks[0].id, id, "the same recorder, so its watch goes on")
        XCTAssertTrue(c.atemRecords && c.atemStreams)
        XCTAssertEqual(c.lowDiskMinutes, 45)
        let before = c
        for bad: [String: Any] in [["hyperdecks": [["name": "No address"]]], ["hyperdecks": "x"], ["warn_when_minutes_left": 1],
                                   ["hyperdecks": [["name": "A", "address": "1"], ["name": "a", "address": "2"]]]] {
            XCTAssertThrowsError(try ConnectorEdits.recording(&c, ToolArgs(bad)), "\(bad)")
            XCTAssertEqual(c, before)
        }
    }

    func testPhoneAndStreamDeckButtons() {
        XCTAssertEqual(RemoteControlRouter.parse(requestLine: "GET /record/start HTTP/1.1"), .record(true))
        XCTAssertEqual(RemoteControlRouter.parse(requestLine: "POST /stream/stop HTTP/1.1"), .stream(false))
        XCTAssertNil(RemoteControlRouter.parse(requestLine: "GET /stream HTTP/1.1"))
        XCTAssertEqual(CompanionAction.decode(Data(#"{"action":"record","on":true}"#.utf8)), .record(true, confirmed: false))
        XCTAssertEqual(CompanionAction.decode(Data(#"{"action":"stream","on":false,"confirm":true}"#.utf8)), .stream(false, confirmed: true))
        XCTAssertNil(CompanionAction.decode(Data(#"{"action":"stream"}"#.utf8)))
    }

    func testFindDevicesListsRecorders() async {
        struct Nothing: PortProber { func answers(host: String, port: UInt16, timeoutMs: Int) async -> Bool { false } }
        struct Deck: HyperDeckProber { func hyperDeck(host: String, timeoutMs: Int) async -> String? { host == "10.0.0.9" ? "HyperDeck Studio Mini" : nil } }
        let found = await DeviceScanner(prober: Nothing(), hyperDeck: Deck()).scan(hosts: ["10.0.0.8", "10.0.0.9"], timeoutMs: 1)
        XCTAssertEqual(found.map(\.kind), [.recorder])
        XCTAssertEqual(found.first?.name, "HyperDeck Studio Mini at 10.0.0.9")
        XCTAssertEqual(found.first?.controlPort, 9993)
    }
}
