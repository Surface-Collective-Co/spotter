import CoreGraphics
import CoreVideo
import Vision

/// Finds faces in a picture, to see how skin looks. It only finds where they are, not whose they are.
public enum FaceFinder {
    /// Faces as shares of the picture from its top left, biggest first.
    public static func faces(in frame: CVPixelBuffer) -> [CGRect] {
        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cvPixelBuffer: frame, options: [:]).perform([request])
        return (request.results ?? []).map { f in
            let b = f.boundingBox
            return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
        }
        .sorted { $0.width * $0.height > $1.width * $1.height }
    }

    /// The face to judge: on the person the camera follows, near where it was last, or the biggest.
    public static func pick(_ faces: [CGRect], target: CGRect?, last: CGRect? = nil) -> CGRect? {
        func middle(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
        if let last {
            // Someone else's face isn't a stand-in for this one.
            let near = faces.min { hypot($0.midX - last.midX, $0.midY - last.midY) < hypot($1.midX - last.midX, $1.midY - last.midY) }
            return near.flatMap { hypot($0.midX - last.midX, $0.midY - last.midY) < 0.15 + last.width ? $0 : nil }
        }
        if let target, let theirs = faces.first(where: { target.insetBy(dx: -0.02, dy: -0.05).contains(middle($0)) }) { return theirs }
        return faces.first
    }
}
