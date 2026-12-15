import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import Vision

/// How far a picture's contents slid between two pictures, used to measure a camera's lens.
public enum ImageShift {
    /// The contents' movement from `before` to `after`, as shares of the picture's width and
    /// height: positive x = contents moved right, positive y = contents moved down. nil if
    /// Vision couldn't line them up.
    public static func shift(from before: CGImage, to after: CGImage) -> CGVector? {
        // Vision reports how to move the targeted image (`before`) to line up with the handler's (`after`).
        let request = VNTranslationalImageRegistrationRequest(targetedCGImage: before, options: [:])
        let handler = VNImageRequestHandler(cgImage: after, options: [:])
        do { try handler.perform([request]) } catch { return nil }
        guard let t = (request.results?.first as? VNImageTranslationAlignmentObservation)?.alignmentTransform else { return nil }
        let w = Double(after.width), h = Double(after.height)
        guard w > 0, h > 0 else { return nil }
        // Vision's y grows upward; pictures' y grows downward.
        return CGVector(dx: t.tx / w, dy: -t.ty / h)
    }
}

public extension ImageShift {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// A small copy of a camera frame to compare with another.
    static func picture(_ frame: CVPixelBuffer, maxWidth: CGFloat = 640) -> CGImage? {
        var image = CIImage(cvPixelBuffer: frame)
        let width = image.extent.width
        if width > maxWidth, width > 0 {
            image = image.transformed(by: CGAffineTransform(scaleX: maxWidth / width, y: maxWidth / width))
        }
        return context.createCGImage(image, from: image.extent)
    }
}
