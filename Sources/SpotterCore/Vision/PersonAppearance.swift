import CoreGraphics
import CoreVideo
import Foundation

/// A lightweight colour signature of a person's upper body (clothing & brightness),
/// sampled from the middle of their box so background walls don't pollute it. The top and
/// bottom halves are kept apart, so a dark jacket over a white shirt doesn't look the same as
/// a white shirt with dark trousers: on real church pictures (2026-12-13) that halved the times
/// two different people looked alike.
public struct AppearanceSignature: Equatable, Sendable {
    /// 24 normalised bins (8 red + 8 green + 8 blue) for each part of the torso crop, top first.
    public var bins: [Double]

    public init(bins: [Double]) {
        self.bins = bins
    }

    /// Distance in 0...1 (0 = identical, 1 = completely different): the average over the parts.
    public func distance(to other: AppearanceSignature) -> Double {
        guard bins.count == other.bins.count, !bins.isEmpty else { return 1 }
        // Each of the 3 channels sums to 1, so the most one 24-bin part can differ by is 6.
        let parts = bins.count % 24 == 0 ? bins.count / 24 : 1
        let size = bins.count / parts
        var total = 0.0
        for part in 0..<parts {
            var sum = 0.0
            for i in part * size..<(part + 1) * size { sum += abs(bins[i] - other.bins[i]) }
            total += min(1, sum / 6.0)
        }
        return total / Double(parts)
    }

    /// Blends a new observation into this signature (slow EMA so lighting shifts adapt).
    public func blended(with newer: AppearanceSignature, alpha: Double = 0.15) -> AppearanceSignature {
        guard bins.count == newer.bins.count else { return newer }
        let a = max(0, min(1, alpha))
        return AppearanceSignature(bins: zip(bins, newer.bins).map { (1 - a) * $0 + a * $1 })
    }

    /// Extracts a signature from a 32BGRA pixel buffer for a normalised top-left `box`.
    public static func extract(from pixelBuffer: CVPixelBuffer, box: CGRect) -> AppearanceSignature? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }

        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard w > 0, h > 0 else { return nil }

        // Central 60% of the upper-body box to focus on clothing/torso, top half then bottom half.
        let inset = box.insetBy(dx: box.width * 0.2, dy: box.height * 0.2)
        let x0 = max(0, min(w - 1, Int((inset.minX * Double(w)).rounded())))
        let x1 = max(x0 + 1, min(w, Int((inset.maxX * Double(w)).rounded())))
        let y0 = max(0, min(h - 1, Int((inset.minY * Double(h)).rounded())))
        let y1 = max(y0 + 1, min(h, Int((inset.maxY * Double(h)).rounded())))
        let mid = max(y0 + 1, (y0 + y1) / 2)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        func part(_ top: Int, _ bottom: Int) -> [Double]? {
            let steps = 10
            var bins = [Double](repeating: 0, count: 24)
            var count = 0.0
            for sy in 0..<steps {
                let py = min(h - 1, top + max(1, bottom - top) * sy / steps)
                let row = ptr + py * bytesPerRow
                for sx in 0..<steps {
                    let px = x0 + (x1 - x0) * sx / steps
                    let off = px * 4
                    let b = Int(row[off]) >> 5      // 0...7
                    let g = Int(row[off + 1]) >> 5  // 0...7
                    let r = Int(row[off + 2]) >> 5  // 0...7
                    bins[r] += 1
                    bins[8 + g] += 1
                    bins[16 + b] += 1
                    count += 1
                }
            }
            guard count > 0 else { return nil }
            return bins.map { $0 / count }
        }
        guard let upper = part(y0, mid), let lower = part(mid, y1) else { return nil }
        return AppearanceSignature(bins: upper + lower)
    }
}

/// Remembers the followed person's appearance so Spotter can re-lock onto them
/// if they briefly step behind a pulpit or someone walks across the shot.
public struct AppearanceMemory: Sendable {
    public private(set) var signature: AppearanceSignature?
    public private(set) var lastSeenAt: Double = -Double.infinity
    /// How long to remember a person's appearance after losing them.
    public var rememberFor: Double = 20.0
    /// Measured on real church pictures: the same person seen again is under 0.21 nineteen times in
    /// twenty; two different people are over 0.28 nineteen times in twenty.
    public var matchThreshold: Double = 0.25
    private var pendingID: Int?
    private var consecutiveMatches = 0

    public init() {}

    public mutating func observe(_ sig: AppearanceSignature, at now: Double) {
        if let signature, signature.distance(to: sig) > matchThreshold { return }
        signature = signature?.blended(with: sig) ?? sig
        lastSeenAt = now
    }

    /// Accepts a changed look for the person being followed (stage lighting, a jacket off).
    public mutating func adapt(to sig: AppearanceSignature, at now: Double) {
        signature = signature?.blended(with: sig) ?? sig
        lastSeenAt = now
    }

    public mutating func reset() {
        signature = nil
        lastSeenAt = -Double.infinity
        pendingID = nil
        consecutiveMatches = 0
    }

    /// Returns the track ID that best matches the remembered person, or nil if none is close enough.
    public func bestMatch(in candidates: [(id: Int, signature: AppearanceSignature)], at now: Double) -> Int? {
        guard let signature, now - lastSeenAt <= rememberFor else { return nil }
        let ranked = candidates.map { ($0.id, signature.distance(to: $0.signature)) }.sorted { $0.1 < $1.1 }
        guard let best = ranked.first, best.1 <= matchThreshold else { return nil }
        if ranked.count > 1, ranked[1].1 - best.1 < 0.06 { return nil }
        return best.0
    }

    public mutating func confirmMatch(in candidates: [(id: Int, signature: AppearanceSignature)], at now: Double) -> Int? {
        guard let id = bestMatch(in: candidates, at: now) else {
            pendingID = nil
            consecutiveMatches = 0
            return nil
        }
        consecutiveMatches = pendingID == id ? consecutiveMatches + 1 : 1
        pendingID = id
        guard consecutiveMatches >= 3 else { return nil }
        pendingID = nil
        consecutiveMatches = 0
        return id
    }
}
