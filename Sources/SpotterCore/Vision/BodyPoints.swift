import CoreGraphics
import Foundation
import Vision

/// The body landmarks framing needs, from Apple's body-pose finder. Normalised picture
/// coordinates with a top-left origin; nil when that part wasn't found with confidence.
public struct BodyPoints: Equatable, Sendable {
    public var nose: CGPoint?
    public var neck: CGPoint?
    public var leftShoulder: CGPoint?
    public var rightShoulder: CGPoint?
    public var leftHip: CGPoint?
    public var rightHip: CGPoint?
    /// Knees and ankles, when they're in the picture (for judging where a shot cuts the body).
    public var knees: [CGPoint] = []
    public var ankles: [CGPoint] = []

    public init(nose: CGPoint? = nil, neck: CGPoint? = nil, leftShoulder: CGPoint? = nil, rightShoulder: CGPoint? = nil,
                leftHip: CGPoint? = nil, rightHip: CGPoint? = nil, knees: [CGPoint] = [], ankles: [CGPoint] = []) {
        self.nose = nose; self.neck = neck; self.leftShoulder = leftShoulder; self.rightShoulder = rightShoulder
        self.leftHip = leftHip; self.rightHip = rightHip; self.knees = knees; self.ankles = ankles
    }

    /// The base of the neck, or halfway between the shoulders.
    public var neckPoint: CGPoint? {
        if let neck { return neck }
        guard let l = leftShoulder, let r = rightShoulder else { return nil }
        return CGPoint(x: (l.x + r.x) / 2, y: (l.y + r.y) / 2)
    }

    public var hipY: Double? {
        let ys = [leftHip, rightHip].compactMap { $0?.y }
        return ys.isEmpty ? nil : ys.reduce(0, +) / Double(ys.count)
    }

    static func from(_ o: VNHumanBodyPoseObservation, minimumConfidence: Float = 0.3) -> BodyPoints? {
        guard let pts = try? o.recognizedPoints(.all) else { return nil }
        func p(_ j: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
            guard let q = pts[j], q.confidence >= minimumConfidence else { return nil }
            return CGPoint(x: q.location.x, y: 1 - q.location.y)
        }
        let b = BodyPoints(nose: p(.nose), neck: p(.neck), leftShoulder: p(.leftShoulder), rightShoulder: p(.rightShoulder),
                           leftHip: p(.leftHip), rightHip: p(.rightHip),
                           knees: [p(.leftKnee), p(.rightKnee)].compactMap { $0 }, ankles: [p(.leftAnkle), p(.rightAnkle)].compactMap { $0 })
        return b.neckPoint == nil ? nil : b
    }

    /// Gives each upper-body box the pose whose neck sits where a neck belongs in it.
    static func attach(_ poses: [BodyPoints], to boxes: [CGRect]) -> [BodyPoints?] {
        var result = [BodyPoints?](repeating: nil, count: boxes.count)
        var used = Set<Int>()
        // On real church pictures the neck sits about 41% of the way down the box.
        let pairs = boxes.indices.flatMap { bi in
            poses.indices.compactMap { pi -> (Double, Int, Int)? in
                guard let n = poses[pi].neckPoint else { return nil }
                let b = boxes[bi]
                guard b.insetBy(dx: -b.width * 0.15, dy: -b.height * 0.15).contains(n) else { return nil }
                let want = CGPoint(x: b.midX, y: b.minY + 0.41 * b.height)
                return (hypot(n.x - want.x, n.y - want.y) / max(0.01, b.height), bi, pi)
            }
        }
        for (_, bi, pi) in pairs.sorted(by: { $0.0 < $1.0 }) where result[bi] == nil && !used.contains(pi) {
            result[bi] = poses[pi]
            used.insert(pi)
        }
        return result
    }
}

/// A person's size and stance in the picture, worked out from their landmarks (or their box when
/// none were found) and smoothed over time. This is what framing measures against: "cut at the
/// waist" means a point a known distance below the neck.
///
/// Proportions measured on real church pictures (2026-12-13), in torso lengths (neck to hips): the
/// upper-body box starts 0.65 above the neck and ends 0.93 below it; the nose is 0.36 above the
/// neck; the shoulders are 0.62 wide.
public struct BodyMeasure: Equatable, Sendable {
    /// Neck to hips, in picture heights.
    public var torso: Double
    /// How far below the top of the box the neck sits, in picture heights.
    public var neckBelowBoxTop: Double
    /// Which way they face: -1 = toward the left of the picture, +1 = toward the right.
    public var facing: Double

    public static let boxTopAboveNeck = 0.65
    public static let boxBottomBelowNeck = 0.93
    public static let headTopAboveNeck = 0.66

    public init(torso: Double, neckBelowBoxTop: Double, facing: Double) {
        self.torso = torso; self.neckBelowBoxTop = neckBelowBoxTop; self.facing = facing
    }

    /// From the box alone.
    public static func fromBox(_ box: CGRect) -> BodyMeasure {
        let torso = box.height / (boxTopAboveNeck + boxBottomBelowNeck)
        return BodyMeasure(torso: torso, neckBelowBoxTop: boxTopAboveNeck * torso, facing: 0)
    }

    /// From one sighting: the landmarks when found, else the box (unless the picture cuts it off).
    public static func measure(box: CGRect, pose: BodyPoints?) -> BodyMeasure? {
        let boxCut = box.maxY > 0.97 || box.minY < 0.01
        guard let pose, let neck = pose.neckPoint else { return boxCut ? nil : fromBox(box) }
        // Picture heights per unit of picture width (pictures are 16:9).
        let wide = 16.0 / 9.0
        var guesses: [Double] = []
        if let hip = pose.hipY, hip - neck.y > 0.01 { guesses.append(hip - neck.y) }
        if let nose = pose.nose, neck.y - nose.y > 0.005 { guesses.append((neck.y - nose.y) / 0.36) }
        if let l = pose.leftShoulder, let r = pose.rightShoulder, abs(l.x - r.x) > 0.005 {
            guesses.append(abs(l.x - r.x) * wide / 0.62)
        }
        if !boxCut { guesses.append(box.height / (boxTopAboveNeck + boxBottomBelowNeck)) }
        guard !guesses.isEmpty else { return nil }
        // Turning sideways narrows the shoulders and bowing shortens the nose: trust the largest
        // two guesses (or the hips alone, when seen).
        let torso: Double
        if let hip = pose.hipY, hip - neck.y > 0.01 { torso = hip - neck.y }
        else { let s = guesses.sorted(by: >); torso = s.prefix(2).reduce(0, +) / Double(min(2, s.count)) }
        var facing = 0.0
        if let nose = pose.nose, let l = pose.leftShoulder, let r = pose.rightShoulder {
            let half = max(0.005, abs(l.x - r.x) / 2)
            facing = max(-1, min(1, (nose.x - neck.x) / half))
        }
        return BodyMeasure(torso: torso, neckBelowBoxTop: neck.y - box.minY, facing: facing)
    }

    /// Eases toward a new sighting.
    public func blended(with new: BodyMeasure, alpha: Double = 0.35) -> BodyMeasure {
        BodyMeasure(torso: torso + (new.torso - torso) * alpha,
                    neckBelowBoxTop: neckBelowBoxTop + (new.neckBelowBoxTop - neckBelowBoxTop) * alpha,
                    facing: facing + (new.facing - facing) * alpha * 0.6)
    }
}
