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

final class WorkspaceOutputTests: XCTestCase {
    private func choice(_ input: Int, from program: Set<Int>, rehearsal: Bool = false) -> WorkspaceTake {
        WorkspaceTake(button: .init(name: "Stage", source: RossTalk.input(input)),
                      program: program, mode: .prayer, rehearsal: rehearsal, make: .ross, mix: true)
    }

    func testMixWaitsForExactTallyAndDoesNotDoubleSend() {
        var state = WorkspaceOutput()
        let take = choice(2, from: [1])
        XCTAssertTrue(state.begin(take, now: 10, frames: 48))
        XCTAssertFalse(state.begin(take, now: 11, frames: 48))
        for inputs: Set<Int> in [[1], [], [1, 2], [3]] {
            state.observe(program: inputs, receiving: true, now: 14)
            XCTAssertTrue(state.blocked)
            XCTAssertNil(state.previous)
        }
        state.observe(program: [2], receiving: true, now: 15)
        XCTAssertEqual(state.previous, 1)
        XCTAssertEqual(state.completed, 1)
        XCTAssertFalse(state.blocked)
        state.observe(program: [3], receiving: true, now: 17)
        XCTAssertEqual(state.completed, 1)
    }

    func testLostOrMissingTallyRequiresReviewAndNeverRetries() {
        for receiving in [false, true] {
            var state = WorkspaceOutput()
            let take = choice(2, from: [1])
            XCTAssertTrue(state.begin(take, now: 0, frames: 24))
            state.observe(program: receiving ? [1] : [2], receiving: receiving, now: receiving ? 5 : 1)
            XCTAssertNotNil(state.problem)
            XCTAssertNil(state.pending)
            XCTAssertFalse(state.begin(take, now: 6, frames: 24))
            state.observe(program: [2], receiving: true, now: 7)
            XCTAssertEqual(state.completed, 0)
            state.acknowledge()
            XCTAssertFalse(state.blocked)
            XCTAssertNil(state.pending)
        }
    }

    func testSimulatedProgramIsSeparateAndCannotReplayAnOldConfirmation() {
        var state = WorkspaceOutput()
        let first = choice(2, from: [], rehearsal: true)
        XCTAssertEqual(state.displayed(real: [1], rehearsal: true), [])
        XCTAssertTrue(state.begin(first, now: 0, frames: 12))
        XCTAssertEqual(state.displayed(real: [1], rehearsal: true), [2])
        XCTAssertTrue(state.begin(choice(3, from: [2], rehearsal: true), now: 1, frames: 12))
        XCTAssertEqual(state.previous, 2)
        XCTAssertFalse(state.begin(first, now: 2, frames: 12))
        XCTAssertEqual(state.displayed(real: [1], rehearsal: false), [1])
        XCTAssertNil(state.pending)
    }
}
