import Foundation

/// When a spoken call may move a camera. The director may only move a camera that isn't live,
/// that Spotter runs, and that nobody else is steering.
public enum VoiceSafety {
    public struct Facts: Equatable, Sendable {
        public var cameraName: String
        public var turns: Bool
        public var isPractice: Bool
        public var isLive: Bool
        public var rehearsal: Bool
        public var handsOff: Bool
        public var joystickActive: Bool
        public var phoneSteering: Bool
        public var switcherLost: Bool
        public var controlProblem: String?

        public init(cameraName: String, turns: Bool = true, isPractice: Bool = false, isLive: Bool = false,
                    rehearsal: Bool = false, handsOff: Bool = false, joystickActive: Bool = false,
                    phoneSteering: Bool = false, switcherLost: Bool = false, controlProblem: String? = nil) {
            self.cameraName = cameraName; self.turns = turns; self.isPractice = isPractice; self.isLive = isLive
            self.rehearsal = rehearsal; self.handsOff = handsOff; self.joystickActive = joystickActive
            self.phoneSteering = phoneSteering; self.switcherLost = switcherLost; self.controlProblem = controlProblem
        }
    }

    /// nil when the camera may move; otherwise why not, to show on the screen.
    public static func refusal(_ f: Facts) -> String? {
        if !f.turns { return "a person points \(f.cameraName), so Spotter can't move it." }
        if let problem = f.controlProblem { return "Spotter can't control \(f.cameraName) right now: \(problem)" }
        if f.isPractice { return nil }
        if f.isLive { return "\(f.cameraName) is live, so Spotter won't move it." }
        if f.switcherLost { return "Spotter lost the switcher, so it can't tell what's live and won't move cameras." }
        if f.rehearsal { return "rehearsal is on, so real cameras stay still." }
        if f.handsOff { return "Spotter is on Hands Off, so it leaves the cameras to the joysticks." }
        if f.joystickActive { return "someone is using the joystick on \(f.cameraName)." }
        if f.phoneSteering { return "someone is steering \(f.cameraName) from a phone." }
        return nil
    }
}
