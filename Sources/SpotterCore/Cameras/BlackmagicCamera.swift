import Foundation

/// A Blackmagic studio, broadcast or cinema camera. Someone else points it: it has no motors to turn
/// with, so Spotter only looks after its picture, its focus, and its zoom when the lens has a motor.
public final class BlackmagicCamera: PTZControl, PictureControlling, @unchecked Sendable {
    public let client: BlackmagicClient

    private let lock = NSLock()
    private var problem: String?
    /// The zoom and the focus, while a button is held.
    private var walks: [String: Walk] = [:]
    private struct Walk {
        var speed = 0.0
        var task: Task<Void, Never>?
        /// Counts them, so one that's ending never ends the next.
        var number = 0
    }
    /// The f-number last asked for and where the lens came to rest, both as read. Lenses move in steps of their own.
    private var iris: (asked: Int, landed: Double)?
    /// What it can be set to, which takes several questions and rarely changes.
    private var known: (options: Known, at: Double)?

    /// What the camera says it can be set to.
    private struct Known {
        var irisEnds: ClosedRange<Double>?
        var irisTurns = true
        var gains: [Int] = []
        /// This one is set by ISO, not gain.
        var usesISO = false
        var shutterSpeeds: [Int] = []
        var shutterAngles: [Double] = []
        var kelvins = 2500...10_000
        var tints = -50...50
        var focuses = true
    }

    public init(client: BlackmagicClient) { self.client = client }

    public var lastError: String? { lock.withLock { problem } }
    private func note(_ error: Error?) { lock.withLock { problem = error?.localizedDescription } }
    private static var clock: Double { ProcessInfo.processInfo.systemUptime }

    // MARK: - Pointing: only the zoom

    public let profile = CameraProfile.marshallCV630
    public func drive(pan: Double, tilt: Double) async {}
    public func driveLevels(pan: Int, tilt: Int, zoom: Int) async {}
    /// Only the zoom: there's nothing to turn it with.
    public func move(to position: PTZPosition, speed: Double) async {
        await letGo(of: "/lens/zoom")
        do { try await client.put("/lens/zoom", ["normalised": Double(max(0, min(Visca.zoomMax, position.zoom))) / Double(Visca.zoomMax)]) } catch { note(error) }
    }
    public func stageX(pan: Int) -> Double { 0 }
    public func fieldOfViewFraction(zoom: Int) -> Double { 1 }
    public func currentPosition() async -> PTZPosition? { try? await readPosition() }

    /// It can't say where it points, only how far it's zoomed.
    public func readPosition() async throws -> PTZPosition {
        do {
            // Every model answers this one, so it also tells whether the camera is there.
            _ = try await client.get("/lens/iris")
            let zoom = try await client.ask("/lens/zoom")?["normalised"] as? Double ?? 0
            note(nil)
            return PTZPosition(pan: 0, tilt: 0, zoom: Int(max(0, min(1, zoom)) * Double(Visca.zoomMax)))
        } catch {
            note(error)
            throw error
        }
    }

    public func zoom(speed: Double) async {
        let v = abs(speed) < 0.02 ? 0 : max(-1, min(1, speed))
        walk("/lens/zoom", speed: v * 0.25)
    }

    public func stopAll() async {
        await letGo(of: "/lens/zoom")
        await letGo(of: "/lens/focus")
    }

    /// The camera takes places to zoom and focus to, not speeds, so it's walked there: in whole ranges a
    /// second, until the speed is 0 or it reaches the end.
    private func walk(_ path: String, speed: Double) {
        lock.withLock {
            var w = walks[path] ?? Walk()
            w.speed = speed
            if speed != 0, w.task == nil {
                w.number += 1
                let number = w.number
                w.task = Task { [weak self] in await self?.run(path, number) }
            }
            walks[path] = w
        }
    }

    /// Returns once nothing more will be sent.
    private func letGo(of path: String) async {
        let task = lock.withLock { () -> Task<Void, Never>? in
            walks[path]?.speed = 0
            return walks[path]?.task
        }
        await task?.value
    }

