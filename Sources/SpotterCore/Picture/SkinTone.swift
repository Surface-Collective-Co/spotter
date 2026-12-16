import Foundation

/// The color of someone's skin as a camera shows it, and whether it looks natural.
///
/// On a round color graph (hue is the direction, strength the distance out) skin of every shade
/// falls in nearly the same direction, because what shows through is blood under more or less
/// brown. What differs between people is mostly how bright it is, so brightness is never judged here.
public struct SkinTone: Equatable, Sendable {
    /// How strong red and blue are next to green, in doublings.
    public var red: Double
    public var blue: Double

    public init(red: Double, blue: Double) { self.red = red; self.blue = blue }

    /// The direction of the line natural skin falls along, in degrees from "more blue" towards "more red".
    /// Faces from light to deep in well-lit public portraits measured 107 to 133, 121 on average.
    public static let line = 123.0
    /// People differ, rosy skin one way and olive skin the other, so this much either way is natural too.
    public static let natural = 105.0...143.0
    static let naturalStrength = 0.06...0.36

    public var place: ColorPlace { ColorPlace(red: pow(2, red), green: 1, blue: pow(2, blue)) }

    public enum Verdict: Equatable, Sendable {
        case natural
        /// It leans one way, in words ("a little too green").
        case off(String)
        /// So far off that it's the light on the face, not the camera's settings.
        case coloredLight

        public var words: String {
            switch self {
            case .natural: return "Skin looks natural."
            case .off(let how): return "Skin looks \(how)."
            case .coloredLight: return "The light on this face looks strongly colored."
            }
        }
    }

    public var verdict: Verdict {
        let p = place
        if p.strength < Self.naturalStrength.lowerBound { return .off("gray, with hardly any color") }
        // −180...180, positive towards yellow and green, negative towards pink and blue.
        let turn = (p.angle - Self.line + 540).truncatingRemainder(dividingBy: 360) - 180
        if abs(turn) > 70 {
            // Nearly gray turns any way at the slightest tint; strong color this far off is the light.
            return p.strength > 0.12 ? .coloredLight : .off(turn < 0 ? "too blue" : "too green")
        }
        if p.strength > 0.6 { return .coloredLight }
        if Self.natural.contains(p.angle) {
            return p.strength > Self.naturalStrength.upperBound ? .off("too orange") : .natural
        }
        let past = p.angle < Self.natural.lowerBound ? Self.natural.lowerBound - p.angle : p.angle - Self.natural.upperBound
        let much = past < 12 ? "a little too " : past > 35 ? "much too " : "too "
        return .off(much + (turn < 0 ? "pink" : p.strength > 0.3 ? "yellow" : "green"))
    }

    /// How strong skin's color usually is, in the same portraits (0.12 to 0.33).
    static let usualStrength = 0.23

    /// The natural color this skin most likely has: on the line, and mostly as strong as skin
    /// usually is. Its strength now says little, because a tint washes skin out or deepens it too;
    /// trusting it would leave the rest of the picture too cool or too warm.
    public var target: SkinTone {
        ColorPlace(angle: Self.line, strength: 0.7 * Self.usualStrength + 0.3 * min(0.4, place.strength)).tone
    }

    /// Reads a block of RGBA pixels from the middle of a face. Eyes, beards, glasses and shine are
    /// left out by taking the middle value of what's neither the darkest nor the brightest.
    public init?(rgba: [UInt8]) {
        var found: [(luma: Double, red: Double, blue: Double)] = []
        for i in 0..<rgba.count / 4 {
            let r = Double(rgba[i * 4]), g = Double(rgba[i * 4 + 1]), b = Double(rgba[i * 4 + 2])
            guard max(r, g, b) < 250, max(r, g, b) > 20 else { continue }
            found.append((PictureReading.luma(r, g, b), log2(max(1, r) / max(1, g)), log2(max(1, b) / max(1, g))))
        }
        guard found.count >= 40, found.count > rgba.count / 4 / 5 else { return nil }
        found.sort { $0.luma < $1.luma }
        let skin = found[found.count * 3 / 10 ..< found.count * 9 / 10]
        func middle(_ v: [Double]) -> Double { let s = v.sorted(); return s[s.count / 2] }
        self.init(red: middle(skin.map(\.red)), blue: middle(skin.map(\.blue)))
    }
}

