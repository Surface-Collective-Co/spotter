import XCTest
@testable import SpotterCore

final class CallParserTests: XCTestCase {
    let wide = UUID(), side = UUID(), close = UUID(), slides = UUID()
    let pulpitShot = UUID(), bandShot = UUID(), pushMove = UUID()

    var vocab: CallVocabulary {
        CallVocabulary(sources: [
            VoiceSource(id: wide, name: "Center wide", source: "IN:1", number: 1, spokenNames: ["Center wide", "Center"],
                        isCamera: true, shots: [.init(id: pulpitShot, name: "Pulpit"), .init(id: bandShot, name: "Band wide")],
                        moves: [.init(id: pushMove, name: "Slow push")]),
            VoiceSource(id: side, name: "Side", source: "IN:2", number: 2, spokenNames: ["Side"], isCamera: true),
            VoiceSource(id: close, name: "Pulpit close", source: "IN:3", number: 3, spokenNames: ["Pulpit close"], isCamera: true),
            VoiceSource(id: slides, name: "Slides", source: "IN:4", number: 4, spokenNames: ["Slides", "Graphics"]),
        ], keys: [VoiceKey(name: "Lyrics", number: 1), VoiceKey(name: "Lower third", number: 2)])
    }

    /// What a whole phrase, said and then a pause, comes to.
    func heard(_ text: String) -> [DirectorCall] {
        var listener = CallListener()
        return listener.hear(text, isFinal: true, now: 0, vocab).map(\.call)
    }

