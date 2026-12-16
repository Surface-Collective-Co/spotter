import CoreImage
import Foundation

/// The picture settings of a pretend camera: the practice camera and the simulator. It answers
/// like a Marshall and really changes the picture, so color, brightness, focus and matching can be
/// tried with no gear.
public final class PretendPicture: PictureControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var settings: PictureSettings
    private var autoFocus = true
    /// 0 = sharp. Positive is focused too near, negative too far.
    private var focusError = 0.0
    private var focusSpeed = 0.0
    private var changes: [PictureChange] = []
    /// The room's light, as how strong red and blue are next to green. Automatic white balance
    /// takes most of it out.
    private var light: (red: Double, blue: Double) = (1, 1)

    public init() {
        var s = PictureSettings(whiteBalance: .auto, exposure: .auto, backlight: false)
        s.red = 64; s.blue = 64; s.colorStrength = 8; s.brightness = 5
        s.iris = 10; s.shutter = 15; s.gain = 2
        settings = s
    }

    /// Every change made, oldest first.
    public var received: [PictureChange] { lock.withLock { changes } }
    public func setLight(red: Double, blue: Double) { lock.withLock { light = (red, blue) } }
    public var current: PictureSettings { lock.withLock { settings } }
    public var isAutoFocus: Bool { lock.withLock { autoFocus } }
    public var blur: Double { lock.withLock { autoFocus ? 0 : abs(focusError) } }

    public func set(_ c: PictureChange) {
        lock.withLock { settings.apply(c); changes.append(c) }
    }

    public func setFocus(_ a: FocusAction) {
        lock.withLock {
            switch a {
            case .auto: autoFocus = true; focusError = 0; focusSpeed = 0
            case .manual: autoFocus = false
            case .once: autoFocus = false; focusError = 0; focusSpeed = 0
            case .nearer(let v): if !autoFocus { focusSpeed = max(0.1, v) }
            case .farther(let v): if !autoFocus { focusSpeed = -max(0.1, v) }
            case .stop: focusSpeed = 0
            }
        }
    }

    public func takeWhite() {
        lock.withLock {
            settings.whiteBalance = .setOnce
            // What a real camera would find: the light taken out.
            settings.red = Self.step(for: 1 / light.red); settings.blue = Self.step(for: 1 / light.blue)
        }
    }

    public func advance(_ dt: Double) {
        lock.withLock { focusError = max(-1, min(1, focusError + focusSpeed * dt)) }
    }

    /// 64 is neutral; each 64 steps doubles or halves the color.
    private static func gain(_ step: Int?) -> Double { pow(2, Double((step ?? 64) - 64) / 64) }
    private static func step(for gain: Double) -> Int { max(0, min(128, Int((log2(gain) * 64).rounded()) + 64)) }

    /// How strongly each color comes through right now, with the room's light.
    var multipliers: (red: Double, green: Double, blue: Double, strength: Double) {
        lock.withLock {
            let s = settings
            let (r, b): (Double, Double)
            switch s.whiteBalance {
            case .manual, .setOnce: r = light.red * Self.gain(s.red); b = light.blue * Self.gain(s.blue)
            case .indoor: r = light.red * 0.8; b = light.blue * 1.25
            case .outdoor: r = light.red * 1.2; b = light.blue * 0.85
            default: r = pow(light.red, 0.2); b = pow(light.blue, 0.2)
            }
            let stops: Double
            if s.exposure == .manual {
                stops = Double((s.iris ?? 10) - 10) * 0.5 + Double((s.shutter ?? 15) - 15) * 0.5 + Double((s.gain ?? 2) - 2) * 0.5
            } else {
                stops = Double((s.brightness ?? 5) - 5) * 0.2 + (s.backlight == true ? 0.5 : 0)
            }
            let e = pow(2, stops)
            return (r * e, e, b * e, Double(s.colorStrength ?? 8) / 8)
        }
    }

    /// The picture as this camera would show it.
    public func shown(_ image: CIImage) -> CIImage {
        let m = multipliers, soft = blur
        var out = image
        if abs(m.red - 1) + abs(m.green - 1) + abs(m.blue - 1) > 0.001 {
            out = out.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: m.red, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: m.green, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: m.blue, w: 0)])
        }
        if m.strength != 1 { out = out.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: m.strength]) }
        if soft > 0.02 { out = out.clampedToExtent().applyingGaussianBlur(sigma: soft * image.extent.width / 60).cropped(to: image.extent) }
        return out
    }

    // MARK: PictureControlling

    public static let options: PictureOptions = {
        var o = PictureOptions(whiteBalances: ViscaPicture.whiteBalances.map(\.0), exposures: ViscaPicture.exposures.map(\.0), canSetWhite: true)
        for v in PictureValue.allCases { o.scales[v] = ViscaPicture.scale(v, .marshall) }
        return o
    }()

    public func readPicture() async throws -> PictureState { PictureState(settings: current, options: Self.options) }
    public func change(_ change: PictureChange) async throws { set(change) }
    public func setWhiteNow() async throws { takeWhite() }
    public func readFocus() async throws -> FocusState { FocusState(isAuto: isAutoFocus) }
    public func focus(_ action: FocusAction) async throws { setFocus(action) }
}

extension VirtualPTZ: PictureControlling {
    public func readPicture() async throws -> PictureState { try await picture.readPicture() }
    public func change(_ change: PictureChange) async throws { picture.set(change) }
    public func setWhiteNow() async throws { picture.takeWhite() }
    public func readFocus() async throws -> FocusState { FocusState(isAuto: picture.isAutoFocus) }
    public func focus(_ action: FocusAction) async throws { picture.setFocus(action) }
}
