import XCTest
@testable import SpotterCore

/// The ATEM's messages, checked against recordings of real switchers where there are any.
final class AtemTests: XCTestCase {
    private func recording(_ name: String) throws -> AtemState {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("AtemRecordings/\(name).data")
        var state = AtemState()
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            let hex = Array(line.utf8)
            let bytes = stride(from: 0, to: hex.count, by: 2).map { UInt8(String(decoding: hex[$0..<($0 + 2)], as: UTF8.self), radix: 16)! }
            AtemCommand.split(bytes).forEach { state.apply($0) }
        }
        return state
    }

    func testUnderstandsARealMini() throws {
        let s = try recording("mini-v8.6")
        XCTAssertTrue(s.isComplete)
        XCTAssertEqual(s.model, "ATEM Mini")
        XCTAssertEqual(s.mixEffectCount, 1)
        XCTAssertEqual(s.outputs, 1)
        XCTAssertEqual(s.mes[0]?.program, 2)
        XCTAssertEqual(s.mes[0]?.preview, 1)
        XCTAssertEqual(s.mes[0]?.mixRate, 30)
        XCTAssertEqual(s.mes[0]?.nextSelection, 1)
        XCTAssertTrue(s.onProgram.contains(2) && !s.onProgram.contains(1))
        XCTAssertEqual(s.sources[1]?.name, "Camera 1")
        XCTAssertEqual(s.sources[10010]?.canTake, false)
        XCTAssertEqual(s.keys(me: 1), [1, 5])
        XCTAssertFalse(s.isKeyOn(1, me: 1))
        // Set up as a picture-in-picture, so there's more to it than Spotter covers.
        let key = try XCTUnwrap(s.look(1, me: 1))
        XCTAssertEqual(key.type, 3)
        XCTAssertFalse(key.coversEverything)
        XCTAssertEqual(s.look(5, me: 1), AtemKeyLook(
            type: nil, fill: 3010, cut: 3011, luma: .init(premultiplied: true, clip: 500, gain: 700, invert: false), chroma: nil,
            mask: .init(enabled: false, top: 9000, bottom: -9000, left: -16000, right: 16000)))
        let names = s.buttonChoices
        XCTAssertEqual(names.first?.source, "IN:1")
        XCTAssertTrue(names.contains { $0.source == "MP:1" && $0.name == "Media Player 1" })
        XCTAssertTrue(names.contains { $0.source.hasPrefix("MACRO:") && $0.name == "cycle" })
        XCTAssertFalse(names.contains { $0.source == "SRC:10010" })
    }

    func testUnderstandsANewMiniExtreme() throws {
        let s = try recording("mini-extreme-iso-g2-v10.1.1")
        XCTAssertTrue(s.isComplete)
        XCTAssertEqual(s.model, "ATEM Mini Extreme ISO G2")
        XCTAssertEqual(s.keys(me: 1), [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(s.mes[0]?.program, 7)
        XCTAssertEqual(s.mes[0]?.preview, 1)
        XCTAssertTrue(s.downstreamSaysWhichWay)
        XCTAssertEqual(s.look(2, me: 1)?.luma, .init(premultiplied: true, clip: 500, gain: 700, invert: false))
        XCTAssertEqual(s.look(5, me: 1)?.fill, 3210)
        XCTAssertTrue(s.look(4, me: 1)?.chroma?.count == 11)
        XCTAssertNotNil(s.sources[6000])
        XCTAssertEqual(s.recorder, .init(isRecording: false, fault: nil, secondsLeft: 35_563))
        XCTAssertEqual(s.stream?.phase, .off)
        XCTAssertEqual(s.stream?.service, "YouTube RTMP")
    }

    func testUnderstandsOlderAndBiggerSwitchers() throws {
        let old = try recording("tvshd-v8.0.0")
        XCTAssertTrue(old.isComplete)
        XCTAssertFalse(old.downstreamSaysWhichWay)
        XCTAssertTrue(old.hasKey(5, me: 1) && old.hasKey(6, me: 1) && !old.hasKey(7, me: 1))
        let big = try recording("2me-v8.1")
        XCTAssertEqual(big.mixEffectCount, 2)
        XCTAssertEqual(big.keys(me: 2), [1, 2, 3, 4, 5, 6].filter { big.hasKey($0, me: 2) })
        XCTAssertNotNil(big.mes[1])
        XCTAssertNil(big.mes[2])
    }

    func testCutShortReportsDoNoHarm() {
        var s = AtemState()
        for name in ["_ver", "_pin", "_top", "InPr", "PrgI", "PrvI", "TrSS", "TrPs", "TMxP", "KeOn", "KeBP", "KeLm", "KACk", "DskB", "DskP", "DskS", "TlSr", "MPrp", "RTMS", "StRS", "SRSU"] {
            for n in 0..<5 { s.apply(AtemCommand(name, [UInt8](repeating: 0xff, count: n))) }
        }
        XCTAssertFalse(s.isComplete)
        XCTAssertNil(AtemPacket([1, 2, 3]))
        XCTAssertEqual(AtemCommand.split([0, 200, 0, 0, 65, 66, 67, 68, 1]), [])
        XCTAssertEqual(AtemCommand.split([0, 0, 0, 0, 65, 66, 67, 68]), [])
    }

    func testHelloAndHeaders() {
        XCTAssertEqual(AtemPacket.hello(session: 0x53ab).bytes,
                       [0x10, 0x14, 0x53, 0xab, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0])
        let p = AtemPacket(flags: .wantsAck, session: 0x8001, id: 5, payload: AtemCommand.cut(me: 0).bytes)
        XCTAssertEqual(p.bytes, [0x08, 24, 0x80, 0x01, 0, 0, 0, 0, 0, 0, 0, 5, 0, 12, 0, 0] + Array("DCut".utf8) + [0, 0, 0, 0])
        XCTAssertEqual(AtemPacket(p.bytes), p)
        XCTAssertEqual(AtemPacket.distance(from: 0x7fff, to: 1), 2)
    }

    func testCommandBytes() {
        XCTAssertEqual(AtemCommand.preview(me: 1, source: 3010).data, [1, 0, 0x0b, 0xc2])
        XCTAssertEqual(AtemCommand.nextTransition(me: 0, style: 0, selection: 1).data, [3, 0, 0, 1])
        XCTAssertEqual(AtemCommand.nextTransition(me: 0, style: nil, selection: 4).data, [2, 0, 0, 4])
        XCTAssertEqual(AtemCommand.mixRate(me: 0, frames: 999).data, [0, 250, 0, 0])
        XCTAssertEqual(AtemCommand.downstreamAuto(key: 1, on: true, saysWhichWay: true).data, [1, 1, 1, 0])
        XCTAssertEqual(AtemCommand.downstreamAuto(key: 1, on: true, saysWhichWay: false).data, [1, 0, 0, 0])
        let luma = AtemKeyLook.Luma(premultiplied: true, clip: 500, gain: 700, invert: false)
        XCTAssertEqual(AtemCommand.keyLuma(me: 0, key: 2, luma).data, [0x0f, 0, 2, 1, 1, 0xf4, 2, 0xbc, 0, 0, 0, 0])
        XCTAssertEqual(AtemCommand.downstreamLuma(key: 1, luma).data, [0x0f, 1, 1, 0, 1, 0xf4, 2, 0xbc, 0, 0, 0, 0])
        XCTAssertEqual(AtemCommand.keyChroma(me: 0, key: 1, [1, 2, 3, 4, 5, -1, 7, 8, 9, 10, -11]).data,
                       [7, 0xff, 0, 1, 0, 1, 0, 2, 0, 3, 0, 4, 0, 5, 0xff, 0xff, 0, 7, 0, 8, 0, 9, 0, 10, 0xff, 0xf5, 0, 0])
        let mask = AtemKeyLook.Mask(enabled: true, top: 9000, bottom: -9000, left: -16000, right: 16000)
        XCTAssertEqual(AtemCommand.keyMask(me: 0, key: 1, mask).data, [0x1f, 0, 1, 1, 0x23, 0x28, 0xdc, 0xd8, 0xc1, 0x80, 0x3e, 0x80])
        XCTAssertEqual(AtemCommand.downstreamMask(key: 1, mask).data, [0x1f, 1, 1, 0, 0x23, 0x28, 0xdc, 0xd8, 0xc1, 0x80, 0x3e, 0x80])
        XCTAssertEqual(AtemCommand.runMacro(4).data, [0, 4, 0, 0])
        XCTAssertEqual(AtemCommand.output(1, source: 4).data, [1, 1, 0, 4])
    }

    func testButtonSources() {
        for s in ["IN:4", "MP:1", "COL:2", "SS:1", "BLACK", "BARS", "SRC:3210", "MACRO:2", "AUX:1:IN:4", "AUX:2:MP:1"] {
            XCTAssertEqual(AtemButton(s)?.source, s)
        }
        XCTAssertEqual(AtemButton("MS:1"), .picture(3010))  // a button left over from a Ross
        XCTAssertEqual(AtemButton("in:3"), .picture(3))
        for bad in ["", "CC:1:01", "MEM:2", "IN:0", "IN:99", "AUX:1", "AUX:1:MACRO:2", "nonsense"] { XCTAssertNil(AtemButton(bad), bad) }
        XCTAssertTrue(SwitcherMake.atem.runsCommand("MACRO:1"))
        XCTAssertFalse(SwitcherMake.atem.runsCommand("IN:1"))
        XCTAssertEqual(SwitcherMake.atem.tallyNumber("MP:1"), 3010)
        XCTAssertNil(SwitcherMake.ross.tallyNumber("MS:1"))
        XCTAssertTrue(SwitcherMake.ross.runsCommand("CC:1:01"))
    }

    func testRepairSendsOnlyWhatIsDifferent() {
        let mask = AtemKeyLook.Mask(enabled: false, top: 1, bottom: 2, left: 3, right: 4)
        let right = AtemKeyLook(type: 0, fill: 4, cut: 4, luma: .init(premultiplied: false, clip: 100, gain: 800, invert: false), chroma: nil, mask: mask)
        XCTAssertEqual(right.commands(from: right, me: 0, key: 1), [])
        var now = right
        now.luma?.clip = 5
        XCTAssertEqual(right.commands(from: now, me: 0, key: 1).map(\.name), ["CKLm"])
        now.fill = 3010; now.type = 1; now.luma = nil; now.mask.enabled = true
        XCTAssertEqual(right.commands(from: now, me: 0, key: 1).map(\.name), ["CKTp", "CKeF", "CKeC", "CKLm", "CKMs"])
        var down = right, other = right
        down.type = nil; other.type = nil; other.cut = 9
        XCTAssertEqual(down.commands(from: other, me: 0, key: 6), [.downstreamCut(key: 1, source: 4)])
    }

    func testSettings() throws {
        let old = try JSONDecoder().decode(SwitcherConfig.self, from: Data(#"{"host":"192.168.1.50","port":7788}"#.utf8))
        XCTAssertEqual(old.make, .ross)
        let odd = try JSONDecoder().decode(SwitcherConfig.self, from: Data(#"{"make":"crystal ball","keyRepair":{"atemLook":7}}"#.utf8))
        XCTAssertEqual(odd, SwitcherConfig())
        var s = SwitcherConfig(me: 3, extraSources: [.init(name: "Slides", source: "IN:4")])
        s.use(.atem)
        XCTAssertEqual(s.port, 9910)
        s.lowerThirdKey = 6
        s.extraKeys = [.init(name: "Lyrics", keyNumber: 5)]
        s.keyRepair = KeyRepairConfig(enabled: true, key: 5, atemLook: AtemKeyLook(
            type: nil, fill: 4, cut: 4, luma: nil, chroma: nil, mask: .init(enabled: false, top: 0, bottom: 0, left: 0, right: 0)))
        XCTAssertEqual(try JSONDecoder().decode(SwitcherConfig.self, from: JSONEncoder().encode(s)), s)
        var other = s
        other.keyRepair.key = 1
        XCTAssertNil(other.keyRepair.atemLook)  // the look belonged to the other key
        s.use(.ross)
        XCTAssertEqual(s.port, 7788)
        XCTAssertEqual(s.extraKeys.map(\.keyNumber), [4])
        XCTAssertNil(s.lowerThirdKey)
        XCTAssertNil(s.keyRepair.atemLook)
        XCTAssertEqual(s.extraSources.count, 1)
    }

    func testLookingAtTheOtherMakeDoesNoHarm() {
        var s = SwitcherConfig(extraKeys: [.init(name: "Lyrics", keyNumber: 5), .init(name: "Logo", keyNumber: 6)], make: .atem)
        s.me = 2
        s.lowerThirdKey = 7
        s.keyRepair.key = 5
        s.keyRepair.atemLook = AtemKeyLook(type: 0, fill: 4, cut: 4, mask: .init(enabled: false, top: 0, bottom: 0, left: 0, right: 0))
        let before = s
        s.use(.ross)
        XCTAssertNil(s.keyRepair.atemLook)
        XCTAssertEqual(s.extraKeys.map(\.keyNumber), [4, 4])
        s.use(.atem, before: before)
        XCTAssertEqual(s, before)
        // Another M/E has its own keys.
        s.me = 1
        XCTAssertNil(s.keyRepair.atemLook)
    }

    func testClaudeMovesNothingWhenTheSwitcherIsLost() {
        XCTAssertNotNil(MoveSafety.refusal(.init(cameraName: "Center", switcherLost: true)))
        XCTAssertNil(MoveSafety.refusal(.init(cameraName: "Center")))
        XCTAssertNil(MoveSafety.refusal(.init(cameraName: "Practice", isPractice: true, switcherLost: true)))
        // The room survey holds still too.
        guard case .stopCamera = SurveySafety.wait(.init(cameraName: "Center", switcherLost: true)) else { return XCTFail("kept moving") }
        XCTAssertNil(SurveySafety.wait(.init(cameraName: "Practice", isPractice: true, switcherLost: true)))
    }

    func testClaudeCanSetUpAnAtem() throws {
        var s = SwitcherConfig()
        _ = try ConnectorEdits.switcher(&s, ToolArgs([
            "switcher_make": "atem", "on": true, "address": "192.168.1.60", "key_buttons": [["name": "Lyrics", "key": 5]],
            "extra_buttons": [["name": "Loop", "source": "mp:1"]], "lyrics_repair": ["on": true, "key": 5]]))
        XCTAssertEqual(s.make, .atem)
        XCTAssertEqual(s.port, 9910)
        XCTAssertEqual(s.extraKeys.map(\.keyNumber), [5])
        XCTAssertEqual(s.keyRepair.key, 5)
        let before = s
        for bad: [String: Any] in [["tally_port": 5], ["extra_buttons": [["name": "x", "source": "CC:1:1"]]],
                                   ["lyrics_repair": ["blend": "normal"]], ["switcher_make": "sony"]] {
            XCTAssertThrowsError(try ConnectorEdits.switcher(&s, ToolArgs(bad)))
            XCTAssertEqual(s, before)
        }
        XCTAssertThrowsError(try { var r = SwitcherConfig(); _ = try ConnectorEdits.switcher(&r, ToolArgs(["lyrics_repair": ["remember_now": true]])) }())
    }

    /// What a Ross is sent must never change by accident: churches use it every week.
    func testRossLinesAreTheSameAsEver() {
        func lines(_ a: SwitcherAction) -> [String] { RossTalk.lines(for: a, me: 1) }
        XCTAssertEqual(lines(.take(source: "IN:3", mix: .init(frames: 30))), ["TRANSRATE ME:1:30", "XPT ME:1:PST:IN:3", "MEAUTO ME:1"])
        XCTAssertEqual(lines(.take(source: "IN:3", mix: .init(frames: 45, dissolve: true))),
                       ["TRANSTYPE ME:1:DISS", "TRANSRATE ME:1:45", "XPT ME:1:PST:IN:3", "MEAUTO ME:1"])
        XCTAssertEqual(lines(.take(source: "MS:1", mix: nil)), ["XPT ME:1:PST:MS:1", "MECUT ME:1"])
        XCTAssertEqual(lines(.preview(source: "IN:2")), ["XPT ME:1:PST:IN:2"])
        XCTAssertEqual(lines(.transition(frames: 24)), ["TRANSRATE ME:1:24", "MEAUTO ME:1"])
        XCTAssertEqual(lines(.transition(frames: nil)), ["MECUT ME:1"])
        XCTAssertEqual(lines(.fadeToBlack), ["FTB"])
        XCTAssertEqual(lines(.key(1, on: true, frames: 30)), ["KEYAUTOON ME:1:1"])
        XCTAssertEqual(lines(.key(1, on: false, frames: 30)), ["KEYAUTOOFF ME:1:1"])
        XCTAssertEqual(lines(.run(source: "CC:1:05")), ["CC 1:05"])
        let repair = KeyRepairConfig(enabled: true, blend: .normal, input: 5, controlBank: 2, controlNumber: 7)
        XCTAssertEqual(lines(.repairKey(repair)), ["XPT ME:1:KEY:1:IN:5", "KEYMODE ME:1:1:NORMAL"])
        XCTAssertEqual(lines(.repairRecording(repair)), ["CC 2:07"])
        XCTAssertEqual(SwitcherMake.ross.describe([.repairKey(repair), .key(1, on: true, frames: 1)], me: 2),
                       "XPT ME:2:KEY:1:IN:5 · KEYMODE ME:2:1:NORMAL · KEYAUTOON ME:2:1")
    }
}

/// Spotter's ATEM connection against the pretend ATEM, over this Mac's own network.
final class AtemLiveTests: XCTestCase {
    private var fake: FakeAtem!
    private var client: AtemClient!
    private var board: TallyBoard!

    override func tearDown() async throws {
        await client?.close()
        fake?.stop()
    }

    private func connect(_ setup: FakeAtem.Setup = .init()) async throws {
        fake = FakeAtem(setup)
        let up = expectation(description: "listening")
        try fake.start { up.fulfill() }
        await fulfillment(of: [up], timeout: 5)
        board = TallyBoard(inputs: SwitcherMake.atem.inputs)
        client = AtemClient(host: "127.0.0.1", port: fake.port, board: board)
        await client.start()
        await eventually("connected") { self.client.live.now.connected }
    }

    private func eventually(_ what: String, within seconds: Double = 8, file: StaticString = #filePath, line: UInt = #line,
                            _ done: () -> Bool) async {
        let end = Date() + seconds
        while !done() {
            if Date() > end { XCTFail("never happened: \(what)", file: file, line: line); return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func testConnectsAndKnowsWhatIsLive() async throws {
        try await connect()
        XCTAssertEqual(client.live.now.state.model, "Pretend ATEM")
        XCTAssertTrue(board.isReceiving())
        XCTAssertEqual(board.programInputs, [1])
        XCTAssertEqual(board.previewInputs, [2])
        XCTAssertEqual(board.discoveredInputs.map(\.label), ["Camera 1", "Camera 2", "Camera 3", "Camera 4"])
        fake.panelKey(1, on: true)
        await eventually("the lyrics show as live") { self.board.programInputs == [1, 4] }
        XCTAssertTrue(client.live.now.isKeyOn(1, me: 1))
    }

    func testTakesAndCuts() async throws {
        try await connect()
        // Someone left Key 1 and a wipe chosen for the next transition.
        fake.panelNextTransition(style: 2, selection: 3)
        await eventually("seen") { self.client.live.now.state.mes[0]?.nextSelection == 3 }
        try await client.send([.take(source: "IN:3", mix: .init(frames: 6))])
        await eventually("mixed") { self.fake.program == 3 && self.board.programInputs == [3] }
        XCTAssertFalse(fake.isKeyOn(1))
        XCTAssertEqual(fake.nextStyle, 0)
        try await client.send([.take(source: "IN:2", mix: nil)])
        await eventually("cut") { self.fake.program == 2 }
        try await client.send([.preview(source: "MP:1")])
        await eventually("cued") { self.fake.preview == 3010 }
        try await client.send([.transition(frames: 3)])
        await eventually("on screen") { self.fake.program == 3010 && self.board.isOnProgram(input: 3010) }
        try await client.send([.fadeToBlack])
        XCTAssertTrue(fake.black)
        // What's already on the screen stays there.
        fake.forgetReceived()
        try await client.send([.take(source: "MP:1", mix: nil)])
        XCTAssertEqual(fake.received, [])
    }

    func testSaysWhatIsWrongInPlainWords() async throws {
        try await connect()
        for (action, words) in [(SwitcherAction.take(source: "IN:20", mix: nil), "no input 20"), (.take(source: "CC:1:01", mix: nil), "doesn't know"),
                                (.key(8, on: true, frames: 10), "no downstream key 4"), (.run(source: "MACRO:9"), "Macro 9 is empty"),
                                (.repairKey(KeyRepairConfig()), "Remember how lyrics look now")] {
            do {
                try await client.send([action])
                XCTFail("\(action) went through")
            } catch {
                let said = await client.lastError ?? ""
                XCTAssertTrue(said.contains(words), said)
            }
        }
        try await client.send([.run(source: "MACRO:1"), .run(source: "AUX:1:IN:2")])
        XCTAssertEqual(Array(fake.received.suffix(2)), ["MAct", "CAuS"])
    }

    func testPreviewAgainStillConfirms() async throws {
        try await connect()
        let started = ProcessInfo.processInfo.systemUptime
        try await client.send([.preview(source: "IN:2")])
        XCTAssertTrue(board.hasReportedPreview(input: 2, since: started))
    }

    func testDownstreamKeysFade() async throws {
        for version in [(2, 28), (2, 30)] {
            var setup = FakeAtem.Setup()
            setup.protocolVersion = version
            try await connect(setup)
            try await client.send([.key(5, on: true, frames: 10)])
            await eventually("on") { self.fake.isKeyOn(5) && self.client.live.now.isKeyOn(5, me: 1) }
            // Asking again, or asking for off while it's still coming on, never flips it wrongly.
            try await client.send([.key(5, on: true, frames: 10)])
            try await client.send([.key(5, on: false, frames: 10)])
            await eventually("off") { !self.fake.isKeyOn(5) }
            try? await Task.sleep(for: .milliseconds(700))
            XCTAssertFalse(fake.isKeyOn(5))
            await client.close()
            fake.stop()
        }
    }

    func testUpstreamKeyBorrowsTheMixAndACameraChangeWaits() async throws {
        try await connect()
        fake.panelNextTransition(style: 1, selection: 5)
        await eventually("seen") { self.client.live.now.state.mes[0]?.nextSelection == 5 }
        try await client.send([.key(1, on: true, frames: 12)])
        // It reads as on at once, so the button doesn't flicker.
        XCTAssertTrue(client.live.now.isKeyOn(1, me: 1))
        XCTAssertEqual(fake.program, 1)
        try await client.send([.take(source: "IN:3", mix: nil)])
        XCTAssertEqual(fake.program, 3)
        XCTAssertTrue(fake.isKeyOn(1))
        XCTAssertEqual(fake.mixRate, 25)
        // Off again; afterwards the panel's own choice is back (the cut above set the picture only).
        fake.panelNextTransition(style: 1, selection: 5)
        await eventually("seen") { self.client.live.now.state.mes[0]?.nextSelection == 5 }
        try await client.send([.key(1, on: false, frames: 6)])
        await eventually("off, and the mix given back") { !self.fake.isKeyOn(1) && self.fake.nextSelection == 5 && self.fake.nextStyle == 1 && self.fake.mixRate == 25 }
        XCTAssertEqual(fake.program, 3)
        XCTAssertFalse(fake.isKeyOn(2))
    }

    func testPressingMixTwiceDoesNotGoBack() async throws {
        try await connect()
        try await client.send([.transition(frames: 20)])
        for again in [SwitcherAction.transition(frames: 20), .transition(frames: nil)] {
            do { try await client.send([again]); XCTFail("saved up a second change") } catch { XCTAssertEqual(error as? AtemError, .stillMixing) }
        }
        await eventually("mixed") { self.fake.program == 2 && self.client.live.now.state.mes[0]?.inTransition == false }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(fake.program, 2)
        // Once it's done, pressing again means it.
        try await client.send([.transition(frames: nil)])
        XCTAssertEqual(fake.program, 1)
    }

    func testLyricsStraightAfterACameraChangeLoseNeither() async throws {
        try await connect()
        try await client.send([.take(source: "IN:3", mix: .init(frames: 12)), .key(1, on: true, frames: 12)])
        await eventually("both") { self.fake.program == 3 && self.fake.isKeyOn(1) }
        try? await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(fake.program, 3)
        XCTAssertTrue(fake.isKeyOn(1))
    }

    func testFadesInARowGiveBackTheMixTheFirstOneFound() async throws {
        try await connect()
        try await client.send([.key(1, on: true, frames: 6), .key(2, on: true, frames: 6), .key(1, on: false, frames: 6)])
        await eventually("faded") { !self.fake.isKeyOn(1) && self.fake.isKeyOn(2) && self.fake.mixRate == 25 }
        XCTAssertEqual(fake.nextSelection, 1)
        XCTAssertEqual(fake.program, 1)
    }

    func testOnAndStraightOffAgain() async throws {
        try await connect()
        for key in [1, 5] {
            try await client.send([.key(key, on: true, frames: 6)])
            try await client.send([.key(key, on: false, frames: 6)])
            await eventually("off") { !self.fake.isKeyOn(key) }
            try? await Task.sleep(for: .milliseconds(700))
            XCTAssertFalse(fake.isKeyOn(key), "key \(key)")
        }
    }

    func testClosingDuringAFadeGivesTheMixBackFirst() async throws {
        try await connect()
        try await client.send([.key(1, on: true, frames: 15)])
        XCTAssertNotEqual(fake.nextSelection, 1)
        await client.close()
        XCTAssertEqual(fake.nextSelection, 1)
        XCTAssertEqual(fake.mixRate, 25)
        XCTAssertTrue(fake.isKeyOn(1))
    }

    func testGettingTheNextPictureReadyWaitsForTheMix() async throws {
        try await connect()
        try await client.send([.take(source: "IN:3", mix: .init(frames: 15))])
        try await client.send([.preview(source: "IN:4")])
        await eventually("cued") { self.fake.preview == 4 }
        XCTAssertEqual(fake.program, 3)
    }

    func testACancelledSendStopsWaiting() async throws {
        try await connect()
        try await client.send([.take(source: "IN:3", mix: .init(frames: 60))])
        let client = client!
        let waiting = Task { try await client.send([.take(source: "IN:4", mix: nil)]) }
        try? await Task.sleep(for: .milliseconds(100))
        waiting.cancel()
        do { try await waiting.value; XCTFail("went on") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(client.live.now.state.mes[0]?.inTransition, true)
    }

    func testKeyPopsOnDuringACameraChange() async throws {
        try await connect()
        try await client.send([.take(source: "IN:2", mix: .init(frames: 45))])
        await eventually("mixing") { self.client.live.now.state.mes[0]?.inTransition == true }
        try await client.send([.key(1, on: true, frames: 30)])
        XCTAssertTrue(fake.received.contains("CKOn"))
        XCTAssertTrue(fake.isKeyOn(1))
        await eventually("the camera change finishes") { self.fake.program == 2 }
        XCTAssertTrue(fake.isKeyOn(1))
    }

    func testPutsLyricsBackTheWayTheyWere() async throws {
        try await connect()
        for key in [1, 5] {
            let right = try XCTUnwrap(client.live.now.state.look(key, me: 1))
            let repair = KeyRepairConfig(enabled: true, key: key, atemLook: right)
            fake.panelSpoilsKey(key)
            await eventually("noticed") { self.client.live.now.state.look(key, me: 1) != right }
            try await client.send([.repairKey(repair)])
            XCTAssertEqual(fake.look(key), right)
            fake.forgetReceived()
            try await client.send([.repairKey(repair)])
            XCTAssertEqual(fake.received, [])
        }
    }

    func testWorksOnABadNetwork() async throws {
        var setup = FakeAtem.Setup()
        setup.loseEvery = 4
        try await connect(setup)
        for n in [2, 3, 4, 1, 3] {
            try await client.send([.take(source: "IN:\(n)", mix: nil)])
            XCTAssertEqual(fake.program, n)
        }
        XCTAssertEqual(fake.received.filter { $0 == "DCut" }.count, 5)
        await eventually("caught up") { self.board.programInputs == [3] }
    }

    func testReconnectsAndGivesBackTheMix() async throws {
        try await connect()
        try await client.send([.key(1, on: true, frames: 30)])
        fake.unplug()
        await eventually("noticed it's gone", within: 12) { !self.client.live.now.connected }
        XCTAssertFalse(board.isReceiving())
        XCTAssertNotNil(client.live.now.problem)
        do { try await client.send([.take(source: "IN:2", mix: nil)]); XCTFail("sent to nobody") } catch {}
        fake.plugBackIn()
        await eventually("back", within: 12) { self.client.live.now.connected }
        XCTAssertNil(client.live.now.problem)
        await eventually("the mix is the camera's again") { self.fake.nextSelection == 1 && self.fake.mixRate == 25 }
    }

    func testSaysWhenTheAtemIsFull() async throws {
        var setup = FakeAtem.Setup()
        setup.isFull = true
        fake = FakeAtem(setup)
        let up = expectation(description: "listening")
        try fake.start { up.fulfill() }
        await fulfillment(of: [up], timeout: 5)
        client = AtemClient(host: "127.0.0.1", port: fake.port)
        await client.start()
        await eventually("told") { self.client.live.now.problem?.contains("no room") == true }
        XCTAssertFalse(client.live.now.connected)
        let found = await NWAtemProber(port: fake.port).isAtem(host: "127.0.0.1", timeoutMs: 1000)
        XCTAssertTrue(found)
    }

    func testNobodyHome() async {
        client = AtemClient(host: "127.0.0.1", port: 1)
        await client.start()
        do { try await client.send([.fadeToBlack]); XCTFail("sent to nobody") } catch {}
        let said = await client.lastError
        XCTAssertEqual(said, "Couldn't reach the ATEM at 127.0.0.1.")
        let found = await NWAtemProber(port: 1).isAtem(host: "127.0.0.1", timeoutMs: 100)
        XCTAssertFalse(found)
    }
}
