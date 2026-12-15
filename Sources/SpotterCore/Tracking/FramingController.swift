import CoreGraphics
import Foundation

/// How tight the follow shot is: where the bottom of the picture cuts the person.
/// Ordered tightest first.
public enum ShotSize: String, Codable, CaseIterable, Sendable, Identifiable {
    case headshot, close, medium, cowboy, full, wide
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .headshot: return "Headshot (head and shoulders)"
        case .close: return "Close (chest up)"
        case .medium: return "Medium (waist up)"
        case .cowboy: return "Cowboy (mid-thigh up)"
        case .full: return "Full (head to toe)"
        case .wide: return "Wide (whole person, room around them)"
        }
    }

    /// Where the bottom of the picture falls, below the neck, in torso lengths (neck to hips).
    /// Nil for wide, which is sized by how much of the picture the person fills.
    public var cutBelowNeck: Double? {
        switch self {
        case .headshot: return 0.4
        case .close: return 0.75
        case .medium: return 1.05
        case .cowboy: return 1.5
        case .full: return 3.1
        case .wide: return nil
        }
    }

    /// The size whose bottom edge is nearest to a cut this many torsos below the neck (or wide when
    /// the cut is past the feet).
    public static func classify(cutBelowNeck cut: Double) -> ShotSize {
        if cut > 4.2 { return .wide }
        return allCases.filter { $0.cutBelowNeck != nil }.min { abs($0.cutBelowNeck! - cut) < abs($1.cutBelowNeck! - cut) }!
    }

    /// A short name, e.g. "Cowboy".
    public var shortName: String {
        switch self {
        case .headshot: return "Headshot"
        case .close: return "Close"
        case .medium: return "Medium"
        case .cowboy: return "Cowboy"
        case .full: return "Full"
        case .wide: return "Wide"
        }
    }

    /// Wanted space above the head, as a fraction of the picture height.
    public var headroom: Double {
        switch self {
        case .headshot: return 0.07
        case .close: return 0.08
        case .medium: return 0.09
        case .cowboy, .full: return 0.08
        case .wide: return 0.22
        }
    }

    /// Room left on the side they face, in picture widths (automatic placement).
    var leadRoom: Double {
        switch self {
        case .headshot: return 0.12
        case .close: return 0.1
        case .medium: return 0.08
        case .cowboy: return 0.07
        case .full, .wide: return 0.05
        }
    }

    /// Top of the head to the bottom of the picture (or to the feet, for wide), in torso lengths,
    /// and how much of the picture height that should fill.
    public var span: (torsos: Double, fill: Double) {
        if let cut = cutBelowNeck { return (BodyMeasure.headTopAboveNeck + cut, 1 - headroom) }
        return (BodyMeasure.headTopAboveNeck + 2.95, 0.45)
    }
}

/// How much space to leave above the head.
public enum Headroom: String, Codable, CaseIterable, Sendable, Identifiable {
    case less, normal, more
    public var id: String { rawValue }
    public var label: String {
        switch self { case .less: return "Less headroom"; case .normal: return "Normal headroom"; case .more: return "More headroom" }
    }
    public var factor: Double { switch self { case .less: return 0.6; case .normal: return 1; case .more: return 1.5 } }
}

/// Where the person sits across the picture.
public enum Placement: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Centred, with room on the side they face or walk toward once they settle that way.
    case automatic
    case centre, leftThird, rightThird
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .automatic: return "Automatic (room on the side they face)"
        case .centre: return "Centred"
        case .leftThird: return "On the left third"
        case .rightThird: return "On the right third"
        }
    }
}

/// The framing choices for a follow shot, besides its size.
public struct FollowFraming: Codable, Equatable, Hashable, Sendable {
    public var headroom: Headroom
    public var placement: Placement
    public init(headroom: Headroom = .normal, placement: Placement = .automatic) {
        self.headroom = headroom; self.placement = placement
    }

    enum CodingKeys: String, CodingKey { case headroom, placement }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        headroom = (try? c.decodeIfPresent(Headroom.self, forKey: .headroom)) ?? .normal
        placement = (try? c.decodeIfPresent(Placement.self, forKey: .placement)) ?? .automatic
    }
}

/// The person being framed: their box and their measured body.
public struct FramingSubject: Equatable, Sendable {
    public var box: CGRect
    public var body: BodyMeasure

    public init(box: CGRect, body: BodyMeasure? = nil) {
        self.box = box
        self.body = body ?? .fromBox(box)
    }

    public var neckY: Double { box.minY + body.neckBelowBoxTop }
    public var headTop: Double { neckY - BodyMeasure.headTopAboveNeck * body.torso }
}

