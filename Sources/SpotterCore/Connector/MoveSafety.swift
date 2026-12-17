import Foundation

/// When Claude may physically move a camera.
///
/// Real cameras move only when no Spotter camera is live on the screen (if one is, a service is
/// probably running), rehearsal is off, and nobody is steering that camera by joystick or phone.
/// The practice camera can always move.
public enum MoveSafety {
    public struct Facts: Equatable, Sendable {
        public var cameraName: String
        public var isPractice: Bool
        public var cameraIsLive: Bool
        /// Names of real cameras live on the screen right now.
        public var liveCameras: [String]
        public var rehearsal: Bool
        public var joystickActive: Bool
        public var phoneSteering: Bool
        public var controlProblem: String?
        /// The switcher was connected and stopped answering, so nobody knows what's live.
        public var switcherLost: Bool

        public init(cameraName: String, isPractice: Bool = false, cameraIsLive: Bool = false, liveCameras: [String] = [],
                    rehearsal: Bool = false, joystickActive: Bool = false, phoneSteering: Bool = false,
                    controlProblem: String? = nil, switcherLost: Bool = false) {
            self.cameraName = cameraName; self.isPractice = isPractice; self.cameraIsLive = cameraIsLive
            self.liveCameras = liveCameras; self.rehearsal = rehearsal; self.joystickActive = joystickActive
            self.phoneSteering = phoneSteering; self.controlProblem = controlProblem
            self.switcherLost = switcherLost
        }
    }

    /// nil when the move is allowed; otherwise why not, in words to pass on to the person.
    public static func refusal(_ f: Facts) -> String? {
        if let problem = f.controlProblem { return "Spotter can't control \(f.cameraName) right now: \(problem)" }
        if f.isPractice { return nil }
        if f.cameraIsLive {
            return "\(f.cameraName) is live on the screen, so Spotter won't let Claude move it."
        }
        if !f.liveCameras.isEmpty {
            let names = f.liveCameras.joined(separator: " and ")
            return "\(names) \(f.liveCameras.count == 1 ? "is" : "are") live on the screen, so a service may be running "
                + "and Spotter won't let Claude move any camera. If no service is on, put something else on the screen "
                + "(for example Slides) and ask again."
        }
        if f.switcherLost {
            return "Spotter lost the switcher, so it can't tell which camera is live and won't let Claude move any. "
                + "Try again once it's back. If the switcher is off and no service is on, turn off “Use the switcher from Spotter” (Setup → Switcher)."
        }
        if f.rehearsal { return "Rehearsal is on in Spotter, so real cameras stay still." }
        if f.joystickActive { return "Someone is using the joystick on \(f.cameraName). Try again when they've finished." }
        if f.phoneSteering { return "Someone is steering \(f.cameraName) from a phone. Try again when they've finished." }
        return nil
    }
}

/// Converting between camera units and words people (and Claude) use.
public enum CameraUnits {
    public static func degrees(_ units: Int) -> Double { (Double(units) / Visca.unitsPerDegree * 10).rounded() / 10 }
    public static func units(degrees: Double) -> Int { Int((degrees * Visca.unitsPerDegree).rounded()) }
    public static func zoomPercent(_ zoom: Int) -> Int { Int((Double(zoom) / Double(Visca.zoomMax) * 100).rounded()) }
    public static func zoom(percent: Double) -> Int { Int((max(0, min(100, percent)) / 100 * Double(Visca.zoomMax)).rounded()) }

    public static func describe(_ p: PTZPosition) -> [String: Any] {
        ["pan_degrees": degrees(p.pan), "tilt_degrees": degrees(p.tilt), "zoom_percent": zoomPercent(p.zoom)]
    }

    /// Where an aim request ends up: turns are relative to where the camera is now, zoom is a level.
    public static func aim(from p: PTZPosition, panBy: Double?, tiltBy: Double?, zoomTo: Double?) -> PTZPosition {
        PTZPosition(pan: p.pan + units(degrees: max(-180, min(180, panBy ?? 0))),
                    tilt: p.tilt + units(degrees: max(-90, min(90, tiltBy ?? 0))),
                    zoom: zoomTo.map { zoom(percent: $0) } ?? p.zoom)
    }
}
