import Foundation

/// Eases one axis (pan, tilt or zoom) toward a wanted speed along an S-curve:
/// the push builds up gently, peaks, and fades out again before the speed is reached,
/// so a move never starts or stops with a jolt. (Jerk-limited, in engineering terms.)
public struct SCurveAxis: Equatable, Sendable {
    public private(set) var speed = 0.0
    /// How quickly the speed is currently changing, per second.
    public private(set) var push = 0.0

    public init() {}

    /// - Parameters:
    ///   - target: the wanted speed.
    ///   - maxPush: the most the speed may change per second (the steep middle of the S).
    ///   - smoothness: how quickly the push itself may change per second. Lower = rounder ends.
    public mutating func step(toward target: Double, maxPush: Double, smoothness: Double, dt: Double) -> Double {
        guard dt > 0, maxPush > 0, smoothness > 0 else { return speed }
        let gap = target - speed
        if abs(gap) < 1e-4 && abs(push) < smoothness * dt {
            speed = target
            push = 0
            return speed
        }
        // The push we can still ease back to zero by the time we arrive at the target speed.
        let wanted = (gap >= 0 ? 1.0 : -1.0) * min(maxPush, (2 * smoothness * abs(gap)).squareRoot())
        let change = smoothness * dt
        push += max(-change, min(change, wanted - push))
        var next = speed + push * dt
        if (target - speed) * (target - next) <= 0 {  // arrived (or would pass it)
            next = target
            push = 0
        }
        speed = next
        if target == 0 && abs(speed) < 0.01 && abs(push) < smoothness * dt * 2 {
            speed = 0
            push = 0
        }
        return speed
    }

    public mutating func reset() {
        speed = 0
        push = 0
    }
}
