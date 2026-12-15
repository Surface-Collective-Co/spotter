import Foundation

/// How fast a camera head really moves at each VISCA speed step, in camera units per second
/// (pan/tilt: 160 units per degree; zoom: the 0...16384 optical zoom scale).
/// Moves use it to pick the step that keeps to their planned path.
public struct CameraProfile: Equatable, Sendable {
    /// Speed of pan steps 1, 2, 3, … (index 0 is step 1).
    public var pan: [Double]
    /// Speed of tilt steps 1, 2, 3, … (index 0 is step 1).
    public var tilt: [Double]
    /// Speed of variable-zoom speeds 0, 1, 2, … (index 0 is speed 0, the slowest).
    public var zoom: [Double]

    public init(pan: [Double], tilt: [Double], zoom: [Double]) {
        self.pan = pan; self.tilt = tilt; self.zoom = zoom
    }

    public enum Axis: Int, CaseIterable, Sendable { case pan, tilt, zoom }

    public func speeds(_ axis: Axis) -> [Double] {
        switch axis {
        case .pan: return pan
        case .tilt: return tilt
        case .zoom: return zoom
        }
    }

    public func slowest(_ axis: Axis) -> Double { speeds(axis).first ?? 1 }
    public func fastest(_ axis: Axis) -> Double { speeds(axis).last ?? 1 }

    /// Speed (units/s, signed) of a signed step level: 0 = stopped, ±1 = the slowest step.
    public func speed(_ axis: Axis, level: Int) -> Double {
        guard level != 0 else { return 0 }
        let s = speeds(axis)
        let v = s[min(s.count, abs(level)) - 1]
        return level < 0 ? -v : v
    }

    /// The step level closest to a wanted signed speed. Keeps `current` when it is near
    /// enough, so the camera doesn't flick between two steps.
    public func level(_ axis: Axis, for wanted: Double, current: Int = 0) -> Int {
        let s = speeds(axis)
        let w = abs(wanted)
        guard !s.isEmpty, w >= s[0] * 0.5 else { return 0 }
        let sign = wanted < 0 ? -1 : 1
        if current != 0, (current < 0) == (wanted < 0) {
            let c = s[min(s.count, abs(current)) - 1]
            if w >= c * 0.8 && w <= c * 1.25 { return current }
        }
        var best = 0
        for i in s.indices where abs(log(s[i] / w)) < abs(log(s[best] / w)) { best = i }
        return sign * (best + 1)
    }

    /// Marshall CV630-IP, measured on three real cameras (firmware VCAS209, 2026-12-10).
    /// Speeds don't change with zoom. Moves use pan steps up to 14, tilt up to 14 and zoom
    /// speeds 0-3: faster steps are uneven and Moves are meant to be gentle.
    public static let marshallCV630 = CameraProfile(
        pan: interpolate([1: 206, 2: 247, 3: 318, 4: 428, 6: 781, 8: 1353, 10: 2195, 12: 3641, 16: 8056], upTo: 14),
        tilt: interpolate([1: 188, 2: 209, 3: 249, 4: 305, 6: 492, 8: 791, 10: 1232, 12: 1841, 16: 3646], upTo: 14),
        zoom: [557, 742, 1106, 1477])

    /// Fills in unmeasured steps between measured ones (speeds grow roughly exponentially).
    static func interpolate(_ known: [Int: Double], upTo maxStep: Int) -> [Double] {
        let keys = known.keys.sorted()
        return (1...maxStep).map { step in
            if let v = known[step] { return v }
            let lo = keys.last { $0 < step } ?? keys[0]
            let hi = keys.first { $0 > step } ?? keys[keys.count - 1]
            guard lo != hi, let a = known[lo], let b = known[hi] else { return known[lo] ?? 1 }
            let f = Double(step - lo) / Double(hi - lo)
            return exp(log(a) + (log(b) - log(a)) * f)
        }
    }
}