/// Tuning for how the camera moves. `relaxed` is used off-air, `onAir` while the camera is live.
public struct FramingStyle: Equatable, Sendable {
    /// Start moving when the person is this far off their spot (fraction of picture width).
    public var panStart = 0.10
    /// Stop when back within this distance.
    public var panStop = 0.03
    public var tiltStart = 0.12
    public var tiltStop = 0.04
    /// How strongly to correct.
    public var gain = 0.9
    /// Top speed, 0...1.
    public var maxSpeed = 0.8
    /// How quickly speed can change, per second, in the middle of a move.
    public var acceleration = 1.8
    /// How quickly that can itself build up and fade, per second. Lower = rounder, softer
    /// starts and stops (the ends of the S-curve).
    public var smoothness = 6.0
    /// Video delay to look ahead by, in seconds.
    public var lookAhead = 0.35
    /// Leave a little space in front of someone walking.
    public var leadRoom = 0.06
    public var zoomStartRatio = 1.35
    public var zoomStopRatio = 1.08
    public var zoomSpeed = 0.35
    public var zoomAcceleration = 0.8
    public var zoomSmoothness = 3.0
    /// Allowed even on air if the person is about to walk out of the picture.
    public var rescueSpeed = 0.6

    public static let relaxed = FramingStyle()

    /// On air: only small, slow corrections; the zoom barely moves.
    public static let onAir = FramingStyle(panStart: 0.15, panStop: 0.04, tiltStart: 0.18, tiltStop: 0.06,
                                           gain: 0.7, maxSpeed: 0.45, acceleration: 0.9, smoothness: 2.2,
                                           lookAhead: 0.35, leadRoom: 0.05, zoomStartRatio: 1.8, zoomStopRatio: 1.2,
                                           zoomSpeed: 0.12, zoomAcceleration: 0.3, zoomSmoothness: 1.0,
                                           rescueSpeed: 0.65)
}

public struct MoveCommand: Equatable, Sendable {
    public var pan: Double
    public var tilt: Double
    public var zoom: Double
    public static let still = MoveCommand(pan: 0, tilt: 0, zoom: 0)
    public var isStill: Bool { pan == 0 && tilt == 0 && zoom == 0 }
}

/// Turns "where the person is in the picture" into gentle pan/tilt/zoom speeds,
/// the way a patient operator would: let small drifts go, ease into and out of every move
/// along an S-curve, and don't push in while swinging.
public struct FramingController: Sendable {
    /// The shot to frame. Changing it reframes straight away (a deliberate zoom).
    public var size: ShotSize {
        didSet { if size != oldValue { reframe = true; reframeTilt = true } }
    }
    /// Headroom and placement. Changing them reframes straight away, like a change of size.
    public var choices = FollowFraming() {
        didSet { if choices != oldValue { reframe = true; reframeTilt = true } }
    }
    private var reframeTilt = false
    /// The side room is being left on for automatic placement (-1 left of them, +1 right, 0 none),
    /// and a side they've been facing that may become it.
    private var leadSide = 0
    private var pendingSide = 0
    private var pendingFor = 0.0
    private var panMoving = false
    private var tiltMoving = false
    private var zoomMoving = false
    private var reframe = false
    private var pan = SCurveAxis()
    private var tilt = SCurveAxis()
    private var zoom = SCurveAxis()
    private(set) public var output = MoveCommand.still

    public init(size: ShotSize) { self.size = size }

    /// Frames from the upper-body box alone (its body measured from the box).
    public mutating func update(box: CGRect, velocity: CGVector, fieldOfView: Double,
                                style: FramingStyle, dt: Double,
                                verticalOffset: Double = 0, sizeOffset: Double = 0) -> MoveCommand {
        update(subject: FramingSubject(box: box), velocity: velocity, fieldOfView: fieldOfView, style: style, dt: dt,
               verticalOffset: verticalOffset, sizeOffset: sizeOffset)
    }

