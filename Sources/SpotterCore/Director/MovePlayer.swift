import Foundation

/// The planned path of one move: each axis eases in, travels at a steady speed, and eases out.
/// An axis the camera can't stretch over the whole time (it would need to go slower than the
/// head's slowest step) runs at that slowest step, centred in the move.
public struct MovePlan: Equatable, Sendable {
    public struct AxisPlan: Equatable, Sendable {
        public var from: Double
        public var distance: Double
        /// When this axis starts and how long it takes, in seconds from the start of the move.
        public var begin: Double
        public var duration: Double
        /// Top speed (units/s, unsigned), reached in the steady middle part.
        public var peak: Double
    }

    /// Share of each axis's time spent easing in (and the same share easing out).
    public static let easeShare = 0.25
    /// Average speed over the whole axis as a fraction of its top speed.
    static let averageOfPeak = 1 - easeShare

    public let from: PTZPosition
    public let to: PTZPosition
    public let seconds: Double
    public let axes: [AxisPlan]

    /// Positions closer than this are treated as "no movement on this axis".
    static let ignoreBelow: [Double] = [8, 8, 16]

    public init(from: PTZPosition, to: PTZPosition, seconds wanted: Double, profile: CameraProfile) {
        self.from = from
        self.to = to
        let range = Self.durationRange(from: from, to: to, profile: profile)
        let seconds = max(range.lowerBound, min(range.upperBound, wanted))
        self.seconds = seconds
        let a = Self.values(from), b = Self.values(to)
        axes = CameraProfile.Axis.allCases.map { axis in
            let i = axis.rawValue
            let d = b[i] - a[i]
            guard abs(d) > Self.ignoreBelow[i], seconds > 0 else {
                return AxisPlan(from: a[i], distance: 0, begin: 0, duration: 0, peak: 0)
            }
            let longest = abs(d) / (Self.averageOfPeak * profile.slowest(axis))
            let duration = min(seconds, longest)
            return AxisPlan(from: a[i], distance: d, begin: (seconds - duration) / 2, duration: duration,
                            peak: abs(d) / (Self.averageOfPeak * duration))
        }
    }

    /// The shortest and longest this move can take on this head. The longest is set by the axis
    /// that travels furthest for its slowest step; others run at their slowest, centred.
    public static func durationRange(from: PTZPosition, to: PTZPosition, profile: CameraProfile) -> ClosedRange<Double> {
        let a = values(from), b = values(to)
        var shortest = 0.0, longest = 0.0
        for axis in CameraProfile.Axis.allCases {
            let d = abs(b[axis.rawValue] - a[axis.rawValue])
            guard d > ignoreBelow[axis.rawValue] else { continue }
            shortest = max(shortest, d / (averageOfPeak * profile.fastest(axis)))
            longest = max(longest, d / (averageOfPeak * profile.slowest(axis)))
        }
        shortest = max(1, shortest)
        return shortest...max(shortest, longest)
    }

    static func values(_ p: PTZPosition) -> [Double] { [Double(p.pan), Double(p.tilt), Double(p.zoom)] }

    /// Where each axis should be, and how fast it should be going, `t` seconds into the move.
    public func planned(at t: Double) -> (position: [Double], speed: [Double]) {
        var pos = [Double](), vel = [Double]()
        for a in axes {
            let (p, v) = Self.sample(a, at: t)
            pos.append(p); vel.append(v)
        }
        return (pos, vel)
    }

    static func sample(_ a: AxisPlan, at t: Double) -> (Double, Double) {
        guard a.duration > 0 else { return (a.from, 0) }
        let sign: Double = a.distance < 0 ? -1 : 1
        let T = a.duration, r = easeShare
        let u = max(0, min(1, (t - a.begin) / T))
        // Speed shape: smoothstep up over [0, r], steady, smoothstep down over [1-r, 1].
        // Travelled distance (in units of peak·T) has a closed form on each part.
        func rampDistance(_ x: Double) -> Double { r * (x * x * x - x * x * x * x / 2) }
        func rampSpeed(_ x: Double) -> Double { x * x * (3 - 2 * x) }
        var travelled: Double, speedShare: Double
        if u <= r {
            let x = u / r
            travelled = rampDistance(x); speedShare = rampSpeed(x)
        } else if u < 1 - r {
            travelled = r / 2 + (u - r); speedShare = 1
        } else {
            let x = (1 - u) / r
            travelled = (1 - r) - rampDistance(x); speedShare = rampSpeed(x)
        }
        let inside = t >= a.begin && t <= a.begin + T
        return (a.from + sign * a.peak * T * travelled, inside ? sign * a.peak * speedShare : 0)
    }
}

