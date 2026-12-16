import CoreImage
import CoreVideo
import Foundation

/// What part of a camera's picture looks like, in numbers two cameras can be compared by.
public struct PictureReading: Equatable, Sendable {
    /// Average brightness, 0 (black) to 1 (white).
    public var brightness: Double
    /// How strong red and blue are next to green, in doublings (0 = the same).
    public var red: Double
    public var blue: Double
    /// How strong the colors are, 0 (gray) to 1.
    public var strength: Double
    /// Shares of the picture too bright or too dark to show any detail.
    public var tooBright: Double
    public var tooDark: Double

    public init(brightness: Double, red: Double, blue: Double, strength: Double, tooBright: Double = 0, tooDark: Double = 0) {
        self.brightness = brightness; self.red = red; self.blue = blue; self.strength = strength
        self.tooBright = tooBright; self.tooDark = tooDark
    }

    static func luma(_ r: Double, _ g: Double, _ b: Double) -> Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }

    /// Reads a block of RGBA pixels. Pixels that are blown out or black say nothing about color,
    /// so only the rest count for it. nil when there's too little to go on.
    public init?(rgba: [UInt8]) {
        let n = rgba.count / 4
        guard n > 0 else { return nil }
        var r = 0.0, g = 0.0, b = 0.0, sat = 0.0, luma = 0.0
        var counted = 0, bright = 0, dark = 0
        for i in 0..<n {
            let pr = Double(rgba[i * 4]), pg = Double(rgba[i * 4 + 1]), pb = Double(rgba[i * 4 + 2])
            let top = max(pr, pg, pb), low = min(pr, pg, pb)
            let y = Self.luma(pr, pg, pb)
            luma += y
            if y >= 247 { bright += 1 }
            if y <= 8 { dark += 1 }
            guard top < 250, top > 24 else { continue }
            counted += 1
            r += pr; g += pg; b += pb
            sat += (top - low) / top
        }
        guard counted > n / 20, g > 0 else { return nil }
        self.init(brightness: luma / Double(n) / 255, red: log2(max(1, r) / g), blue: log2(max(1, b) / g),
                  strength: sat / Double(counted), tooBright: Double(bright) / Double(n), tooDark: Double(dark) / Double(n))
    }

    /// The same reading with another tint, for "this should look like that".
    public func with(red: Double, blue: Double) -> PictureReading {
        var r = self
        r.red = red; r.blue = blue
        return r
    }

    public static func average(_ all: [PictureReading]) -> PictureReading? {
        guard !all.isEmpty else { return nil }
        func mean(_ k: KeyPath<PictureReading, Double>) -> Double { all.map { $0[keyPath: k] }.reduce(0, +) / Double(all.count) }
        return PictureReading(brightness: mean(\.brightness), red: mean(\.red), blue: mean(\.blue), strength: mean(\.strength),
                              tooBright: mean(\.tooBright), tooDark: mean(\.tooDark))
    }
}

/// How one camera's picture differs from another's. Positive = this one has more.
public struct PictureDifference: Equatable, Sendable {
    /// In doublings: 0.5 is about 40% brighter.
    public var brightness: Double
    public var red: Double
    public var blue: Double
    public var strength: Double

    public init(_ this: PictureReading, from other: PictureReading) {
        brightness = log2(max(0.01, this.brightness) / max(0.01, other.brightness))
        red = this.red - other.red
        blue = this.blue - other.blue
        strength = this.strength - other.strength
    }

    static let brightnessNoticed = 0.14, colorNoticed = 0.05, strengthNoticed = 0.06

    /// Close enough that a cut between the two wouldn't jump.
    public var isClose: Bool {
        abs(brightness) < Self.brightnessNoticed && abs(red) < Self.colorNoticed && abs(blue) < Self.colorNoticed
            && abs(strength) < Self.strengthNoticed
    }

    /// One number to tell better from worse: 1 = just noticeable on one count.
    public var size: Double {
        let parts = [brightness / Self.brightnessNoticed, red / Self.colorNoticed, blue / Self.colorNoticed, strength / Self.strengthNoticed]
        return parts.map { $0 * $0 }.reduce(0, +).squareRoot()
    }

