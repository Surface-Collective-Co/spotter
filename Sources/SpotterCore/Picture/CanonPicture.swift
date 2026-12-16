import Foundation

/// Color, brightness and focus on a Canon, from the XC protocol document (BPE-7216-005). A Canon
/// lists the values it takes, so everything offered comes from the camera's own answer.
struct CanonPicture: Equatable, Sendable {
    let values: [String: String]

    static let items = "c.1.shooting,c.1.exp,c.1.ae.brightness,c.1.ae.photometry,c.1.me.diaphragm,c.1.me.shutter,"
        + "c.1.me.gain,c.1.wb,c.1.colormatrix.gain,c.1.focus"

    init(_ text: String) {
        var v: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let name = line[..<eq].trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            v[name] = line[line.index(after: eq)...].trimmingCharacters(in: CharacterSet(charactersIn: "= \r"))
        }
        values = v
    }

    private func text(_ name: String) -> String? { values["c.1." + name].flatMap { $0.isEmpty || $0 == "?" ? nil : $0 } }
    private func int(_ name: String) -> Int? { text(name).flatMap(Int.init) }
    func list(_ name: String) -> [String] { (text(name + ".list") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
    private func numbers(_ name: String) -> [Int] {
        let l = list(name).compactMap(Int.init)
        if l.count > 1 { return l.sorted() }
        guard let a = int(name + ".min"), let b = int(name + ".max"), a < b, b - a <= 2048 else { return [] }
        return Array(a...b)
    }

    static let whiteBalances: [(WhiteBalance, String)] = [(.auto, "auto"), (.indoor, "tungsten"), (.outdoor, "daylight"), (.setOnce, "wb_a"), (.manual, "manual")]
    static let exposures: [(ExposureMode, String)] = [(.auto, "auto"), (.irisFirst, "av"), (.shutterFirst, "tv"), (.manual, "manual")]

    static let names: [PictureValue: String] = [.colorStrength: "colormatrix.gain", .brightness: "ae.brightness", .iris: "me.diaphragm",
                                                .shutter: "me.shutter", .gain: "me.gain"]

    var state: PictureState? {
        var s = PictureSettings()
        var o = PictureOptions()
        if let w = text("wb") {
            s.whiteBalance = w == "wb_b" ? .setOnce : Self.whiteBalances.first { $0.1 == w }?.0 ?? .other
            let offered = list("wb")
            o.whiteBalances = Self.whiteBalances.filter { offered.contains($0.1) }.map(\.0)
            o.canSetWhite = list("wb.action").contains("one_shot_a")
        }
        if let parts = text("wb.value")?.split(separator: "-").compactMap({ Int($0) }), parts.count == 2 {
            s.red = parts[0]; s.blue = parts[1]
            o.scales[.red] = PictureScale(0...1023, step: 8)
            o.scales[.blue] = PictureScale(0...1023, step: 8)
        }
        if let e = text("exp") {
            s.exposure = Self.exposures.first { $0.1 == e }?.0 ?? .other
            let offered = list("exp")
            o.exposures = Self.exposures.filter { offered.contains($0.1) }.map(\.0)
        }
        for (v, name) in Self.names {
            let all = numbers(name)
            guard all.count > 1 else { continue }
            // "?" while the camera decides for itself; the middle is only a place to start from.
            s[v] = int(name) ?? (v == .brightness || v == .colorStrength ? nil : all[all.count / 2])
            switch v {
            case .iris: o.scales[v] = PictureScale(all.reversed(), labels: labels(all) { "F" + Self.trimmed(Double($0) / 100) })
            case .shutter: o.scales[v] = PictureScale(all.reversed(), labels: labels(all) { "1/\($0)" })
            case .gain: o.scales[v] = PictureScale(all, labels: labels(all) { "\($0 > 0 ? "+" : "")\(Self.trimmed(Double($0) / 10)) dB" })
            case .brightness: o.scales[v] = PictureScale(all, labels: labels(all) { "\($0 > 0 ? "+" : "")\(Self.trimmed(Double($0) / 4))" })
            default: o.scales[v] = PictureScale(all)
            }
        }
        if let p = text("ae.photometry") { s.backlight = p == "backlight" }
        o.canFocusOnce = list("focus.action").contains("one_shot")
        return s.isEmpty ? nil : PictureState(settings: s, options: o)
    }

    var focus: FocusState? { text("focus").map { FocusState(isAuto: $0 == "auto") } }

    private func labels(_ all: [Int], _ name: (Int) -> String) -> [Int: String] {
        Dictionary(all.map { ($0, name($0)) }, uniquingKeysWith: { a, _ in a })
    }

    private static func trimmed(_ v: Double) -> String { v == v.rounded() ? "\(Int(v))" : String(format: "%g", (v * 100).rounded() / 100) }

    /// The requests for a change, in order.
    func items(for change: PictureChange) -> [(String, String)]? {
        // "Full auto" ignores everything else, so it's left for "manual", with the brightness still
        // automatic so the picture doesn't jump.
        let awake: [(String, String)] = text("shooting") == "fullauto" ? [("c.1.shooting", "manual"), ("c.1.exp", "auto")] : []
        switch change {
        case .whiteBalance(let w):
            guard let word = Self.whiteBalances.first(where: { $0.0 == w })?.1 else { return nil }
            return awake + [("c.1.wb", word)]
        case .exposure(let e):
            guard let word = Self.exposures.first(where: { $0.0 == e })?.1 else { return nil }
            return awake + [("c.1.exp", word)]
        case .backlight(let on):
            return awake + [("c.1.ae.photometry", on ? "backlight" : "center")]
        case .value(.red, let n):
            guard let blue = state?.settings.blue else { return nil }
            return [("c.1.wb.value", "\(n)-\(blue)")]
        case .value(.blue, let n):
            guard let red = state?.settings.red else { return nil }
            return [("c.1.wb.value", "\(red)-\(n)")]
        case .value(let v, let n):
            guard let name = Self.names[v] else { return nil }
            // On some models each part of "manual" can still be automatic.
            var mode: [(String, String)] = []
            if v == .iris || v == .gain, text(name + ".mode") != nil { mode = [("c.1.\(name).mode", "manual")] }
            if v == .shutter, let m = text("me.shutter.mode"), m != "speed" { mode = [("c.1.me.shutter.mode", "speed")] }
            return mode + [("c.1.\(name)", "\(n)")]
        }
    }
}

extension CanonPTZ: PictureControlling {
    private func ask() async throws -> CanonPicture {
        CanonPicture(try await client.info(CanonPicture.items))
    }

    public func readPicture() async throws -> PictureState {
        guard let s = try await ask().state else { throw PictureError.noPictureSettings }
        return s
    }

    public func change(_ change: PictureChange) async throws {
        // Red and blue are sent as a pair, and some changes need a mode first, so look before changing.
        guard let items = try await ask().items(for: change) else { throw PictureError.notOffered("picture that way") }
        // One at a time: a camera may skip part of a request that changes several things at once.
        for item in items { try await client.control([item]) }
    }

    public func setWhiteNow() async throws {
        guard let items = try await ask().items(for: .whiteBalance(.setOnce)) else { throw PictureError.notOffered("white balance") }
        for item in items { try await client.control([item]) }
        try await client.control([("c.1.wb.action", "one_shot_a")])
    }

    public func readFocus() async throws -> FocusState {
        guard let f = try await ask().focus else { throw PictureError.noPictureSettings }
        return f
    }

    public func focus(_ action: FocusAction) async throws {
        switch action {
        case .auto: try await client.control([("c.1.focus", "auto")])
        case .manual: try await client.control([("c.1.focus", "manual")])
        case .once:
            try await client.control([("c.1.focus", "manual")])
            try await client.control([("c.1.focus.action", "one_shot")])
        case .nearer: try await client.control([("c.1.focus.action", "near")])
        case .farther: try await client.control([("c.1.focus.action", "far")])
        case .stop: try await client.control([("c.1.focus.action", "stop")])
        }
    }
}