    private func run(_ path: String, _ number: Int) async {
        do {
            if var at = try await client.get(path)["normalised"] as? Double {
                var last = Self.clock
                while true {
                    let v = lock.withLock { () -> Double in
                        if walks[path]?.speed == 0 { walks[path]?.task = nil }
                        return walks[path]?.speed ?? 0
                    }
                    guard v != 0 else { return }
                    let now = Self.clock
                    at = max(0, min(1, at + v * min(0.3, max(0.05, now - last))))
                    last = now
                    try await client.put(path, ["normalised": at])
                    if at == (v > 0 ? 1 : 0) { break }
                    try await Task.sleep(for: .milliseconds(80))
                }
            }
        } catch { note(error) }
        // It reached the end, or the camera refused or went away.
        lock.withLock { if walks[path]?.number == number { walks[path]?.task = nil; walks[path]?.speed = 0 } }
    }

    // MARK: - Focus

    /// It only focuses by itself when asked, then stays there.
    public func readFocus() async throws -> FocusState { FocusState(isAuto: false) }

    public func focus(_ action: FocusAction) async throws {
        switch action {
        case .nearer, .farther: break
        default: await letGo(of: "/lens/focus")
        }
        switch action {
        case .auto: throw PictureError.notOffered("automatic focus")
        case .manual, .stop: break
        case .once: try await client.put("/lens/focus/doAutoFocus")
        case .nearer(let v): walk("/lens/focus", speed: -max(0.1, min(1, v)) * 0.3)
        case .farther(let v): walk("/lens/focus", speed: max(0.1, min(1, v)) * 0.3)
        }
    }

    // MARK: - Color and brightness

    private static let ownShutters = [24, 25, 30, 50, 60, 100, 120, 125, 250, 500, 1000, 2000]
    /// f-numbers a third of a stop apart.
    private static let stops = [1.0, 1.1, 1.2, 1.4, 1.6, 1.8, 2, 2.2, 2.5, 2.8, 3.2, 3.5, 4, 4.5, 5, 5.6, 6.3, 7.1, 8, 9, 10, 11, 13, 14, 16, 18, 20, 22]

    private func options() async throws -> Known {
        if let known = lock.withLock({ known }), Self.clock - known.at < 30 { return known.options }
        var k = Known()
        if let d = try await client.ask("/lens/iris/description") {
            if let can = d["controllable"] as? Bool { k.irisTurns = can }
            if let s = d["apertureStop"] as? [String: Any], let a = s["min"] as? Double, let b = s["max"] as? Double, a > 0, a < b { k.irisEnds = a...b }
        }
        if let can = try await client.ask("/lens/focus/description")?["controllable"] as? Bool { k.focuses = can }
        if try await client.ask("/video/gain")?["gain"] != nil {
            k.gains = (try await client.ask("/video/supportedGains")?["supportedGains"] as? [Int] ?? Array(stride(from: -12, through: 36, by: 2))).sorted()
        } else {
            k.usesISO = true
            k.gains = (try await client.ask("/video/supportedISOs")?["supportedISOs"] as? [Int] ?? [100, 200, 400, 800, 1250, 1600, 3200, 6400, 12_800, 25_600]).sorted()
        }
        let shutters = try await client.ask("/video/supportedShutters")
        k.shutterSpeeds = shutters?["shutterSpeeds"] as? [Int] ?? Self.ownShutters
        k.shutterAngles = shutters?["shutterAngles"] as? [Double] ?? []
        func range(_ d: Any?, _ usual: ClosedRange<Int>) -> ClosedRange<Int> {
            guard let d = d as? [String: Any], let a = d["min"] as? Int, let b = d["max"] as? Int, a < b else { return usual }
            return a...b
        }
        k.kelvins = range(try await client.ask("/video/whiteBalance/description")?["whiteBalance"], k.kelvins)
        k.tints = range(try await client.ask("/video/whiteBalanceTint/description")?["whiteBalanceTint"], k.tints)
        let found = k
        lock.withLock { known = (found, Self.clock) }
        return k
    }