    var colorSize: Double { hypot(red, blue) / Self.colorNoticed }

    /// "a little warmer and darker", or nil when they match.
    public var words: String? {
        func much(_ v: Double, _ noticed: Double) -> String { abs(v) < noticed * 2.5 ? "a little " : abs(v) > noticed * 8 ? "much " : "" }
        var said: [String] = []
        let warmth = red - blue, green = -(red + blue) / 2
        if abs(warmth) >= Self.colorNoticed * 1.4 { said.append(much(warmth, Self.colorNoticed * 1.4) + (warmth > 0 ? "warmer" : "cooler")) }
        if abs(green) >= Self.colorNoticed { said.append(much(green, Self.colorNoticed) + (green > 0 ? "greener" : "pinker")) }
        if said.isEmpty, max(abs(red), abs(blue)) >= Self.colorNoticed {
            said.append("a little " + (abs(red) > abs(blue) ? (red > 0 ? "redder" : "less red") : (blue > 0 ? "bluer" : "less blue")))
        }
        if abs(brightness) >= Self.brightnessNoticed { said.append(much(brightness, Self.brightnessNoticed) + (brightness > 0 ? "brighter" : "darker")) }
        if abs(strength) >= Self.strengthNoticed { said.append(much(strength, Self.strengthNoticed) + (strength > 0 ? "more colorful" : "paler")) }
        guard let last = said.last else { return nil }
        return said.count == 1 ? last : said.dropLast().joined(separator: ", ") + " and " + last
    }
}

/// The parts of two cameras' pictures to compare.
public struct MatchArea: Equatable, Sendable {
    public var this: CGRect
    public var other: CGRect
    /// Both are on a person (as opposed to the middle of each picture).
    public var onPeople: Bool

    static let middle = CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)

    /// The person each camera shows best, when both show one; otherwise the middle of both.
    public static func pick(this: [Track], thisTarget: Int?, other: [Track], otherTarget: Int?) -> MatchArea {
        func best(_ t: [Track], _ target: Int?) -> CGRect? {
            let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
            let boxes = t.filter { $0.id == target }.map(\.box) + t.map(\.box).sorted { $0.width * $0.height > $1.width * $1.height }
            return boxes.map { $0.intersection(whole) }.first { $0.width > 0.02 && $0.height > 0.04 }
        }
        if let a = best(this, thisTarget), let b = best(other, otherTarget) { return MatchArea(this: a, other: b, onPeople: true) }
        return middles
    }

    /// The middle of both pictures.
    public static let middles = MatchArea(this: middle, other: middle, onPeople: false)
}

/// Measures pictures, and draws the helpers over them (too bright, in focus).
public final class PictureMeter: @unchecked Sendable {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    public init() {}

