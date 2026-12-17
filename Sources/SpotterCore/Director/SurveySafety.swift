import Foundation

/// When the room survey may move a camera. Stricter than `MoveSafety` about the camera itself
/// (not on program or preview), and looser about the others: during a warm-up the team may
/// practise switching with the other cameras.
public enum SurveySafety {
    public struct Facts: Equatable, Sendable {
        public var cameraName: String
        public var isPractice: Bool
        /// Someone pressed Start and the survey's time limit hasn't run out.
        public var surveyRunning: Bool
        public var onProgram: Bool
        public var onPreview: Bool
        public var rehearsal: Bool
        public var joystickActive: Bool
        public var phoneSteering: Bool
        /// Someone pressed Stop (pause) on this camera.
        public var pausedByVolunteer: Bool
        public var controlProblem: String?
        /// The switcher was connected and stopped answering, so nobody knows what's live.
        public var switcherLost: Bool

        public init(cameraName: String, isPractice: Bool = false, surveyRunning: Bool = true, onProgram: Bool = false,
                    onPreview: Bool = false, rehearsal: Bool = false, joystickActive: Bool = false,
                    phoneSteering: Bool = false, pausedByVolunteer: Bool = false, controlProblem: String? = nil, switcherLost: Bool = false) {
            self.cameraName = cameraName; self.isPractice = isPractice; self.surveyRunning = surveyRunning
            self.onProgram = onProgram; self.onPreview = onPreview; self.rehearsal = rehearsal
            self.joystickActive = joystickActive; self.phoneSteering = phoneSteering
            self.pausedByVolunteer = pausedByVolunteer; self.controlProblem = controlProblem
            self.switcherLost = switcherLost
        }
    }

    public enum Wait: Equatable, Sendable {
        /// Stop the camera now: the survey was moving something that must hold still.
        case stopCamera(String)
        /// Don't send anything: a person is steering it, and a stop would fight them.
        case leaveAlone(String)

        public var reason: String {
            switch self {
            case .stopCamera(let r), .leaveAlone(let r): return r
            }
        }
    }

    /// nil when the survey may move the camera; otherwise what to do and why, in plain words.
    public static func wait(_ f: Facts) -> Wait? {
        if !f.surveyRunning { return .stopCamera("The survey has stopped.") }
        if let problem = f.controlProblem { return .leaveAlone("Spotter can't control \(f.cameraName): \(problem)") }
        if f.joystickActive { return .leaveAlone("Someone is using the joystick on \(f.cameraName), so the survey is waiting.") }
        if f.phoneSteering { return .leaveAlone("Someone is steering \(f.cameraName) from a phone, so the survey is waiting.") }
        if f.switcherLost, !f.isPractice { return .stopCamera("Spotter lost the switcher, so it can't tell which camera is live. The survey is waiting.") }
        if f.onProgram { return .stopCamera("\(f.cameraName) is live on the screen, so the survey is holding it still.") }
        if f.onPreview { return .stopCamera("\(f.cameraName) is on preview, about to go live, so the survey is holding it still.") }
        if f.pausedByVolunteer { return .stopCamera("\(f.cameraName) is stopped in Spotter, so the survey is leaving it.") }
        if f.rehearsal && !f.isPractice { return .stopCamera("Rehearsal is on in Spotter, so real cameras stay still.") }
        return nil
    }

    /// After a camera is free again, the survey waits this long before moving it, in case the
    /// director was only passing through.
    public static let resumeAfter: TimeInterval = 10
}
