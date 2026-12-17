import Foundation

/// Color, brightness and focus over VISCA. The numbers come from Marshall's CV630-IP command set
/// and AViPAS' AV-2010 and AV-1562 manuals.
enum ViscaPicture {
    /// Settings by the byte that names them (the same one for setting and asking).
    enum Code: UInt8, CaseIterable {
        case backlight = 0x33, whiteBalance = 0x35, focusMode = 0x38, exposure = 0x39
        case compensationOn = 0x3E, red = 0x43, blue = 0x44, saturation = 0x49
        case shutter = 0x4A, iris = 0x4B, gain = 0x4C, compensation = 0x4E

        /// Modes and switches answer with one byte; numbers with four.
        var isMode: Bool {
            switch self {
            case .backlight, .whiteBalance, .focusMode, .exposure, .compensationOn: return true
            default: return false
            }
        }
    }

    static func ask(_ c: Code) -> [UInt8] { [Visca.header, 0x09, 0x04, c.rawValue, Visca.terminator] }
    static func set(mode c: Code, _ v: UInt8) -> [UInt8] { [Visca.header, 0x01, 0x04, c.rawValue, v, Visca.terminator] }
    static func set(number c: Code, _ v: Int) -> [UInt8] {
        let n = UInt8(clamping: v)
        return [Visca.header, 0x01, 0x04, c.rawValue, 0, 0, n >> 4, n & 0xF, Visca.terminator]
    }

    /// Marshall only: 0 = the standard picture, 1 = the "Custom" one, whose color can be changed.
    static let askImageMode: [UInt8] = [Visca.header, 0x09, 0x04, 0x3F, 0x04, Visca.terminator]
    static let takeWhite: [UInt8] = [Visca.header, 0x01, 0x04, 0x10, 0x05, Visca.terminator]
    static let focusOnce: [UInt8] = [Visca.header, 0x01, 0x04, 0x18, 0x01, Visca.terminator]

    static func focusDrive(_ a: FocusAction) -> [UInt8]? {
        func speed(_ v: Double) -> UInt8 { UInt8(max(0, min(7, (v * 7).rounded()))) }
        let b: UInt8
        switch a {
        case .farther(let v): b = 0x20 | speed(v)
        case .nearer(let v): b = 0x30 | speed(v)
        case .stop: b = 0x00
        default: return nil
        }
        return [Visca.header, 0x01, 0x04, 0x08, b, Visca.terminator]
    }

    static func number(_ d: [UInt8]) -> Int? {
        d.count >= 4 ? Int(Visca.fromNibbles(d.suffix(2))) : nil
    }

    static let whiteBalances: [(WhiteBalance, UInt8)] = [(.auto, 0), (.indoor, 1), (.outdoor, 2), (.setOnce, 3), (.tracking, 4), (.manual, 5)]
    static let exposures: [(ExposureMode, UInt8)] = [(.auto, 0x00), (.irisFirst, 0x0B), (.shutterFirst, 0x0A), (.manual, 0x03)]

    /// Nil for what VISCA cameras don't have.
    static func code(for v: PictureValue) -> Code? {
        switch v {
        case .warmth, .tint: return nil
        case .red: return .red
        case .blue: return .blue
        case .colorStrength: return .saturation
        case .brightness: return .compensation
        case .iris: return .iris
        case .shutter: return .shutter
        case .gain: return .gain
        }
    }

    // MARK: What each make offers

    private static func labelled(_ names: [String]) -> PictureScale {
        PictureScale(Array(names.indices), labels: Dictionary(uniqueKeysWithValues: names.enumerated().map { ($0.offset, $0.element) }))
    }

    private static func signed(_ range: ClosedRange<Int>) -> PictureScale {
        let middle = range.upperBound / 2
        return PictureScale(Array(range), labels: Dictionary(uniqueKeysWithValues: range.map { ($0, $0 > middle ? "+\($0 - middle)" : "\($0 - middle)") }))
    }

