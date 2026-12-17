import Foundation

/// How a camera decides what counts as white.
public enum WhiteBalance: String, Codable, CaseIterable, Sendable {
    case auto, tracking, indoor, outdoor, setOnce, manual, other

    public var title: String {
        switch self {
        case .auto: return "Automatic"
        case .tracking: return "Automatic (slow)"
        case .indoor: return "Indoor"
        case .outdoor: return "Outdoor"
        case .setOnce: return "Set from white"
        case .manual: return "By hand"
        case .other: return "Something else"
        }
    }

    /// Keeps adjusting itself, so two cameras that match now can drift apart.
    public var drifts: Bool { self == .auto || self == .tracking }
}

/// Who decides how bright the picture is.
public enum ExposureMode: String, Codable, CaseIterable, Sendable {
    case auto, irisFirst, shutterFirst, manual, other

    public var title: String {
        switch self {
        case .auto: return "Automatic"
        case .irisFirst: return "You set the iris"
        case .shutterFirst: return "You set the shutter"
        case .manual: return "By hand"
        case .other: return "Something else"
        }
    }

    public var drifts: Bool { self != .manual }
}

/// The picture settings that go up and down.
public enum PictureValue: String, Codable, CaseIterable, Sendable {
    case warmth, tint, red, blue, colorStrength, brightness, iris, shutter, gain

    public var title: String {
        switch self {
        case .warmth: return "Warmth"
        case .tint: return "Tint"
        case .red: return "Red"
        case .blue: return "Blue"
        case .colorStrength: return "Color strength"
        case .brightness: return "Brightness"
        case .iris: return "Iris"
        case .shutter: return "Shutter"
        case .gain: return "Gain"
        }
    }

    public var help: String {
        switch self {
        case .warmth: return "Set it to the color of the light. Higher makes the picture warmer, lower cooler."
        case .tint: return "Takes out a green or pink tint that some lights leave."
        case .red: return "More red makes the picture warmer."
        case .blue: return "More blue makes the picture cooler."
        case .colorStrength: return "How strong the colors are."
        case .brightness: return "Makes the automatic picture a little brighter or darker."
        case .iris: return "How wide the lens opens. Wider is brighter."
        case .shutter: return "How long each picture takes. Slower is brighter, but movement blurs."
        case .gain: return "Brightens electronically. More gain adds grain."
        }
    }
}

/// How a camera's picture is set. Numbers are the camera's own; nil means it has no such setting
/// (or didn't say).
public struct PictureSettings: Codable, Equatable, Hashable, Sendable {
    public var whiteBalance: WhiteBalance?
    public var exposure: ExposureMode?
    public var backlight: Bool?
    /// The color of the light, in kelvins.
    public var warmth: Int?
    public var tint: Int?
    public var red: Int?
    public var blue: Int?
    public var colorStrength: Int?
    public var brightness: Int?
    public var iris: Int?
    public var shutter: Int?
    public var gain: Int?

    public init(whiteBalance: WhiteBalance? = nil, exposure: ExposureMode? = nil, backlight: Bool? = nil) {
        self.whiteBalance = whiteBalance; self.exposure = exposure; self.backlight = backlight
    }

    public subscript(_ v: PictureValue) -> Int? {
        get {
            switch v {
            case .warmth: return warmth
            case .tint: return tint
            case .red: return red
            case .blue: return blue
            case .colorStrength: return colorStrength
            case .brightness: return brightness
            case .iris: return iris
            case .shutter: return shutter
            case .gain: return gain
            }
        }
        set {
            switch v {
            case .warmth: warmth = newValue
            case .tint: tint = newValue
            case .red: red = newValue
            case .blue: blue = newValue
            case .colorStrength: colorStrength = newValue
            case .brightness: brightness = newValue
            case .iris: iris = newValue
            case .shutter: shutter = newValue
            case .gain: gain = newValue
            }
        }
    }

    public var isEmpty: Bool { self == PictureSettings() }

    /// Whether the camera listens to this setting in the modes it's in. The others are decided by
    /// the camera itself, so changing them would do nothing.
    public func listens(to v: PictureValue) -> Bool {
        switch v {
        case .warmth, .tint, .red, .blue: return whiteBalance == .manual
        case .colorStrength: return true
        case .brightness: return exposure != .manual
        case .iris: return exposure == .manual || exposure == .irisFirst
        case .shutter: return exposure == .manual || exposure == .shutterFirst
        case .gain: return exposure == .manual
        }
    }

