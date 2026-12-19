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

    public func isAvailable(buttons: [SwitcherButtonConfig], program: Set<Int>) -> Bool {
        guard buttons.contains(button), !make.runsCommand(button.source),
              let input = make.tallyNumber(button.source), make.inputs.contains(input) else { return false }
        if rehearsal { return true }
        guard let programInput, program == [programInput] else { return false }
        return input != programInput
    }
}
