import CoreGraphics
import CoreVideo
import Foundation
import Vision

/// A person found in one picture. Boxes are normalised (0...1) with a top-left origin.
public struct Detection: Equatable, Sendable {
    public var box: CGRect
    public var confidence: Float
    /// Their body landmarks, when the pose finder saw them.
    public var pose: BodyPoints?
    public init(box: CGRect, confidence: Float, pose: BodyPoints? = nil) {
        self.box = box; self.confidence = confidence; self.pose = pose
    }
}

/// Finds people with Apple's built-in Vision models (runs on the Neural Engine; no downloads).
/// Uses the upper-body box: head and shoulders frame well and survive a pulpit hiding the legs.
public final class PersonDetector: @unchecked Sendable {
    private let request: VNDetectHumanRectanglesRequest
    private let poseRequest = VNDetectHumanBodyPoseRequest()
    private let lock = NSLock()
    public var minimumConfidence: Float = 0.35
    /// Body landmarks are found on every this-many pictures (they're three times the work of
    /// finding people, and a person's size and stance change slowly).
    public var poseEvery = 3
    private var sincePose = 0

    public init(poseEvery: Int = 3) {
        self.poseEvery = poseEvery
        request = VNDetectHumanRectanglesRequest()
        request.upperBodyOnly = true
    }

    public func detect(in pixelBuffer: CVPixelBuffer) -> [Detection] {
        lock.withLock { run(VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])) }
    }

    public func detect(in image: CGImage) -> [Detection] {
        lock.withLock { run(VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])) }
    }

    /// People and their body landmarks, found together in one pass.
    private func run(_ handler: VNImageRequestHandler) -> [Detection] {
        sincePose = (sincePose + 1) % max(1, poseEvery)
        let withPose = sincePose == 0
        do { try handler.perform(withPose ? [request, poseRequest] : [request]) } catch { return [] }
        var found = (request.results ?? []).compactMap { obs -> Detection? in
            guard obs.confidence >= minimumConfidence else { return nil }
            return Detection(box: Self.topLeft(obs.boundingBox), confidence: obs.confidence)
        }
        guard withPose else { return found }
        let poses = (poseRequest.results ?? []).compactMap { BodyPoints.from($0) }
        for (i, pose) in BodyPoints.attach(poses, to: found.map(\.box)).enumerated() { found[i].pose = pose }
        return found
    }

    /// Vision uses a bottom-left origin; everything else in Spotter uses top-left.
    static func topLeft(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
    }
}