    func call(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> DirectorCall? {
        let calls = heard(text)
        XCTAssertLessThanOrEqual(calls.count, 1, "\(text) → \(calls)", file: file, line: line)
        return calls.first
    }

    func testWordsAreTidied() {
        XCTAssertEqual(CallParser.words("Take Two!"), ["take", "2"])
        XCTAssertEqual(CallParser.words("Camera 3, push-in."), ["camera", "3", "push", "in"])
        XCTAssertEqual(CallParser.words("two's clear"), ["twos", "clear"])
    }

    func testReady() {
        for text in ["ready 2", "ready two", "Ready camera two", "standby 2", "stand by two", "ready cam 2",
                     "okay ready two", "ready for two", "Ready side", "and ready, camera two."] {
            XCTAssertEqual(call(text), .ready(side, nil), text)
        }
        XCTAssertEqual(call("ready dissolve 3"), .ready(close, .mix))
        XCTAssertEqual(call("ready cut one"), .ready(wide, .cut))
        XCTAssertEqual(call("ready graphics"), .ready(slides, nil))
    }

    func testTake() {
        for text in ["take 2", "take two", "Take camera two", "go 2", "take side", "go to two", "now take two"] {
            XCTAssertEqual(call(text), .take(side, nil), text)
        }
        for text in ["cut 2", "cut to two", "cut to side", "cut two"] {
            XCTAssertEqual(call(text), .take(side, .cut), text)
        }
        for text in ["dissolve 3", "dissolve to three", "mix to 3", "dissolve to pulpit close"] {
            XCTAssertEqual(call(text), .take(close, .mix), text)
        }
        XCTAssertEqual(call("take slides"), .take(slides, nil))
        XCTAssertEqual(call("take center wide"), .take(wide, nil))
    }

    func testSoundalikeNumbers() {
        XCTAssertEqual(call("take to"), .take(side, nil), "what a recognizer may write for “take two”")
        XCTAssertEqual(call("ready too"), .ready(side, nil))
        XCTAssertEqual(call("take for"), .take(slides, nil))
        XCTAssertEqual(call("ready won"), .ready(wide, nil))
        XCTAssertEqual(call("camera tree push in"), .nudge(close, .zoomIn))
    }

    func testBareTakeUsesWhatWasReadied() {
        XCTAssertEqual(call("take"), .take(nil, nil))
        XCTAssertEqual(call("cut"), .take(nil, .cut))
        XCTAssertEqual(call("dissolve"), .take(nil, .mix))
        XCTAssertEqual(call("go"), .take(nil, nil))
        XCTAssertEqual(call("take it"), .take(nil, nil))
    }

    func testCameraMoves() {
        XCTAssertEqual(call("two push in"), .nudge(side, .zoomIn))
        XCTAssertEqual(call("camera 2 tighten up"), .nudge(side, .zoomIn))
        XCTAssertEqual(call("2 a little tighter"), .nudge(side, .zoomIn))
        XCTAssertEqual(call("two wider"), .nudge(side, .zoomOut))
        XCTAssertEqual(call("camera two go wider"), .nudge(side, .zoomOut))
        XCTAssertEqual(call("2 pull out"), .nudge(side, .zoomOut))
        XCTAssertEqual(call("side pan left"), .nudge(side, .panLeft))
        XCTAssertEqual(call("3 pan right"), .nudge(close, .panRight))
        XCTAssertEqual(call("3 tilt up"), .nudge(close, .tiltUp))
        XCTAssertEqual(call("three tilt down"), .nudge(close, .tiltDown))
        XCTAssertEqual(call("one go to pulpit"), .shot(wide, pulpitShot))
        XCTAssertEqual(call("camera 1 to band wide"), .shot(wide, bandShot))
        XCTAssertEqual(call("one play slow push"), .move(wide, pushMove))
        XCTAssertEqual(call("2 follow"), .resume(side))
        XCTAssertEqual(call("two back to Spotter"), .resume(side))
    }

    func testKeys() {
        XCTAssertEqual(call("lyrics in"), .key(1, on: true))
        XCTAssertEqual(call("lyrics on"), .key(1, on: true))
        XCTAssertEqual(call("lyrics out"), .key(1, on: false))
        XCTAssertEqual(call("Lyrics off."), .key(1, on: false))
        XCTAssertEqual(call("lower third in"), .key(2, on: true))
        XCTAssertEqual(call("fade to black"), .fadeToBlack)
        XCTAssertEqual(call("go to black"), .fadeToBlack)
        XCTAssertEqual(call("cut to black"), .fadeToBlack)
    }

    func testUnknownNumberIsReported() {
        XCTAssertEqual(call("take 9"), .unknown(9))
        XCTAssertEqual(call("ready camera seven"), .unknown(7))
    }

    func testChatterDoesNothing() {
        for text in ["take it easy", "take it from the top", "take that back", "cut it out", "dissolve it slowly", "two's clear", "two clear", "camera two is ready", "two ready", "take your time",
                     "go ahead", "I'll take two of those", "we're going to go long", "great job everyone",
                     "can you hear me", "lyrics are wrong", "ready when you are", "standing by", "side looks good",
                     "the pastor is going to take a minute", "fade the music", "two"] {
            XCTAssertEqual(heard(text), [], text)
        }
    }

    func testSeveralCallsInOneBreath() {
        XCTAssertEqual(heard("ready two take two"), [.ready(side, nil), .take(side, nil)])
        XCTAssertEqual(heard("take two ready three"), [.take(side, nil), .ready(close, nil)])
        XCTAssertEqual(heard("ready 3 lyrics out dissolve"), [.ready(close, nil), .key(1, on: false), .take(nil, .mix)])
    }

    func testRecognizerHints() {
        let hints = vocab.hints
        XCTAssertTrue(hints.contains("Pulpit close"))
        XCTAssertTrue(hints.contains("take 2"))
        XCTAssertTrue(hints.contains("Lyrics in"))
        XCTAssertEqual(hints.count, Set(hints.map { $0.lowercased() }).count)
    }
}

final class CallListenerTests: XCTestCase {
    let one = UUID(), two = UUID(), three = UUID()
    var vocab: CallVocabulary {
        CallVocabulary(sources: [
            VoiceSource(id: one, name: "Wide", source: "IN:1", number: 1, spokenNames: ["Wide"], isCamera: true),
            VoiceSource(id: two, name: "Side", source: "IN:2", number: 2, spokenNames: ["Side"], isCamera: true),
            VoiceSource(id: three, name: "Center", source: "IN:3", number: 3, spokenNames: ["Center", "Center close"], isCamera: true),
        ])
    }