    static func scale(_ v: PictureValue, _ make: CameraMake) -> PictureScale {
        let avipas = make != .marshall
        switch v {
        case .warmth, .tint: return PictureScale([])  // these have red and blue instead
        case .red, .blue: return PictureScale(0...(avipas ? 255 : 128), step: avipas ? 2 : 1)
        case .colorStrength: return PictureScale(0...(avipas ? 14 : 15))
        case .brightness: return signed(0...(make == .avipas2000 ? 6 : 10))
        // Marshall counts from F18 up to F1.6; its 15 means closed.
        case .iris:
            return avipas ? PictureScale(0...13)
                : labelled(["F18", "F16", "F13", "F11", "F9", "F7.8", "F6.3", "F5.4", "F4.5", "F3.8", "F3.2", "F2.7", "F2.2", "F2", "F1.6"])
        case .shutter:
            // AViPAS doesn't publish its table; like Sony's, a higher number is taken as faster.
            if avipas { return PictureScale(Array((0...21).reversed())) }
            return labelled(["1/10000", "1/5000", "1/3000", "1/2500", "1/2000", "1/1500", "1/1000", "1/725", "1/500", "1/350", "1/250",
                             "1/180", "1/120", "1/100", "1/90", "1/60", "1/30", "1/15", "1/8", "1/4", "1/2", "1 second"])
        case .gain:
            return avipas ? PictureScale(0...14) : labelled((0...15).map { $0 == 0 ? "0 dB" : "+\($0 * 3) dB" })
        }
    }

    /// The middle of the brightness scale: no correction.
    static func noCompensation(_ make: CameraMake) -> Int { make == .avipas2000 ? 3 : 5 }

    static let customModeHint = "Set the image mode to Custom in the camera's own menu to change this."
}

/// Remembers which questions a camera doesn't answer, so it isn't asked over and over while
/// Spotter is also steering it.
final class ViscaPictureMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var misses: [UInt8: Int] = [:]

    func shouldAsk(_ c: ViscaPicture.Code) -> Bool { lock.withLock { misses[c.rawValue, default: 0] < 3 } }
    func answered(_ c: ViscaPicture.Code) { lock.withLock { misses[c.rawValue] = 0 } }
    func missed(_ c: ViscaPicture.Code) { lock.withLock { misses[c.rawValue, default: 0] += 1 } }
    func startOver() { lock.withLock { misses.removeAll() } }
}

extension ViscaPTZ: PictureControlling {
    /// nil when the camera has no such setting. Throws when it isn't answering at all.
    private func ask(_ c: ViscaPicture.Code, throwing: Bool = false) async throws -> [UInt8]? {
        guard pictureMemory.shouldAsk(c) else { return nil }
        do {
            guard case .inquiryData(let d) = try await client.send(ViscaPicture.ask(c), timeout: 0.25, tries: throwing ? 2 : 1) else { return nil }
            pictureMemory.answered(c)
            return d
        } catch {
            // Someone closed the page mid-question: that says nothing about the camera.
            if Task.isCancelled { throw CancellationError() }
            if throwing, (error as? ViscaClientError) == .timeout { throw error }
            pictureMemory.missed(c)
            return nil
        }
    }

    private func askNumber(_ c: ViscaPicture.Code) async throws -> Int? { try await ask(c).flatMap(ViscaPicture.number) }

    private func tell(_ m: [UInt8]) async throws { try await client.send(m) }