    public func readPicture() async throws -> PictureState {
        let iris = try await client.get("/lens/iris")
        let can = try await options()
        var s = PictureSettings(whiteBalance: .manual, exposure: .manual)
        var o = PictureOptions(canSetWhite: true, canFocusOnce: can.focuses)
        o.canFocusByItself = false

        if let k = try await client.ask("/video/whiteBalance")?["whiteBalance"] as? Int {
            s.warmth = k
            let values = Array(stride(from: can.kelvins.lowerBound, through: can.kelvins.upperBound, by: 50))
            o.scales[.warmth] = PictureScale(Self.with(k, in: values), labels: Self.labels(values + [k]) { "\($0) K" }, step: 2)
        }
        if let t = try await client.ask("/video/whiteBalanceTint")?["whiteBalanceTint"] as? Int {
            s.tint = t
            o.scales[.tint] = PictureScale(can.tints)
        }
        // How strongly red and blue come through: 100 is untouched.
        if let g = try await client.ask("/colorCorrection/gain"), let r = g["red"] as? Double, let b = g["blue"] as? Double {
            s.red = Self.percent(r); s.blue = Self.percent(b)
            let scale = PictureScale(50...150)
            o.scales[.red] = scale; o.scales[.blue] = scale
        }
        if let v = try await client.ask("/colorCorrection/color")?["saturation"] as? Double {
            s.colorStrength = Self.percent(v)
            o.scales[.colorStrength] = PictureScale(0...200, step: 5)
        }

        if let ae = try await client.ask("/video/autoExposure"), let mode = ae["mode"] as? String {
            o.exposures = [.auto, .irisFirst, .shutterFirst, .manual]
            if mode == "Continuous" {
                switch ae["type"] as? String ?? "" {
                case "Iris": s.exposure = .shutterFirst
                case "Shutter": s.exposure = .irisFirst
                default: s.exposure = .auto
                }
            }
        }
        if let f = iris["apertureStop"] as? Double, f > 0 {
            // Say what was asked for while the lens is still where that took it. Otherwise a lens that
            // rounds to its own step looks like one that refused, and the next press asks the same again.
            let now = lock.withLock { () -> Int? in
                guard let last = self.iris, abs(last.landed - f) < f * 0.01 else { return nil }
                return last.asked
            } ?? Self.stop(near: f)
            s.iris = now
            var marks = Self.stops
            if let ends = can.irisEnds {
                marks = [ends.lowerBound] + marks.filter { $0 > ends.lowerBound * 1.03 && $0 < ends.upperBound * 0.97 } + [ends.upperBound]
            }
            // A bigger f-number is darker.
            let values = Set(marks.map { Self.hundredths($0) } + [now]).sorted { $0 > $1 }
            o.scales[.iris] = PictureScale(values, labels: Self.labels(values) { String(format: "f/%.1f", Double($0) / 100) })
            if !can.irisTurns { o.blocked[.iris] = "This lens's iris can only be turned by hand." }
        } else {
            o.blocked[.iris] = "The camera can't see this lens's iris. Turn it by hand."
        }
        if let shutter = try await client.ask("/video/shutter") {
            if let now = shutter["shutterSpeed"] as? Int, now > 0 {
                s.shutter = now
                // A bigger number is a shorter time, so darker.
                let values = Set(can.shutterSpeeds + [now]).sorted { $0 > $1 }
                lock.withLock { angles = nil }
                o.scales[.shutter] = PictureScale(values, labels: Self.labels(values) { "1/\($0)" })
            } else if let now = shutter["shutterAngle"] as? Double, now > 0 {
                // Some cameras count in degrees, some in hundredths of one.
                let inHundredths = (can.shutterAngles + [now]).max()! > 360
                func asked(_ v: Double) -> Int { Int((inHundredths ? v : v * 100).rounded()) }
                s.shutter = asked(now)
                let usual: [Double] = inHundredths ? [4500, 9000, 14_400, 17_280, 18_000, 27_000, 36_000] : [45, 90, 144, 172.8, 180, 270, 360]
                let values = Set(((can.shutterAngles.isEmpty ? usual : can.shutterAngles) + [now]).map(asked)).sorted()
                o.scales[.shutter] = PictureScale(values, labels: Self.labels(values) { String(format: "%g°", Double($0) / 100) })
                lock.withLock { angles = inHundredths ? 1 : 0.01 }
            }
        }
        if let now = try await client.ask(can.usesISO ? "/video/iso" : "/video/gain")?[can.usesISO ? "iso" : "gain"] as? Int {
            s.gain = now
            let values = Self.with(now, in: can.gains)
            o.scales[.gain] = PictureScale(values, labels: Self.labels(values) { can.usesISO ? "ISO \($0)" : "\($0 > 0 ? "+" : "")\($0) dB" })
        }
        return PictureState(settings: s, options: o)
    }