    func testActsOnceTheWordsSettle() {
        var l = CallListener()
        XCTAssertEqual(l.hear("take", now: 0, vocab), [])
        XCTAssertEqual(l.hear("take two", now: 0.2, vocab), [], "not yet: the guess may still change")
        XCTAssertEqual(l.tick(now: 0.3, vocab), [])
        XCTAssertEqual(l.tick(now: 0.5, vocab).map(\.call), [.take(two, nil)])
        XCTAssertEqual(l.tick(now: 0.9, vocab), [], "only once")
        XCTAssertEqual(l.hear("take two", isFinal: true, now: 1.2, vocab), [], "not again when the final words come")
    }

    func testFinalWordsAreActedOnAtOnce() {
        var l = CallListener()
        XCTAssertEqual(l.hear("take two", isFinal: true, now: 0, vocab).map(\.call), [.take(two, nil)])
    }

    func testARevisedGuessIsWhatCounts() {
        var l = CallListener()
        XCTAssertEqual(l.hear("take to", now: 0, vocab), [])
        XCTAssertEqual(l.hear("take three", now: 0.2, vocab), [])
        XCTAssertEqual(l.tick(now: 0.5, vocab).map(\.call), [.take(three, nil)])
    }

    func testCutToWaitsForQuiet() {
        var l = CallListener()
        XCTAssertEqual(l.hear("cut to", now: 0, vocab), [])
        XCTAssertEqual(l.tick(now: 0.4, vocab), [], "“cut to” could still be “cut to three”")
        XCTAssertEqual(l.hear("cut to three", now: 0.5, vocab), [])
        XCTAssertEqual(l.tick(now: 0.8, vocab).map(\.call), [.take(three, .cut)])
    }

    func testANameThatStartsALongerOneWaits() {
        var l = CallListener()
        XCTAssertEqual(l.hear("take center", now: 0, vocab), [])
        XCTAssertEqual(l.tick(now: 0.4, vocab), [])
        XCTAssertEqual(l.tick(now: 0.9, vocab).map(\.call), [.take(three, nil)])
    }

    func testBareTakeWaitsForQuiet() {
        var l = CallListener()
        XCTAssertEqual(l.hear("take", now: 0, vocab), [])
        XCTAssertEqual(l.tick(now: 0.4, vocab), [])
        XCTAssertEqual(l.tick(now: 0.9, vocab).map(\.call), [.take(nil, nil)])
    }

    func testCallsMustStartAPhrase() {
        var l = CallListener()
        XCTAssertEqual(l.hear("looks like we will", now: 0, vocab), [])
        XCTAssertEqual(l.hear("looks like we will take two of those", now: 0.3, vocab), [])
        XCTAssertEqual(l.tick(now: 2, vocab), [], "mid-sentence is chatter")
        // After a pause, a new phrase.
        XCTAssertEqual(l.hear("looks like we will take two of those ready one", now: 3, vocab), [])
        XCTAssertEqual(l.tick(now: 3.3, vocab).map(\.call), [.ready(one, nil)])
    }

    func testAPauseBetweenCalls() {
        var l = CallListener()
        _ = l.hear("ready two", now: 0, vocab)
        XCTAssertEqual(l.tick(now: 0.3, vocab).map(\.call), [.ready(two, nil)])
        XCTAssertEqual(l.hear("ready two take", now: 2, vocab), [])
        XCTAssertEqual(l.tick(now: 2.9, vocab).map(\.call), [.take(nil, nil)])
    }

    /// The recognizer's guess grows a word at a time; a call must survive every in-between guess.
    func heardWordByWord(_ text: String, _ vocab: CallVocabulary) -> [DirectorCall] {
        var l = CallListener()
        var t = 0.0
        var calls: [DirectorCall] = []
        let words = text.split(separator: " ")
        for n in 1...words.count {
            calls += l.hear(words.prefix(n).joined(separator: " "), now: t, vocab).map(\.call)
            t += 0.15
            calls += l.tick(now: t, vocab).map(\.call)
        }
        calls += l.tick(now: t + 3, vocab).map(\.call)
        return calls
    }