    public func readPicture() async throws -> PictureState {
        var s = PictureSettings()
        // The first question decides whether it's worth asking the rest.
        if let w = try await ask(.whiteBalance, throwing: true)?.first {
            s.whiteBalance = ViscaPicture.whiteBalances.first { $0.1 == w }?.0 ?? .other
        }
        if let e = try await ask(.exposure)?.first {
            s.exposure = ViscaPicture.exposures.first { $0.1 == e }?.0 ?? .other
        }
        s.red = try await askNumber(.red)
        s.blue = try await askNumber(.blue)
        s.iris = try await askNumber(.iris)
        s.shutter = try await askNumber(.shutter)
        s.gain = try await askNumber(.gain)
        s.colorStrength = try await askNumber(.saturation)
        if let on = try await ask(.compensationOn)?.first {
            s.brightness = on == 0x02 ? try await askNumber(.compensation) : ViscaPicture.noCompensation(make)
        }
        if let b = try await ask(.backlight)?.first { s.backlight = b == 0x02 }
        guard !s.isEmpty else { throw PictureError.noPictureSettings }

        var o = PictureOptions(canSetWhite: s.whiteBalance != nil)
        if s.whiteBalance != nil {
            // The AV-1000 models use other numbers for indoor and outdoor, which AViPAS doesn't list.
            o.whiteBalances = make == .avipas ? [.auto, .setOnce, .manual] : ViscaPicture.whiteBalances.map(\.0)
        }
        if s.exposure != nil { o.exposures = ViscaPicture.exposures.map(\.0) }
        for v in PictureValue.allCases where s[v] != nil { o.scales[v] = ViscaPicture.scale(v, make) }
        if make == .marshall, s.colorStrength != nil,
           case .inquiryData(let d)? = try? await client.send(ViscaPicture.askImageMode, timeout: 0.25, tries: 1), d == [0] {
            o.blocked[.colorStrength] = ViscaPicture.customModeHint
        }
        return PictureState(settings: s, options: o)
    }

    public func change(_ change: PictureChange) async throws {
        switch change {
        case .whiteBalance(let w):
            guard let code = ViscaPicture.whiteBalances.first(where: { $0.0 == w })?.1 else { throw PictureError.notOffered("white balance") }
            try await tell(ViscaPicture.set(mode: .whiteBalance, code))
        case .exposure(let e):
            guard let code = ViscaPicture.exposures.first(where: { $0.0 == e })?.1 else { throw PictureError.notOffered("brightness mode") }
            try await tell(ViscaPicture.set(mode: .exposure, code))
        case .backlight(let on):
            try await tell(ViscaPicture.set(mode: .backlight, on ? 0x02 : 0x03))
        case .value(let v, let n):
            guard let code = ViscaPicture.code(for: v) else { throw PictureError.notOffered(v.title.lowercased()) }
            let scale = ViscaPicture.scale(v, make)
            if v == .brightness { try await tell(ViscaPicture.set(mode: .compensationOn, 0x02)) }
            try await tell(ViscaPicture.set(number: code, scale.value(at: scale.index(of: n))))
        }
    }

    public func setWhiteNow() async throws {
        // The trigger only works in "one push" mode, where the camera then keeps what it found.
        try await tell(ViscaPicture.set(mode: .whiteBalance, 0x03))
        try await tell(ViscaPicture.takeWhite)
    }

    public func readFocus() async throws -> FocusState {
        guard case .inquiryData(let d) = try await client.send(ViscaPicture.ask(.focusMode), timeout: 0.25, tries: 2), let m = d.first else {
            throw PictureError.noPictureSettings
        }
        return FocusState(isAuto: m == 0x02)
    }

    public func focus(_ action: FocusAction) async throws {
        switch action {
        case .auto: try await tell(ViscaPicture.set(mode: .focusMode, 0x02))
        case .manual: try await tell(ViscaPicture.set(mode: .focusMode, 0x03))
        case .once where make == .avipas:
            // These have it as a focus mode of its own.
            try await tell(ViscaPicture.set(mode: .focusMode, 0x04))
        case .once:
            // Only works in manual focus, which is also what makes it stay put afterwards.
            try await tell(ViscaPicture.set(mode: .focusMode, 0x03))
            try await tell(ViscaPicture.focusOnce)
        case .nearer, .farther, .stop:
            if let m = ViscaPicture.focusDrive(action) { try await tell(m) }
        }
    }
}