    public mutating func apply(_ change: PictureChange) {
        switch change {
        case .whiteBalance(let w): whiteBalance = w
        case .exposure(let e): exposure = e
        case .backlight(let b): backlight = b
        case .value(let v, let n): self[v] = n
        }
    }

    /// The steps that take a camera from `now` to these settings: modes first, then only the
    /// numbers the camera will listen to in those modes.
    public func steps(from now: PictureSettings, options: PictureOptions) -> [PictureChange] {
        var out: [PictureChange] = []
        var after = now
        if let w = whiteBalance, w != now.whiteBalance, options.whiteBalances.contains(w) { out.append(.whiteBalance(w)); after.whiteBalance = w }
        if let e = exposure, e != now.exposure, options.exposures.contains(e) { out.append(.exposure(e)); after.exposure = e }
        for v in PictureValue.allCases {
            guard let wanted = self[v], options.scale(v) != nil, options.blocked[v] == nil, after.listens(to: v) else { continue }
            // A mode that was just switched on may bring its own numbers with it, so send these again.
            let modeChanged = [.warmth, .tint, .red, .blue].contains(v) ? after.whiteBalance != now.whiteBalance
                : v == .colorStrength ? false : after.exposure != now.exposure
            if modeChanged || now[v] != wanted { out.append(.value(v, wanted)) }
        }
        if let b = backlight, now.backlight != nil, b != now.backlight, after.exposure == .auto { out.append(.backlight(b)) }
        return out
    }

    /// Every make counts in its own numbers, and only Blackmagic cameras have a warmth. The rest would mean
    /// something else entirely there, and the other way round.
    public func fits(_ make: CameraMake) -> Bool { (warmth != nil) == (make == .blackmagic) }

