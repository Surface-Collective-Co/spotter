import XCTest
@testable import SpotterCore

final class WorkspaceTakeTests: XCTestCase {
    func testProgramMustStillMatchAndTargetMustStillExist() {
        let target = SwitcherButtonConfig(name: "Stage", source: RossTalk.input(2))
        for make in SwitcherMake.allCases {
            let take = WorkspaceTake(button: target, program: [1], mode: .prayer,
                                     rehearsal: false, make: make, mix: true)
            XCTAssertTrue(take.isAvailable(buttons: [target], program: [1]))
            for inputs: Set<Int> in [[], [1, 3], [2], [3]] {
                XCTAssertFalse(take.isAvailable(buttons: [target], program: inputs))
            }
            var changed = target
            changed.source = RossTalk.input(4)
            XCTAssertFalse(take.isAvailable(buttons: [changed], program: [1]))
        }
    }

    func testSourceListIncludesSlidesButCannotBypassCameraWarningsWithAnAlias() {
        let camera = SwitcherButtonConfig(name: "Speaker", source: "IN:1")
        let slides = SwitcherButtonConfig(name: "Slides", source: "IN:4")
        let extras = ["IN:1", "SRC:1", "CC:1", "MACRO:1", "AUX:1:IN:4", "IN:0", "IN:41", "IN:04", "BLACK"]
            .map { SwitcherButtonConfig(name: $0, source: $0) }
        for make in SwitcherMake.allCases {
            let buttons = [camera, slides] + extras
            XCTAssertEqual(WorkspaceTake.sources(buttons, make: make), [camera, slides])
            for extra in extras {
                let take = WorkspaceTake(button: extra, program: [3], mode: .invitation,
                                         rehearsal: false, make: make, mix: false)
                XCTAssertFalse(take.isAvailable(buttons: buttons, program: [3]))
            }
            let live = WorkspaceTake(button: slides, program: [4], mode: .prayer,
                                     rehearsal: false, make: make, mix: true)
            XCTAssertFalse(live.isAvailable(buttons: buttons, program: [4]))
        }
    }

    func testOnlyRehearsalCanTakeWithoutTallyAndNeverRunCommands() {
        for source in [RossTalk.input(2), "CC:1", "IN:99"] {
            let button = SwitcherButtonConfig(name: "Source", source: source)
            for rehearsal in [false, true] {
                let take = WorkspaceTake(button: button, program: [], mode: .prayer,
                                         rehearsal: rehearsal, make: .ross, mix: false)
                XCTAssertEqual(take.isAvailable(buttons: [button], program: []),
                               rehearsal && source == RossTalk.input(2))
            }
        }
    }
}
