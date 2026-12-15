import Foundation

/// During the invitation the pastor asks people to raise a hand, so the congregation must never be on
/// the screen. A camera is kept off air when it is pointed at, heading to, or moving past a saved shot
/// marked as the congregation. Pure, so it can be tested on its own.
public enum InvitationPrivacy {
    /// How close (in camera units, about 5 degrees) a camera must point to a congregation shot to count as
    /// showing it. Generous on purpose: a near miss still shows faces.
    public static let nearUnits = 800

    /// nil when the camera may go on air; otherwise why not, in words for the person at the desk.
    public static func concern(mode: ServiceMode, job: CameraJob, shots: [SavedShot], moves: [SavedMove],
                               position: PTZPosition?) -> String? {
        guard mode == .invitation else { return nil }
        let room = shots.filter { $0.place == .congregation }
        guard !room.isEmpty else { return nil }
        func roomShot(_ id: UUID?) -> SavedShot? { room.first { $0.id == id } }
        func near(_ p: PTZPosition) -> SavedShot? {
            room.first { abs($0.position.pan - p.pan) <= nearUnits && abs($0.position.tilt - p.tilt) <= nearUnits }
        }
        switch job {
        case .holdShot(let id?):
            if let shot = roomShot(id) { return "It's set to hold “\(shot.name)”, a shot of the congregation." }
        case .rotate(let ids, _):
            if let shot = ids.lazy.compactMap(roomShot).first {
                return "It rotates through “\(shot.name)”, a shot of the congregation."
            }
        case .move(let id?, _):
            if let move = moves.first(where: { $0.id == id }), near(move.start) != nil || near(move.end) != nil {
                return "Its move “\(move.name)” takes in the congregation."
            }
        default:
            break
        }
        if let position, let shot = near(position) {
            return "It's pointing at the congregation (near “\(shot.name)”)."
        }
        return nil
    }

    /// In the invitation a follow shot is never wider than mid-thigh up, so it can't take in the room.
    public static func adjusted(_ job: CameraJob, for mode: ServiceMode) -> CameraJob {
        if mode == .invitation, case .follow(let size) = job, !allowedInInvitation(size) { return .follow(.medium) }
        return job
    }

    public static func allowedInInvitation(_ size: ShotSize) -> Bool { size != .wide && size != .full }
}