    func testCallsSurviveGrowingGuesses() {
        let shot = UUID(), move = UUID()
        var v = vocab
        v.sources[0].shots = [.init(id: shot, name: "Pulpit wide")]
        v.sources[0].moves = [.init(id: move, name: "Slow push")]
        v.keys = [VoiceKey(name: "Lyrics", number: 1)]
        let cases: [(String, [DirectorCall])] = [
            ("two pan left", [.nudge(two, .panLeft)]), ("two go wider", [.nudge(two, .zoomOut)]),
            ("2 tilt up", [.nudge(two, .tiltUp)]), ("2 zoom in", [.nudge(two, .zoomIn)]),
            ("two a little tighter", [.nudge(two, .zoomIn)]), ("two back to spotter", [.resume(two)]),
            ("one go to pulpit wide", [.shot(one, shot)]), ("one to pulpit wide", [.shot(one, shot)]),
            ("one play slow push", [.move(one, move)]), ("ready two", [.ready(two, nil)]),
            ("take three", [.take(three, nil)]), ("cut to two", [.take(two, .cut)]),
            ("lyrics in", [.key(1, on: true)]), ("fade to black", [.fadeToBlack]),
            ("take it easy", []), ("two is clear", []),
        ]
        for (text, expected) in cases {
            XCTAssertEqual(heardWordByWord(text, v), expected, text)
        }
    }

    func testCutToBlackAfterAPause() {
        var l = CallListener()
        XCTAssertEqual(l.hear("cut to", now: 0, vocab), [])
        XCTAssertEqual(l.tick(now: 1.0, vocab), [], "“cut to…” waits longer, it may be “cut to black”")
        XCTAssertEqual(l.hear("cut to black", now: 1.1, vocab), [])
        XCTAssertEqual(l.tick(now: 1.5, vocab).map(\.call), [.fadeToBlack])
    }

    func testHeardWordsAreKept() {
        var l = CallListener()
        XCTAssertEqual(l.hear("okay take two", isFinal: true, now: 0, vocab).map(\.words), ["okay take 2"])
    }