    /// `area` is a share of the picture, from its top left.
    public func read(_ frame: CVPixelBuffer, area: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> PictureReading? {
        PictureReading(rgba: pixels(CIImage(cvPixelBuffer: frame), area: area, width: 128, height: 72))
    }

    /// Everything the graphs show. Pass the place of the followed person so theirs is the face it judges.
    public func colors(_ frame: CVPixelBuffer, target: CGRect? = nil) -> ColorReading? {
        let image = CIImage(cvPixelBuffer: frame)
        guard var reading = ColorReading(rgba: pixels(image, area: CGRect(x: 0, y: 0, width: 1, height: 1), width: 192, height: 108)) else { return nil }
        if let box = FaceFinder.pick(FaceFinder.faces(in: frame), target: target) {
            reading.face = face(image, box)
            reading.faceIsSmall = reading.face == nil
        }
        return reading
    }

    /// The face to judge right now, near `last` when it was found before.
    public func face(_ frame: CVPixelBuffer, target: CGRect?, last: CGRect?) -> FaceReading? {
        FaceFinder.pick(FaceFinder.faces(in: frame), target: target, last: last).flatMap { face(CIImage(cvPixelBuffer: frame), $0) }
    }

    /// Smaller than this, in picture dots, and the edges and hair would count as skin.
    static let smallestFace = 28.0

    func face(_ image: CIImage, _ box: CGRect) -> FaceReading? {
        guard box.width * image.extent.width >= Self.smallestFace else { return nil }
        // Cheeks and nose, without hair, ears, the mouth or what's behind.
        let middle = CGRect(x: box.minX + box.width * 0.22, y: box.minY + box.height * 0.32, width: box.width * 0.56, height: box.height * 0.38)
        let px = pixels(image, area: middle, width: 32, height: 32)
        guard let skin = SkinTone(rgba: px), let all = PictureReading(rgba: px) else { return nil }
        return FaceReading(box: box, skin: skin, brightness: all.brightness, tooBright: all.tooBright)
    }

    /// Reads a small spot around a point someone picked as white.
    public func whiteSpot(_ frame: CVPixelBuffer, at point: CGPoint) -> Result<PictureReading, WhiteSpot.Refusal> {
        let image = CIImage(cvPixelBuffer: frame)
        return WhiteSpot.read(rgba: pixels(image, area: Self.spot(at: point, in: image.extent.size), width: 24, height: 24))
    }

    /// How wide the spot is, as a share of the picture.
    public static let spotWidth = 0.02

    static func spot(at p: CGPoint, in size: CGSize) -> CGRect {
        let w = spotWidth, h = spotWidth * size.width / max(1, size.height)
        return CGRect(x: max(0, min(1 - w, p.x - w / 2)), y: max(0, min(1 - h, p.y - h / 2)), width: w, height: h)
    }

    func pixels(_ image: CIImage, area: CGRect, width: Int, height: Int) -> [UInt8] {
        let e = image.extent
        guard e.width > 0, e.height > 0, area.width > 0, area.height > 0 else { return [] }
        // CoreImage counts from the bottom left.
        let r = CGRect(x: e.minX + area.minX * e.width, y: e.minY + (1 - area.maxY) * e.height, width: area.width * e.width, height: area.height * e.height)
        let small = image.cropped(to: r)
            .transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(width) / r.width, y: CGFloat(height) / r.height))
        var out = [UInt8](repeating: 0, count: width * height * 4)
        out.withUnsafeMutableBytes {
            context.render(small, toBitmap: $0.baseAddress!, rowBytes: width * 4, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                           format: .RGBA8, colorSpace: space)
        }
        return out
    }

    /// A see-through picture to lay over the camera's: red stripes where it's too bright to show
    /// detail, yellow where edges are sharp.
    public func helpers(_ frame: CVPixelBuffer, tooBright: Bool, sharpEdges: Bool) -> CGImage? {
        let w = 640, h = 360
        let px = pixels(CIImage(cvPixelBuffer: frame), area: CGRect(x: 0, y: 0, width: 1, height: 1), width: w, height: h)
        guard !px.isEmpty else { return nil }
        var out = Self.helperPixels(px, width: w, height: h, tooBright: tooBright, sharpEdges: sharpEdges)
        return out.withUnsafeMutableBytes { raw -> CGImage? in
            CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }

    static func helperPixels(_ px: [UInt8], width w: Int, height h: Int, tooBright: Bool, sharpEdges: Bool) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: px.count)
        func luma(_ i: Int) -> Int { (Int(px[i * 4]) * 54 + Int(px[i * 4 + 1]) * 183 + Int(px[i * 4 + 2]) * 19) >> 8 }
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x, l = luma(i)
                if tooBright && l >= 243 {
                    if (x + y) % 8 < 4 { out[i * 4] = 230; out[i * 4 + 1] = 50; out[i * 4 + 2] = 50; out[i * 4 + 3] = 255 }
                } else if sharpEdges && x > 0 && y > 0 && x < w - 1 && y < h - 1 {
                    // Only a sharp edge jumps this far between neighbours.
                    let jump = max(abs(luma(i + 1) - luma(i - 1)), abs(luma(i + w) - luma(i - w)))
                    if jump > 56 { out[i * 4] = 255; out[i * 4 + 1] = 214; out[i * 4 + 2] = 10; out[i * 4 + 3] = 255 }
                }
            }
        }
        return out
    }
}