/// A place on the round color graph.
public struct ColorPlace: Equatable, Sendable {
    /// Right is bluer, up is redder; the middle is gray.
    public var x: Double
    public var y: Double

    /// How far out the edge of the graph is. Stronger colors than this are drawn on the edge.
    public static let edge = 0.5

    public init(red: Double, green: Double, blue: Double) {
        let luma = max(0.001, PictureReading.luma(red, green, blue))
        x = (blue / luma - 1) / 1.8556
        y = (red / luma - 1) / 1.5748
    }

    public init(angle: Double, strength: Double) {
        x = cos(angle * .pi / 180) * strength
        y = sin(angle * .pi / 180) * strength
    }

    /// 0...360, counted from "more blue" towards "more red".
    public var angle: Double {
        let a = atan2(y, x) * 180 / .pi
        return a < 0 ? a + 360 : a
    }
    public var strength: Double { hypot(x, y) }

    var tone: SkinTone {
        let r = 1 + 1.5748 * y, b = 1 + 1.8556 * x
        let g = (1 - 0.2126 * r - 0.0722 * b) / 0.7152
        return SkinTone(red: log2(max(0.01, r) / max(0.01, g)), blue: log2(max(0.01, b) / max(0.01, g)))
    }
}

/// Someone's face in a camera's picture.
public struct FaceReading: Equatable, Sendable {
    /// Where it is, as a share of the picture from its top left.
    public var box: CGRect
    public var skin: SkinTone
    /// 0 (black) to 1 (white).
    public var brightness: Double
    /// Share of the face too bright to show any detail.
    public var tooBright: Double

    public init(box: CGRect, skin: SkinTone, brightness: Double, tooBright: Double = 0) {
        self.box = box; self.skin = skin; self.brightness = brightness; self.tooBright = tooBright
    }
}

/// What the graphs on a camera's page show: every color and brightness in its picture.
public struct ColorReading: Equatable, Sendable {
    public static let colorSide = 64, lightSteps = 64

    /// How much of the picture is each color, `colorSide` × `colorSide` from the top left, 0...1.
    public var colors: [Double]
    /// How much of the picture is this bright, from dark to bright, 0...1.
    public var light: [Double]
    public var brightness: Double
    public var tooBright: Double
    public var tooDark: Double
    /// How strong the picture's colors are overall; next to nothing = black and white.
    public var strength: Double
    public var face: FaceReading?
    /// There's a face, but it's too small to judge.
    public var faceIsSmall = false

    /// Reads a block of RGBA pixels.
    public init?(rgba: [UInt8]) {
        let n = rgba.count / 4, side = Self.colorSide
        guard n > 0 else { return nil }
        var colors = [Double](repeating: 0, count: side * side), light = [Double](repeating: 0, count: Self.lightSteps)
        var sum = 0.0, bright = 0, dark = 0, strong = 0.0, counted = 0
        for i in 0..<n {
            let r = Double(rgba[i * 4]), g = Double(rgba[i * 4 + 1]), b = Double(rgba[i * 4 + 2])
            let y = PictureReading.luma(r, g, b)
            sum += y
            if y >= 247 { bright += 1 }
            if y <= 8 { dark += 1 }
            light[min(Self.lightSteps - 1, Int(y / 256 * Double(Self.lightSteps)))] += 1
            // Nearly black or blown out pixels have no color worth showing.
            guard max(r, g, b) > 24, min(r, g, b) < 250 else { continue }
            var p = ColorPlace(red: r, green: g, blue: b)
            counted += 1
            strong += p.strength
            if p.strength > ColorPlace.edge { p = ColorPlace(angle: p.angle, strength: ColorPlace.edge) }
            let column = min(side - 1, Int((p.x / ColorPlace.edge + 1) / 2 * Double(side)))
            let row = min(side - 1, Int((1 - p.y / ColorPlace.edge) / 2 * Double(side)))
            colors[row * side + column] += 1
        }
        // Square roots, so small patches of color still show next to a big plain wall.
        let most = colors.max() ?? 0
        self.colors = most > 0 ? colors.map { ($0 / most).squareRoot() } : colors
        // The ends hold everything black or blown out, and mustn't squash the rest of the graph.
        let tallest = max(1, light.dropFirst().dropLast().max() ?? 0)
        self.light = light.map { min(1, $0 / tallest) }
        brightness = sum / Double(n) / 255
        tooBright = Double(bright) / Double(n)
        tooDark = Double(dark) / Double(n)
        strength = counted > 0 ? strong / Double(counted) : 0
    }