    /// Settings that ended up different from what was asked, in words.
    public func missed(in now: PictureSettings, options: PictureOptions) -> [String] {
        steps(from: now, options: options).map {
            switch $0 {
            case .whiteBalance: return "white balance"
            case .exposure: return "brightness mode"
            case .backlight: return "backlight"
            case .value(let v, _): return v.title.lowercased()
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case whiteBalance, exposure, backlight, warmth, tint, red, blue, colorStrength, brightness, iris, shutter, gain
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        whiteBalance = try? c.decodeIfPresent(WhiteBalance.self, forKey: .whiteBalance)
        exposure = try? c.decodeIfPresent(ExposureMode.self, forKey: .exposure)
        backlight = try? c.decodeIfPresent(Bool.self, forKey: .backlight)
        warmth = try? c.decodeIfPresent(Int.self, forKey: .warmth)
        tint = try? c.decodeIfPresent(Int.self, forKey: .tint)
        red = try? c.decodeIfPresent(Int.self, forKey: .red)
        blue = try? c.decodeIfPresent(Int.self, forKey: .blue)
        colorStrength = try? c.decodeIfPresent(Int.self, forKey: .colorStrength)
        brightness = try? c.decodeIfPresent(Int.self, forKey: .brightness)
        iris = try? c.decodeIfPresent(Int.self, forKey: .iris)
        shutter = try? c.decodeIfPresent(Int.self, forKey: .shutter)
        gain = try? c.decodeIfPresent(Int.self, forKey: .gain)
    }
}

/// One change to a camera's picture.
public enum PictureChange: Equatable, Sendable {
    case whiteBalance(WhiteBalance)
    case exposure(ExposureMode)
    case backlight(Bool)
    case value(PictureValue, Int)
}

/// The numbers a camera takes for one setting, always in order from less to more (darker to
/// brighter, paler to stronger), whichever way round the camera counts.
public struct PictureScale: Equatable, Sendable {
    public var values: [Int]
    public var labels: [Int: String]
    /// How many places one press of + or − moves.
    public var step: Int

    public init(_ values: [Int], labels: [Int: String] = [:], step: Int = 1) {
        self.values = values; self.labels = labels; self.step = max(1, step)
    }

    public init(_ range: ClosedRange<Int>, step: Int = 1) { self.init(Array(range), step: step) }

    /// The place on the scale closest to this number.
    public func index(of value: Int) -> Int {
        values.firstIndex(of: value)
            ?? values.indices.min { abs(values[$0] - value) < abs(values[$1] - value) } ?? 0
    }

    public func value(at index: Int) -> Int { values[max(0, min(values.count - 1, index))] }

    public func label(_ value: Int) -> String { labels[value] ?? "\(value)" }
}

/// What a camera lets people change.
public struct PictureOptions: Equatable, Sendable {
    public var whiteBalances: [WhiteBalance]
    public var exposures: [ExposureMode]
    public var scales: [PictureValue: PictureScale]
    /// Settings the camera has but won't change right now, and what to do about it.
    public var blocked: [PictureValue: String]
    /// It can take its white from whatever it's pointed at.
    public var canSetWhite: Bool
    public var canFocusOnce: Bool
    /// It can keep itself in focus.
    public var canFocusByItself = true

    public init(whiteBalances: [WhiteBalance] = [], exposures: [ExposureMode] = [], scales: [PictureValue: PictureScale] = [:],
                blocked: [PictureValue: String] = [:], canSetWhite: Bool = false, canFocusOnce: Bool = true) {
        self.whiteBalances = whiteBalances; self.exposures = exposures; self.scales = scales
        self.blocked = blocked; self.canSetWhite = canSetWhite; self.canFocusOnce = canFocusOnce
    }

    public func scale(_ v: PictureValue) -> PictureScale? {
        scales[v].flatMap { $0.values.count > 1 ? $0 : nil }
    }
}

public struct PictureState: Equatable, Sendable {
    public var settings: PictureSettings
    public var options: PictureOptions
    public init(settings: PictureSettings, options: PictureOptions) { self.settings = settings; self.options = options }

    public func canChange(_ v: PictureValue) -> Bool {
        settings[v] != nil && options.scale(v) != nil && options.blocked[v] == nil && settings.listens(to: v)
    }
}

public struct FocusState: Equatable, Sendable {
    /// The camera focuses by itself. false = it stays where someone put it.
    public var isAuto: Bool
    public init(isAuto: Bool) { self.isAuto = isAuto }
}

public enum FocusAction: Equatable, Sendable {
    case auto, manual
    /// Focus on what's in the picture now, then stay there.
    case once
    /// Turn the focus, 0...1 fast, until `.stop`.
    case nearer(Double), farther(Double)
    case stop
}

public enum PictureError: Error, Equatable, LocalizedError {
    case noPictureSettings
    case notOffered(String)

    public var errorDescription: String? {
        switch self {
        case .noPictureSettings: return "This camera didn't answer questions about its picture."
        case .notOffered(let what): return "This camera can't change its \(what) from here."
        }
    }
}

/// A camera whose color, brightness and focus can be changed. Nothing here moves the camera.
public protocol PictureControlling: AnyObject, Sendable {
    func readPicture() async throws -> PictureState
    func change(_ change: PictureChange) async throws
    /// Takes whatever the camera is pointed at as white, and keeps it.
    func setWhiteNow() async throws
    func readFocus() async throws -> FocusState
    func focus(_ action: FocusAction) async throws
}

public extension PictureControlling {
    /// Sets the camera up like `wanted` and says what it wouldn't take.
    func use(_ wanted: PictureSettings) async throws -> [String] {
        let now = try await readPicture()
        for step in wanted.steps(from: now.settings, options: now.options) { try await change(step) }
        let after = try await readPicture()
        // Changing a mode can open up a setting that wasn't offered before.
        for step in wanted.steps(from: after.settings, options: after.options) { try await change(step) }
        let end = try await readPicture()
        return wanted.missed(in: end.settings, options: end.options)
    }

    /// Puts the camera back exactly how it was, down to the numbers its old mode wasn't using.
    func putBack(_ was: PictureSettings) async throws {
        // Those numbers may only be listened to "by hand", so they go before the old mode.
        var numbers = was
        numbers.whiteBalance = try await readPicture().settings.whiteBalance
        _ = try await use(numbers)
        _ = try await use(was)
    }
}

/// A camera's color and brightness, saved by name ("Sunday morning").
public struct SavedLook: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var picture: PictureSettings

    public init(id: UUID = UUID(), name: String, picture: PictureSettings) {
        self.id = id; self.name = name; self.picture = picture
    }

    enum CodingKeys: String, CodingKey { case id, name, picture }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID(),
                  name: (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Look",
                  picture: (try? c.decodeIfPresent(PictureSettings.self, forKey: .picture)) ?? PictureSettings())
    }
}