    /// - Parameters:
    ///   - subject: the person (normalised, top-left origin)
    ///   - velocity: how the box is moving (picture-widths per second)
    ///   - fieldOfView: current field of view relative to fully wide (1 = wide, 0.04 = 25x)
    public mutating func update(subject: FramingSubject, velocity: CGVector, fieldOfView: Double,
                                style: FramingStyle, dt: Double,
                                verticalOffset: Double = 0, sizeOffset: Double = 0) -> MoveCommand {
        let fov = max(0.02, min(1, fieldOfView))
        let box = subject.box

        // Horizontal: where they should sit, ahead of them if walking.
        let walking = abs(velocity.dx) > 0.05
        let wantX = placementX(subject, velocity: velocity, walking: walking, style: style, dt: dt)
        let x = box.midX + velocity.dx * style.lookAhead
        let ex = x - wantX
        if panMoving { if abs(ex) < style.panStop { panMoving = false } } else if abs(ex) > style.panStart { panMoving = true }
        let nearEdge = box.minX < 0.04 || box.maxX > 0.96
        var panCap = style.maxSpeed
        if nearEdge { panCap = max(panCap, style.rescueSpeed); panMoving = true }
        let wantPan = panMoving ? Self.speed(for: ex, fov: fov, gain: style.gain, cap: panCap) : 0

        // Vertical: keep the top of the head at the right height.
        let headroom = size.headroom * choices.headroom.factor
        let wantHeadroom = max(0.01, min(0.35, headroom + verticalOffset))
        let headTop = subject.headTop
        let ey = (headTop + velocity.dy * style.lookAhead) - wantHeadroom
        if tiltMoving {
            if abs(ey) < style.tiltStop { tiltMoving = false; reframeTilt = false }
        } else if abs(ey) > style.tiltStart || (reframeTilt && abs(ey) > style.tiltStop) {
            tiltMoving = true
        } else if reframeTilt {
            reframeTilt = false
        }
        // Positive tilt is up: if the head is too low in the picture (ey > 0), tilt down.
        let wantTilt = tiltMoving ? -Self.speed(for: ey, fov: fov, gain: style.gain, cap: style.maxSpeed * 0.7) : 0

        // Zoom: the top of the head to the shot's cut line should fill its share of the picture.
        // Widening out can happen while panning; pushing in waits until the pan has settled, so
        // moves don't look busy. A change of shot size reframes even for a small difference.
        let span = size.span
        var fill = size.cutBelowNeck == nil ? span.fill : 1 - wantHeadroom
        fill *= max(0.5, min(1.6, 1 + 2 * sizeOffset))
        let ratio = max(0.01, span.torsos * subject.body.torso) / fill
        let off = max(ratio, 1 / ratio)
        let tooBig = ratio > 1
        if zoomMoving {
            if off < style.zoomStopRatio { zoomMoving = false; reframe = false }
        } else if (off > style.zoomStartRatio || (reframe && off > style.zoomStopRatio)) && (tooBig || !panMoving) {
            zoomMoving = true
        } else if reframe && off <= style.zoomStopRatio {
            reframe = false
        }
        var wantZoom = zoomMoving ? (tooBig ? -style.zoomSpeed : style.zoomSpeed) : 0
        if wantZoom > 0 && (nearEdge || headTop < 0.01 || panMoving) { wantZoom = 0 }  // don't push in on someone leaving the frame

        output = MoveCommand(
            pan: pan.step(toward: wantPan, maxPush: style.acceleration * (nearEdge ? 1.5 : 1), smoothness: style.smoothness, dt: dt),
            tilt: tilt.step(toward: wantTilt, maxPush: style.acceleration, smoothness: style.smoothness, dt: dt),
            zoom: zoom.step(toward: wantZoom, maxPush: style.zoomAcceleration, smoothness: style.zoomSmoothness, dt: dt))
        return output
    }

    /// Where across the picture the person should be. Automatic placement only leaves room on
    /// the side they face once they've faced it for a couple of seconds (and goes back to the
    /// middle slowly), so a speaker glancing around doesn't swing the shot.
    private mutating func placementX(_ subject: FramingSubject, velocity: CGVector, walking: Bool,
                                     style: FramingStyle, dt: Double) -> Double {
        switch choices.placement {
        case .centre: return 0.5
        case .leftThird: return 0.36
        case .rightThird: return 0.64
        case .automatic:
            if walking {
                leadSide = 0; pendingSide = 0; pendingFor = 0
                return 0.5 - style.leadRoom * (velocity.dx > 0 ? 1 : -1)
            }
            let f = subject.body.facing
            let side = f > 0.45 ? 1 : f < -0.45 ? -1 : 0
            if side == leadSide {
                pendingSide = side; pendingFor = 0
            } else {
                if side != pendingSide { pendingSide = side; pendingFor = 0 }
                pendingFor += dt
                if pendingFor >= (side == 0 ? 4 : 2.5) { leadSide = side; pendingFor = 0 }
            }
            // Facing right: room on the right, so they sit left of centre.
            return 0.5 - Double(leadSide) * size.leadRoom
        }
    }

    /// Nobody to follow: ease to a stop.
    public mutating func coast(style: FramingStyle, dt: Double) -> MoveCommand {
        panMoving = false; tiltMoving = false; zoomMoving = false
        output = MoveCommand(
            pan: pan.step(toward: 0, maxPush: style.acceleration * 1.5, smoothness: style.smoothness * 1.5, dt: dt),
            tilt: tilt.step(toward: 0, maxPush: style.acceleration * 1.5, smoothness: style.smoothness * 1.5, dt: dt),
            zoom: zoom.step(toward: 0, maxPush: style.zoomAcceleration * 2, smoothness: style.zoomSmoothness * 2, dt: dt))
        return output
    }

    public mutating func reset() {
        panMoving = false; tiltMoving = false; zoomMoving = false; reframe = false; reframeTilt = false
        leadSide = 0; pendingSide = 0; pendingFor = 0
        pan.reset(); tilt.reset(); zoom.reset()
        output = .still
    }

    /// The camera's speed steps grow with the square of the request, so take the square
    /// root here to make the actual turning speed proportional to how far off we are.
    static func speed(for error: Double, fov: Double, gain: Double, cap: Double) -> Double {
        let rate = gain * abs(error) * fov
        let s = min(cap, sqrt(rate))
        return error < 0 ? -s : s
    }
}