/// Plays a `MovePlan` on a real head by choosing speed steps every tick: the planned speed,
/// plus a correction toward the planned position. Pure: no networking, so it can be tested.
public struct MovePlayer: Sendable {
    public enum Output: Equatable, Sendable {
        /// Drive at these signed step levels (0 = hold that axis still).
        case drive(pan: Int, tilt: Int, zoom: Int)
        case finished
        /// The camera fell too far behind (blocked, or someone moved it).
        case failed
    }

    public let plan: MovePlan
    public let profile: CameraProfile
    public let startedAt: Double
    /// How strongly position errors are corrected (per second).
    public var gain = 1.2
    /// Close enough to the end on each axis.
    public static let tolerance: [Double] = [40, 40, 80]
    /// Give up this long after the move should have finished.
    public static let lateLimit = 4.0

    private var levels = [0, 0, 0]
    private var done = [false, false, false]
    /// Levels sent and when, to estimate where the head is now from an older reading.
    private var history: [(at: Double, levels: [Int])] = []

    public init(plan: MovePlan, profile: CameraProfile, startedAt: Double) {
        self.plan = plan
        self.profile = profile
        self.startedAt = startedAt
        for (i, a) in plan.axes.enumerated() where a.distance == 0 { done[i] = true }
    }

    public var isFinished: Bool { !done.contains(false) }

    public mutating func step(now: Double, reading: (value: PTZPosition, at: Double)?) -> Output {
        let t = now - startedAt
        if isFinished { return .finished }
        if t > plan.seconds + Self.lateLimit {
            levels = [0, 0, 0]
            return .failed
        }
        let (want, speed) = plan.planned(at: t)
        let here = estimate(now: now, reading: reading)
        let target = MovePlan.values(plan.to)
        for axis in CameraProfile.Axis.allCases {
            let i = axis.rawValue
            if done[i] { levels[i] = 0; continue }
            let a = plan.axes[i]
            let axisOver = t >= a.begin + a.duration
            if let here {
                let toGo = target[i] - here[i]
                // Arrived, or passed the end once its time is up: this axis is finished.
                if axisOver && (abs(toGo) <= Self.tolerance[i] || (toGo < 0) != (a.distance < 0)) {
                    done[i] = true; levels[i] = 0; continue
                }
                if t < a.begin { levels[i] = 0; continue }
                // Time's up but not quite there: creep the rest of the way at the slowest step.
                if axisOver { levels[i] = toGo < 0 ? -1 : 1; continue }
                var wanted = speed[i] + gain * (want[i] - here[i])
                // Never drive away from the end, and never past it.
                if (wanted < 0) != (a.distance < 0) { wanted = 0 }
                levels[i] = profile.level(axis, for: wanted, current: levels[i])
            } else {
                // No reading yet: follow the plan's speed alone.
                levels[i] = t < a.begin ? 0 : profile.level(axis, for: speed[i], current: levels[i])
            }
        }
        if isFinished { return .finished }
        history.append((now, levels))
        history.removeAll { now - $0.at > 3 }
        return .drive(pan: levels[0], tilt: levels[1], zoom: levels[2])
    }

    /// The last reading moved forward to `now` using the speeds sent since it was taken.
    private func estimate(now: Double, reading: (value: PTZPosition, at: Double)?) -> [Double]? {
        guard let reading, now - reading.at < 2 else { return nil }
        var p = MovePlan.values(reading.value)
        for (k, h) in history.enumerated() {
            let end = k + 1 < history.count ? history[k + 1].at : now
            let span = max(0, end - max(h.at, reading.at))
            guard span > 0 else { continue }
            for axis in CameraProfile.Axis.allCases {
                p[axis.rawValue] += profile.speed(axis, level: h.levels[axis.rawValue]) * span
            }
        }
        return p
    }
}
