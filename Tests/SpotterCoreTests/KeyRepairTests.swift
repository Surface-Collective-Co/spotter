import XCTest
@testable import SpotterCore

final class KeyRepairTests: XCTestCase {
    func testPicksTheSourceBeforeTheBlend() {
        // The switcher puts the blend back to Normal when the source changes, so the order matters.
        let r = KeyRepairConfig(enabled: true, blend: .additive, input: 5, controlBank: 2, controlNumber: 7)
        XCTAssertEqual(r.recordingCommands(), ["CC 2:07"])
        XCTAssertEqual(r.settingCommands(me: 1), ["XPT ME:1:KEY:1:IN:5", "KEYMODE ME:1:1:ADDITIVE"])
    }

    func testWithoutExtrasItOnlySetsTheBlend() {
        XCTAssertEqual(KeyRepairConfig().recordingCommands(), [])
        XCTAssertEqual(KeyRepairConfig(key: 3).settingCommands(me: 2), ["KEYMODE ME:2:3:NORMAL"])
        XCTAssertEqual(KeyRepairConfig(blend: .leaveAlone).settingCommands(me: 1), [])
    }

    func testOffUntilSomeoneTurnsItOnAndForgivingOfOddSettings() throws {
        let old = try JSONDecoder().decode(SwitcherConfig.self, from: Data(#"{"host":"192.168.1.50"}"#.utf8))
        XCTAssertEqual(old.keyRepair, KeyRepairConfig())
        XCTAssertFalse(old.keyRepair.enabled)
        let odd = try JSONDecoder().decode(SwitcherConfig.self, from: Data(
            #"{"keyRepair":{"enabled":true,"key":9,"blend":"sparkly","input":99,"controlNumber":0}}"#.utf8))
        XCTAssertEqual(odd.keyRepair, KeyRepairConfig(enabled: true, key: 4))
        var s = SwitcherConfig()
        s.keyRepair = KeyRepairConfig(enabled: true, key: 2, blend: .full, input: 3, controlBank: 4, controlNumber: 5)
        XCTAssertEqual(try JSONDecoder().decode(SwitcherConfig.self, from: JSONEncoder().encode(s)), s)
    }

    func testNamesTheRepairedKeyTheWayTheChurchDoes() {
        var s = SwitcherConfig(extraKeys: [SwitcherKeyConfig(name: "Words", keyNumber: 1)])
        XCTAssertEqual(s.repairedKeyName, "Words")
        s.keyRepair.key = 2
        XCTAssertEqual(s.repairedKeyName, "Lyrics")
    }

    func testNoticesLyricsTurnedOnAtThePanelOnce() {
        var w = LyricsWatch()
        XCTAssertFalse(w.cameOn(nil, now: 0))
        XCTAssertFalse(w.cameOn(false, now: 1))
        XCTAssertTrue(w.cameOn(true, now: 2))
        XCTAssertFalse(w.cameOn(true, now: 3))
        XCTAssertFalse(w.cameOn(false, now: 20))
        XCTAssertTrue(w.cameOn(true, now: 21))
    }

    func testLeavesLyricsAloneThatWereAlreadyUpOrJustRepaired() {
        var w = LyricsWatch()
        // Spotter started, or tally came back, with lyrics already up.
        XCTAssertFalse(w.cameOn(true, now: 0))
        XCTAssertFalse(w.cameOn(nil, now: 1))
        XCTAssertFalse(w.cameOn(true, now: 2))
        // Spotter repaired the key and then turned it on itself.
        XCTAssertFalse(w.cameOn(false, now: 10))
        w.noteRepair(now: 11)
        XCTAssertFalse(w.cameOn(true, now: 12))
    }

    func testTallySaysNothingAboutInputsItHasNotHeardFrom() {
        let board = TallyBoard()
        XCTAssertNil(board.programState(input: 4))
        board.apply(TallyEntry(address: 4, program: true, preview: false, label: "Lyrics"))
        XCTAssertEqual(board.programState(input: 4), true)
    }
}