    func testReadiedIsForgotten() {
        let r = ReadiedSource(id: one, transition: nil, at: 10)
        XCTAssertTrue(r.isFresh(now: 39))
        XCTAssertFalse(r.isFresh(now: 41))
    }
}

final class VoiceSettingsTests: XCTestCase {
    func testOldSettingsLoadWithVoiceOff() throws {
        let s = try JSONDecoder().decode(SpotterSettings.self, from: Data(#"{"cameras":[]}"#.utf8))
        XCTAssertEqual(s.voice, VoiceConfig())
        let v = try JSONDecoder().decode(VoiceConfig.self, from: Data(#"{"mode":"shout","calls":{"x":{"number":3}}}"#.utf8))
        XCTAssertEqual(v.mode, .off)
        XCTAssertEqual(v.calls["x"], VoiceCallName(number: 3))
    }

    func testNumbersComeFromTheListUnlessChosen() {
        let a = SwitcherButtonConfig(name: "A", source: "IN:1"), b = SwitcherButtonConfig(name: "B", source: "IN:2"),
            c = SwitcherButtonConfig(name: "C", source: "IN:5")
        var voice = VoiceConfig()
        XCTAssertEqual(VoiceSource.list(buttons: [a, b, c], cameras: [], voice: voice).map(\.number), [1, 2, 3])
        voice.setCall(VoiceCallName(number: 2, name: "Pulpit"), for: c.id)
        let list = VoiceSource.list(buttons: [a, b, c], cameras: [], voice: voice)
        XCTAssertEqual(list.map(\.number), [1, 3, 2])
        XCTAssertEqual(list[2].spokenNames, ["Pulpit", "C"])
        voice.setCall(VoiceCallName(), for: c.id)
        XCTAssertTrue(voice.calls.isEmpty, "back to the default leaves nothing stored")
        voice.setCall(VoiceCallName(number: 5), for: a.id)
        XCTAssertEqual(VoiceSource.list(buttons: [a, b, c], cameras: [], voice: voice).map(\.number), [5, 2, 3],
                       "the others keep their places")
    }

    func testOnlyCamerasSpotterRunsHaveShots() {
        var cam = CameraConfig(name: "BMD", switcherInput: 1)
        cam.make = .blackmagic
        cam.shots = [SavedShot(name: "Pulpit", position: PTZPosition(pan: 0, tilt: 0, zoom: 0))]
        let list = VoiceSource.list(buttons: [SwitcherButtonConfig(id: cam.id, name: cam.name, source: "IN:1")],
                                    cameras: [cam], voice: VoiceConfig())
        XCTAssertFalse(list[0].isCamera)
        XCTAssertTrue(list[0].shots.isEmpty)
    }
}

final class VoiceSafetyTests: XCTestCase {
    func testMovesOnlyWhenSafe() {
        XCTAssertNil(VoiceSafety.refusal(.init(cameraName: "Side")))
        XCTAssertNotNil(VoiceSafety.refusal(.init(cameraName: "Side", isLive: true)))
        XCTAssertNotNil(VoiceSafety.refusal(.init(cameraName: "Side", turns: false)))
        XCTAssertNotNil(VoiceSafety.refusal(.init(cameraName: "Side", rehearsal: true)))
        XCTAssertNotNil(VoiceSafety.refusal(.init(cameraName: "Side", handsOff: true)))
        XCTAssertNotNil(VoiceSafety.refusal(.init(cameraName: "Side", joystickActive: true)))
        XCTAssertNotNil(VoiceSafety.refusal(.init(cameraName: "Side", phoneSteering: true)))
        XCTAssertNotNil(VoiceSafety.refusal(.init(cameraName: "Side", switcherLost: true)))
        XCTAssertNotNil(VoiceSafety.refusal(.init(cameraName: "Side", controlProblem: "it isn't connected")))
        XCTAssertNil(VoiceSafety.refusal(.init(cameraName: "Practice", isPractice: true, isLive: true, rehearsal: true)))
    }
}

final class VoiceConnectorTests: XCTestCase {
    let a = VoiceSource(id: UUID(), name: "Center", source: "IN:1", number: 1, spokenNames: ["Center"])
    let b = VoiceSource(id: UUID(), name: "Side", source: "IN:2", number: 2, spokenNames: ["Side"])

    func testModeAndCalls() throws {
        var v = VoiceConfig()
        let said = try ConnectorEdits.voice(&v, ToolArgs(["mode": "listen_only",
                                                           "calls": [["source": "side", "number": 5, "also_called": "Pulpit"]]]),
                                            sources: [a, b])
        XCTAssertEqual(v.mode, .listen)
        XCTAssertEqual(v.call(for: b.id), VoiceCallName(number: 5, name: "Pulpit"))
        XCTAssertEqual(said.count, 2)
        _ = try ConnectorEdits.voice(&v, ToolArgs(["calls": [["source": "Side", "number": 0]]]), sources: [a, b])
        XCTAssertNil(v.call(for: b.id).number, "0 goes back to its place in the list")
    }

    func testMistakesChangeNothing() {
        var v = VoiceConfig()
        v.setCall(VoiceCallName(number: 3), for: a.id)
        let before = v
        XCTAssertThrowsError(try ConnectorEdits.voice(&v, ToolArgs(["mode": "loud"]), sources: [a, b]))
        XCTAssertThrowsError(try ConnectorEdits.voice(&v, ToolArgs(["calls": [["source": "Nowhere", "number": 2]]]), sources: [a, b]))
        XCTAssertThrowsError(try ConnectorEdits.voice(&v, ToolArgs(["mode": "off", "calls": [["source": "Side", "number": 3]]]), sources: [a, b]),
                             "3 is already Center's")
        XCTAssertEqual(v, before)
    }

    func testToolsAreListed() {
        XCTAssertTrue(SpotterTools.names.contains("change_voice"))
        XCTAssertTrue(SpotterTools.names.contains("try_call"))
    }
}
