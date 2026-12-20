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