    /// What to multiply a shutter angle in hundredths by to get the camera's own number; nil when it uses speeds.
    private var angles: Double?

    public func change(_ change: PictureChange) async throws {
        switch change {
        case .whiteBalance(.manual): break
        case .whiteBalance: throw PictureError.notOffered("white balance mode")
        case .backlight: throw PictureError.notOffered("backlight")
        case .exposure(let e):
            switch e {
            case .manual: try await client.put("/video/autoExposure", ["mode": "Off"])
            case .auto: try await client.put("/video/autoExposure", ["mode": "Continuous", "type": "Iris,Shutter"])
            case .irisFirst: try await client.put("/video/autoExposure", ["mode": "Continuous", "type": "Shutter"])
            case .shutterFirst: try await client.put("/video/autoExposure", ["mode": "Continuous", "type": "Iris"])
            case .other: throw PictureError.notOffered("brightness mode")
            }
        case .value(let v, let n):
            switch v {
            case .warmth: try await client.put("/video/whiteBalance", ["whiteBalance": n])
            case .tint: try await client.put("/video/whiteBalanceTint", ["whiteBalanceTint": n])
            // The colors not named are left alone.
            case .red: try await client.put("/colorCorrection/gain", ["red": Double(n) / 100])
            case .blue: try await client.put("/colorCorrection/gain", ["blue": Double(n) / 100])
            case .colorStrength: try await client.put("/colorCorrection/color", ["saturation": Double(n) / 100])
            case .brightness: throw PictureError.notOffered("automatic brightness")
            // Of the three ways to set the iris in the manual, real cameras only act on this one.
            case .iris:
                try await client.put("/lens/iris", ["apertureStop": Double(n) / 100])
                // The lens takes a third of a second to get there, and reads as it was until then.
                try await Task.sleep(for: .milliseconds(400))
                let landed = try await client.get("/lens/iris")["apertureStop"] as? Double ?? 0
                let near = landed > 0 && max(landed * 100 / Double(n), Double(n) / (landed * 100)) < 1.2
                lock.withLock { iris = near ? (n, landed) : nil }
            case .shutter:
                if let angles = lock.withLock({ angles }) { try await client.put("/video/shutter", ["shutterAngle": Double(n) * angles]) }
                else { try await client.put("/video/shutter", ["shutterSpeed": n]) }
            case .gain:
                let iso = try await options().usesISO
                try await client.put(iso ? "/video/iso" : "/video/gain", [iso ? "iso" : "gain": n])
            }
        }
    }

    public func setWhiteNow() async throws {
        try await client.put("/video/whiteBalance/doAuto")
        // It answers before it has finished.
        try await Task.sleep(for: .seconds(1))
    }

    private static func percent(_ v: Double) -> Int { Int((v * 100).rounded()) }

    /// Hundredths of an f-number, on the nearest usual mark when it's as good as there: lenses land a hair off.
    private static func stop(near f: Double) -> Int {
        let mark = stops.min { abs($0 - f) < abs($1 - f) }!
        return hundredths(abs(mark - f) / f < 0.03 ? mark : f)
    }
    private static func hundredths(_ f: Double) -> Int { Int((f * 100).rounded()) }

    private static func with(_ v: Int, in values: [Int]) -> [Int] { values.contains(v) ? values : (values + [v]).sorted() }

    private static func labels(_ values: [Int], _ label: (Int) -> String) -> [Int: String] {
        Dictionary(values.map { ($0, label($0)) }, uniquingKeysWith: { a, _ in a })
    }
}