    /// The brightness in a sentence. Skin has every brightness there is, so a face is only called
    /// dark next to what's behind it or when hardly anything of it shows.
    public var lightWords: String {
        func percent(_ v: Double) -> String { "\(max(1, Int((v * 100).rounded())))%" }
        if let face {
            if face.tooBright > 0.05 { return "Part of the face is too bright to show detail." }
            if face.brightness > 0.82 { return "The face is very bright." }
            if face.brightness < 0.1 { return "The face is very dark." }
            if face.brightness < 0.35, brightness > face.brightness * 1.6 { return "The face is darker than what's around it." }
            return tooBright > 0.05 ? "The face is fine, but \(percent(tooBright)) of the picture is too bright to show detail."
                : "The brightness of the face looks fine."
        }
        if tooBright > 0.05 { return "\(percent(tooBright)) of the picture is too bright to show detail." }
        if tooDark > 0.5 { return "\(percent(tooDark)) of the picture is too dark to show detail." }
        return "Nothing much is too bright or too dark."
    }

    /// Skin in a sentence.
    public var skinWords: String {
        if let face { return face.skin.verdict.words }
        return faceIsSmall ? "The face is too small to judge. Zoom in on someone." : "Zoom in on someone's face to see their skin tone."
    }

    /// Why “Fix skin tone” can't work from this picture, or nil when it can.
    public var skinFixRefusal: String? {
        guard let face else { return skinWords }
        switch face.skin.verdict {
        case .natural: return "Skin already looks natural."
        case .coloredLight: return "The light on this face looks strongly colored, so Spotter can't tell what's natural. Use the normal white lights. If they're on already, pick something white first."
        case .off: return strength < 0.03 ? "The whole picture has hardly any color. Turn up the color strength first." : nil
        }
    }
}

/// A spot someone clicked to say "this is white".
public enum WhiteSpot {
    /// How far from gray a white thing can look through a badly set camera.
    static let mostTint = 0.8

    /// Reads the spot, or says in words why it can't be used.
    public static func read(rgba: [UInt8]) -> Result<PictureReading, Refusal> {
        let n = rgba.count / 4
        var reds: [Double] = [], blues: [Double] = [], lumas: [Double] = []
        var blown = 0
        for i in 0..<n {
            let r = Double(rgba[i * 4]), g = Double(rgba[i * 4 + 1]), b = Double(rgba[i * 4 + 2])
            lumas.append(PictureReading.luma(r, g, b) / 255)
            if max(r, g, b) >= 250 { blown += 1; continue }
            reds.append(log2(max(1, r) / max(1, g))); blues.append(log2(max(1, b) / max(1, g)))
        }
        guard n > 0 else { return .failure(.noPicture) }
        let brightness = lumas.reduce(0, +) / Double(n)
        guard brightness > 0.12 else { return .failure(.tooDark) }
        guard blown < n / 4 else { return .failure(.tooBright) }
        func mean(_ v: [Double]) -> Double { v.reduce(0, +) / Double(v.count) }
        func spread(_ v: [Double]) -> Double { let m = mean(v); return mean(v.map { abs($0 - m) }) }
        guard spread(reds) < 0.15, spread(blues) < 0.15, spread(lumas) < 0.12 else { return .failure(.mixed) }
        let red = mean(reds), blue = mean(blues)
        guard abs(red) < mostTint, abs(blue) < mostTint else { return .failure(.colored) }
        return .success(PictureReading(brightness: brightness, red: red, blue: blue, strength: 0))
    }

    public enum Refusal: Error, Equatable, LocalizedError {
        case noPicture, tooBright, tooDark, mixed, colored, skin

        public var errorDescription: String? {
            switch self {
            case .noPicture: return "There's no picture to pick from."
            case .tooBright: return "That spot is too bright to show its color. Pick something white that isn't glaring, or something gray."
            case .tooDark: return "That spot is too dark. Pick something white or gray in the light."
            case .mixed: return "That spot has more than one color in it. Pick the middle of something plain white or gray."
            case .colored: return "That spot is clearly colored. Pick something white or gray."
            case .skin: return "That's someone's face. Pick something white or gray, like a shirt or a sheet of paper."
            }
        }
    }
}
