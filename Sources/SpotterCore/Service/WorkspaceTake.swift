import Foundation

/// Pin the displayed choice so a new suggestion or a changed program cannot retarget a click.
public struct WorkspaceTake: Equatable, Sendable {
    public let button: SwitcherButtonConfig
    public let programInput: Int?
    public let mode: ServiceMode
    public let rehearsal: Bool
    public let make: SwitcherMake
    public let mix: Bool

    public init(button: SwitcherButtonConfig, program: Set<Int>, mode: ServiceMode,
                rehearsal: Bool, make: SwitcherMake, mix: Bool) {
        self.button = button
        programInput = program.count == 1 ? program.first : nil
        self.mode = mode
        self.rehearsal = rehearsal
        self.make = make
        self.mix = mix
    }

    /// Camera buttons come first. Never offer a second name for a wired input,
    /// a command, or an alias that would bypass the camera's take warning.
    public static func sources(_ buttons: [SwitcherButtonConfig], make: SwitcherMake) -> [SwitcherButtonConfig] {
        var seen = Set<Int>()
        return buttons.filter { button in
            guard let input = RossTalk.inputNumber(button.source), button.source == RossTalk.input(input),
                  make.inputs.contains(input), !make.runsCommand(button.source) else { return false }
            return seen.insert(input).inserted
        }
    }

    public func isAvailable(buttons: [SwitcherButtonConfig], program: Set<Int>) -> Bool {
        guard Self.sources(buttons, make: make).contains(button),
              let input = make.tallyNumber(button.source) else { return false }
        if rehearsal { return true }
        guard let programInput, program == [programInput] else { return false }
        return input != programInput
    }
}

/// Local desk state. Only switcher tally can confirm a live take. Simulated
/// program never feeds camera motion, recording, or the physical switcher.
public struct WorkspaceOutput: Equatable, Sendable {
    public struct Pending: Equatable, Sendable {
        public let choice: WorkspaceTake
        let target: Int
        let deadline: TimeInterval
    }

    public private(set) var pending: Pending?
    public private(set) var problem: String?
    public private(set) var simulated: Int?
    public private(set) var previous: Int?
    public private(set) var completed = 0

    public init() {}

    public var blocked: Bool { pending != nil || problem != nil }

    public func displayed(real: Set<Int>, rehearsal: Bool) -> Set<Int> {
        guard rehearsal else { return real }
        return simulated.map { [$0] } ?? []
    }

    /// The caller validates the current settings and input mapping first.
    @discardableResult
    public mutating func begin(_ choice: WorkspaceTake, now: TimeInterval, frames: Int) -> Bool {
        guard !blocked, let target = RossTalk.inputNumber(choice.button.source) else { return false }
        if choice.rehearsal {
            guard choice.programInput == simulated, simulated != target else { return false }
            previous = simulated
            simulated = target
            completed += 1
        } else {
            guard let original = choice.programInput, original != target else { return false }
            let duration = choice.mix ? Double(max(0, frames)) / 24 : 0
            pending = Pending(choice: choice, target: target, deadline: now + duration + 4)
        }
        return true
    }

    public mutating func observe(program: Set<Int>, receiving: Bool, now: TimeInterval) {
        guard let pending else { return }
        if !receiving {
            fail("Tally lost during the change to \(pending.choice.button.name). Check the switcher.")
        } else if program == [pending.target] {
            previous = pending.choice.programInput
            completed += 1
            self.pending = nil
        } else if now >= pending.deadline {
            fail("The switcher hasn’t confirmed \(pending.choice.button.name). Check Program before trying again.")
        }
    }

    public mutating func fail(_ reason: String) {
        guard pending != nil else { return }
        pending = nil
        problem = reason
    }

    public mutating func acknowledge() { problem = nil }
}
