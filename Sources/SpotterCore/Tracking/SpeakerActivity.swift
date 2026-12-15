import Foundation

/// Watches how much the person being followed roams around the stage, measured in their own
/// body heights so it doesn't depend on how far away they are or how far the camera is zoomed.
/// A preacher who stays behind the pulpit roams less than 1; one who paces the stage, 4 or more.
public struct SpeakerActivity: Sendable {
    struct Sample: Sendable { let t: Double; let x: Double; let body: Double }
    private var samples: [Sample] = []
    /// Seconds of history kept.
    public var memory = 20.0

    public init() {}

    /// - Parameters:
    ///   - stageX: where the person is across the stage, in widths of the camera's widest picture.
    ///   - body: the person's upper-body height in the same units.
    public mutating func add(at t: Double, stageX: Double, body: Double) {
        guard stageX.isFinite, body.isFinite, body > 0.001 else { return }
        samples.append(Sample(t: t, x: stageX, body: body))
        samples.removeAll { $0.t < t - memory }
    }

    public mutating func reset() { samples.removeAll() }

    /// How far the person has roamed over the last `seconds`, in body heights,
    /// ignoring the odd wild reading. Nil until there is enough to judge.
    public func roam(over seconds: Double, now: Double) -> Double? {
        let recent = samples.filter { $0.t >= now - seconds }
        guard recent.count >= 4, let first = recent.first, let last = recent.last,
              last.t - first.t >= min(seconds * 0.6, 4) else { return nil }
        let xs = recent.map(\.x).sorted()
        let lo = xs[Int(Double(xs.count - 1) * 0.1)]
        let hi = xs[Int((Double(xs.count - 1) * 0.9).rounded())]
        let bodies = recent.map(\.body).sorted()
        let body = bodies[bodies.count / 2]
        return (hi - lo) / body
    }
}

/// Decides how many steps wider than the chosen shot to frame someone who is moving around,
/// and when it's calm enough to tighten back in. Widens fairly quickly, tightens slowly.
public struct AdaptiveWidening: Sendable {
    /// 0 = the chosen shot, 1 = one size wider, 2 = two sizes wider.
    public private(set) var extra = 0
    private var lastChange = -Double.infinity
    /// How many sizes wider each level is.
    public static let sizeSteps = [0, 1, 3]
    /// How many sizes wider to frame now.
    public var sizes: Int { Self.sizeSteps[extra] }

    /// Roam (body heights over the last 15 s) needed to go wider, for each step.
    public var widenAt = [2.5, 5.0]
    /// Roam below which it steps back in, for each step.
    public var tightenBelow = [1.2, 3.0]
    /// A quick burst of walking (roam over 5 s) that widens straight away.
    public var burstAt = 2.0
    public var minSecondsBeforeWidening = 3.0
    public var minSecondsBeforeTightening = 10.0

    public init() {}

    public mutating func update(_ activity: SpeakerActivity, now: Double) {
        guard let roam = activity.roam(over: 15, now: now) else { return }
        let burst = activity.roam(over: 5, now: now) ?? 0
        var level = extra
        while level < 2 && roam >= widenAt[level] { level += 1 }
        if level == 0 && burst >= burstAt { level = 1 }
        if level == extra {
            while level > 0 && roam < tightenBelow[level - 1] && burst < burstAt { level -= 1 }
        }
        if level > extra && now - lastChange >= minSecondsBeforeWidening
            || level < extra && now - lastChange >= minSecondsBeforeTightening {
            extra = level
            lastChange = now
        }
    }

    public mutating func reset() {
        extra = 0
        lastChange = -Double.infinity
    }
}

public extension ShotSize {
    /// This shot, `steps` sizes wider (never past wide).
    func wider(by steps: Int) -> ShotSize {
        let all = ShotSize.allCases
        let i = all.firstIndex(of: self)!
        return all[min(all.count - 1, i + max(0, steps))]
    }
}
