import CoreGraphics
import Foundation

/// A person followed across pictures, with a stable number.
public struct Track: Identifiable, Equatable, Sendable {
    public var id: Int
    public var box: CGRect
    /// Movement of the box centre, in picture-widths per second.
    public var velocity: CGVector
    public var firstSeen: Double
    public var lastSeen: Double
    public var hits: Int
    /// Their size and which way they face, smoothed (nil until measured).
    public var body: BodyMeasure?

    public init(id: Int, box: CGRect, velocity: CGVector, firstSeen: Double, lastSeen: Double, hits: Int,
                body: BodyMeasure? = nil) {
        self.id = id; self.box = box; self.velocity = velocity; self.firstSeen = firstSeen
        self.lastSeen = lastSeen; self.hits = hits; self.body = body
    }

    public var center: CGPoint { CGPoint(x: box.midX, y: box.midY) }
    public func age(at t: Double) -> Double { t - firstSeen }
    public func missing(at t: Double) -> Double { t - lastSeen }

    /// Where the box should be `dt` seconds after it was last seen.
    public func predicted(at t: Double) -> CGRect {
        let dt = max(0, min(0.5, t - lastSeen))
        return box.offsetBy(dx: velocity.dx * dt, dy: velocity.dy * dt)
    }
}

/// Keeps people's numbers steady from picture to picture, so the follow camera
/// stays with the same person when someone else walks past.
public final class PersonTracker: @unchecked Sendable {
    public private(set) var tracks: [Track] = []
    private var nextID = 1
    /// How long a person can vanish (turned away, behind the pulpit) before being forgotten.
    public var forgetAfter: Double = 1.5

    public init() {}

    @discardableResult
    public func update(_ detections: [Detection], at t: Double) -> [Track] {
        tracks.removeAll { $0.missing(at: t) > forgetAfter }
        var unmatchedTracks = Set(tracks.indices)
        var unmatchedDets = Set(detections.indices)
        var pairs: [(score: Double, track: Int, det: Int)] = []
        for ti in tracks.indices {
            let predicted = tracks[ti].predicted(at: t)
            for di in detections.indices {
                let s = Self.matchScore(predicted, detections[di].box)
                if s > 0 { pairs.append((s, ti, di)) }
            }
        }
        for p in pairs.sorted(by: { $0.score > $1.score })
        where unmatchedTracks.contains(p.track) && unmatchedDets.contains(p.det) {
            unmatchedTracks.remove(p.track)
            unmatchedDets.remove(p.det)
            var tr = tracks[p.track]
            let newBox = detections[p.det].box
            let dt = max(1e-3, t - tr.lastSeen)
            let measured = CGVector(dx: (newBox.midX - tr.box.midX) / dt, dy: (newBox.midY - tr.box.midY) / dt)
            tr.velocity = CGVector(dx: 0.7 * tr.velocity.dx + 0.3 * measured.dx, dy: 0.7 * tr.velocity.dy + 0.3 * measured.dy)
            tr.box = Self.blend(tr.box, newBox, 0.6)
            if let m = BodyMeasure.measure(box: newBox, pose: detections[p.det].pose) {
                // Measured against the raw box; kept against the smoothed one.
                var m2 = m
                m2.neckBelowBoxTop += newBox.minY - tr.box.minY
                // Only landmarks say which way someone faces.
                if detections[p.det].pose == nil { m2.facing = tr.body?.facing ?? 0 }
                tr.body = tr.body?.blended(with: m2) ?? m2
            }
            tr.lastSeen = t
            tr.hits += 1
            tracks[p.track] = tr
        }
        for di in unmatchedDets.sorted() {
            let d = detections[di]
            tracks.append(Track(id: nextID, box: d.box, velocity: .zero, firstSeen: t, lastSeen: t, hits: 1,
                                body: BodyMeasure.measure(box: d.box, pose: d.pose)))
            nextID += 1
        }
        // A person not seen this frame slows down rather than sliding off forever.
        for i in tracks.indices where tracks[i].lastSeen < t {
            tracks[i].velocity = CGVector(dx: tracks[i].velocity.dx * 0.8, dy: tracks[i].velocity.dy * 0.8)
        }
        return tracks
    }

    public func reset() { tracks.removeAll() }

    public func track(_ id: Int) -> Track? { tracks.first { $0.id == id } }

    /// 0 = no match. Overlap wins; nearby centres (relative to size) are a fallback.
    static func matchScore(_ a: CGRect, _ b: CGRect) -> Double {
        let iou = Self.iou(a, b)
        if iou > 0.1 { return 1 + iou }
        let size = max(a.height, b.height, 0.02)
        let dist = hypot(a.midX - b.midX, a.midY - b.midY) / size
        let sizeRatio = max(a.height, b.height) / max(1e-3, min(a.height, b.height))
        if dist < 1.0 && sizeRatio < 1.8 { return 1 - dist }
        return 0
    }

    public static func iou(_ a: CGRect, _ b: CGRect) -> Double {
        let i = a.intersection(b)
        guard !i.isNull, i.width > 0, i.height > 0 else { return 0 }
        let inter = i.width * i.height
        return inter / (a.width * a.height + b.width * b.height - inter)
    }

    static func blend(_ a: CGRect, _ b: CGRect, _ k: Double) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * k, y: a.minY + (b.minY - a.minY) * k,
               width: a.width + (b.width - a.width) * k, height: a.height + (b.height - a.height) * k)
    }
}
