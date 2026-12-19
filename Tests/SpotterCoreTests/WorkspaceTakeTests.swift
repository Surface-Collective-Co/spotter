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
