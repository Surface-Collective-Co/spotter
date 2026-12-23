import Foundation

/// A tool's arguments, read forgivingly: Claude may send `true` or `"yes"`, `3` or `"3"`.
public struct ToolArgs {
    public let raw: [String: Any]
    public init(_ raw: [String: Any]) { self.raw = raw }

    public func has(_ key: String) -> Bool { raw[key] != nil && !(raw[key] is NSNull) }

    public func string(_ key: String) -> String? {
        if let s = raw[key] as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = raw[key] as? NSNumber, !Self.isBool(n) { return n.stringValue }
        return nil
    }

    public func number(_ key: String) -> Double? {
        if let n = raw[key] as? NSNumber, !Self.isBool(n) { return n.doubleValue }
        if let s = raw[key] as? String { return Double(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    public func int(_ key: String) -> Int? { number(key).map { Int($0.rounded()) } }

    public func bool(_ key: String) -> Bool? {
        if let b = raw[key] as? Bool { return b }
        if let n = raw[key] as? NSNumber { return n.intValue != 0 }
        switch string(key)?.lowercased() {
        case "true", "yes", "on", "1": return true
        case "false", "no", "off", "0": return false
        default: return nil
        }
    }

    public func object(_ key: String) -> ToolArgs? { (raw[key] as? [String: Any]).map(ToolArgs.init) }
    public func objects(_ key: String) -> [ToolArgs]? { (raw[key] as? [[String: Any]])?.map(ToolArgs.init) }

    /// "none", "off", 0 or an empty string: the person wants the setting cleared.
    public func isNone(_ key: String) -> Bool {
        if let n = number(key), n == 0 { return true }
        guard let s = string(key)?.lowercased() else { return false }
        return ["", "none", "off", "clear", "nothing"].contains(s)
    }

    private static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }
}

/// A change Claude asked for that can't be made, in words to pass on.
public struct EditProblem: Error, Equatable {
    public let text: String
    public init(_ text: String) { self.text = text }
}

/// The settings changes Claude can make, as plain functions so they can be tested without the
/// app. Each returns what changed, in plain words, and throws an `EditProblem` for anything it
/// can't do (nothing is changed then).
public enum ConnectorEdits {
    static func ranged(_ a: ToolArgs, _ key: String, _ range: ClosedRange<Int>, _ what: String) throws -> Int? {
        guard a.has(key) else { return nil }
        guard let v = a.int(key) else { throw EditProblem("\(what) must be a number.") }
        guard range.contains(v) else { throw EditProblem("\(what) must be \(range.lowerBound)–\(range.upperBound).") }
        return v
    }

    static func flag(_ a: ToolArgs, _ key: String) throws -> Bool? {
        guard a.has(key) else { return nil }
        guard let v = a.bool(key) else { throw EditProblem("\(key) must be true or false.") }
        return v
    }

    // MARK: Cameras

    /// What Claude calls each make of camera.
    static let makes: [(name: String, make: CameraMake)] = [
        ("marshall", .marshall), ("avipas_1000", .avipas), ("avipas_2000", .avipas2000), ("canon", .canon), ("blackmagic", .blackmagic),
    ]
    public static func makeName(_ make: CameraMake) -> String { makes.first { $0.make == make }?.name ?? make.rawValue }

    /// Changes to one camera. `otherNames` are the other cameras' names (names must differ).
    /// Shots are found by name; stage edges are percentages of the picture.
    public static func camera(_ c: inout CameraConfig, _ a: ToolArgs, otherNames: [String]) throws -> [String] {
        var n = c
        var said: [String] = []
        if let name = a.string("name") {
            guard !name.isEmpty else { throw EditProblem("A camera needs a name.") }
            guard !otherNames.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw EditProblem("Another camera is already called “\(name)”.")
            }
            n.name = name; said.append("name “\(name)”")
        }
        if let host = a.string("address") {
            guard c.kind == .network else { throw EditProblem("The practice camera has no address.") }
            n.host = host; said.append(host.isEmpty ? "no address" : "address \(host)")
        }
        // Before the port and style, which a make sets to its usual ones.
        if let name = a.string("camera_make") {
            guard c.kind == .network else { throw EditProblem("The practice camera has no make.") }
            guard let make = makes.first(where: { $0.name == name.lowercased() })?.make else {
                throw EditProblem("camera_make must be \(makes.map(\.name).joined(separator: ", ")).")
            }
            if make != n.make { n.use(make) }
            said.append("make: \(make.label)")
        }
        if let port = try ranged(a, "control_port", 1...65535, "control_port") { n.viscaPort = port; said.append("control port \(port)") }
        if let style = a.string("control_style") {
            switch style {
            case "normal", "sony_header": n.framing = .sonyHeader
            case "bare", "raw": n.framing = .raw
            default: throw EditProblem("control_style must be normal (Marshall / Sony) or bare.")
            }
            said.append(n.framing == .raw ? "bare control messages" : "normal control messages")
        }
        if let url = a.string("video_address") {
            n.streamURL = url; said.append(url.isEmpty ? "video address found automatically" : "video address \(url)")
        }
        if let user = a.string("video_username") { n.username = user; said.append("video username “\(user)”") }
        if a.has("switcher_input") {
            if a.isNone("switcher_input") { n.switcherInput = nil; said.append("no switcher input") }
            else if let i = try ranged(a, "switcher_input", 1...40, "switcher_input") { n.switcherInput = i; said.append("switcher input \(i)") }
        }
        if let s = try ranged(a, "fastest_pan_speed", 4...24, "fastest_pan_speed") { n.maxPanSpeed = s; said.append("fastest pan speed \(s)") }
        if let s = try ranged(a, "fastest_tilt_speed", 4...24, "fastest_tilt_speed") { n.maxTiltSpeed = s; said.append("fastest tilt speed \(s)") }
        if let up = try flag(a, "upside_down") {
            n.invertPan = up; n.invertTilt = up; said.append(up ? "mounted upside down" : "mounted the right way up")
        }
        if let v = try flag(a, "turn_pan_the_other_way") { n.invertPan = v; said.append(v ? "pan reversed" : "pan normal") }
        if let v = try flag(a, "turn_tilt_the_other_way") { n.invertTilt = v; said.append(v ? "tilt reversed" : "tilt normal") }
        if let v = try ranged(a, "fine_tune_headroom", -15...15, "fine_tune_headroom") {
            n.framingVerticalOffset = Double(v) / 100; said.append("headroom fine-tune \(v)")
        }
        if let v = try ranged(a, "fine_tune_tightness", -20...20, "fine_tune_tightness") {
            n.framingSizeOffset = Double(v) / 100; said.append("tightness fine-tune \(v)")
        }
        if a.has("shot_when_stage_empty") {
            if a.isNone("shot_when_stage_empty") {
                n.idleShotID = nil; said.append("stays put when nobody is on the stage")
            } else {
                let want = a.string("shot_when_stage_empty") ?? ""
                guard let s = c.shots.first(where: { $0.name.caseInsensitiveCompare(want) == .orderedSame }) else {
                    throw EditProblem("There's no shot called “\(want)” on \(c.name)."
                                      + (c.shots.isEmpty ? "" : " It has: \(c.shots.map(\.name).joined(separator: ", ")).")
                                      + " (Or say none.)")
                }
                n.idleShotID = s.id; said.append("goes to “\(s.name)” when nobody is on the stage")
            }
        }
        if a.has("stage_area") {
            if a.isNone("stage_area") {
                n.stageZone = nil; said.append("no stage area (anyone in the picture can be followed)")
            } else if let z = a.object("stage_area") {
                var zone = c.stageZone ?? StageZone()
                func edge(_ key: String) throws -> Double? {
                    try ranged(z, key, 0...100, "stage_area.\(key)").map { Double($0) / 100 }
                }
                if let v = try edge("left") { zone.minX = v }
                if let v = try edge("right") { zone.maxX = v }
                if let v = try edge("top") { zone.minY = v }
                if let v = try edge("front_edge") { zone.maxY = v }
                guard zone.maxX - zone.minX >= 0.1 else { throw EditProblem("The stage's right edge must be at least 10% right of its left edge.") }
                guard zone.maxY - zone.minY >= 0.2 else { throw EditProblem("The stage's front edge must be at least 20% below its top.") }
                // New edges are a new draft: an old pin no longer matches them.
                if zone != c.stageZone { zone.pinned = nil }
                n.stageZone = StageZone(minX: zone.minX, maxX: zone.maxX, minY: zone.minY, maxY: zone.maxY)
                n.stageZone?.pinned = zone.pinned
                said.append("stage area \(Int(zone.minX * 100))–\(Int(zone.maxX * 100))% across, front edge \(Int(zone.maxY * 100))% down"
                            + (zone.pinned == nil && c.stageZone?.pinned != nil ? " (pin it again to fix it to the room)" : ""))
            } else {
                throw EditProblem("stage_area must be {left, right, front_edge} in percent of the picture, or none.")
            }
        }
        if a.has("operating_bounds") {
            if a.isNone("operating_bounds") {
                n.operatingBounds = nil; said.append("cleared learned operating bounds")
            } else {
                throw EditProblem("operating_bounds can only be cleared with \"none\" (Spotter learns bounds by watching).")
            }
        }
        if a.has("learned_motion") {
            if a.isNone("learned_motion") {
                n.learnedMotion = nil; said.append("reset learned movement speeds")
            } else {
                throw EditProblem("learned_motion can only be cleared with \"none\" (Spotter learns speeds by watching).")
            }
        }
        c = n
        return said
    }

    // MARK: Switcher

    public static func switcher(_ s: inout SwitcherConfig, _ a: ToolArgs) throws -> [String] {
        var n = s
        var said: [String] = []
        if let v = a.string("switcher_make") {
            guard let make = SwitcherMake(rawValue: v.lowercased()) else { throw EditProblem("switcher_make must be ross or atem.") }
            n.use(make); said.append(make.title)
        }
        let make = n.make, keys = make.keys
        /// Some settings only mean something on a Ross.
        func rossOnly(_ o: ToolArgs, _ names: [String]) throws {
            if make == .atem, let name = names.first(where: { o.has($0) }) {
                throw EditProblem("\(name) is only for a Ross. An ATEM " + (name == "tally_port" ? "sends its tally by itself." : "uses lyrics_repair remember_now instead."))
            }
        }
        try rossOnly(a, ["tally_port"])
        if let v = try flag(a, "on") { n.enabled = v; said.append(v ? "switcher on" : "switcher off") }
        if let v = a.string("address") { n.host = v; said.append(v.isEmpty ? "no address" : "address \(v)") }
        if let v = try ranged(a, "control_port", 1...65535, "control_port") { n.port = v; said.append("control port \(v)") }
        if let v = try ranged(a, "tally_port", 1...65535, "tally_port") { n.tallyPort = v; said.append("tally port \(v)") }
        if let v = try ranged(a, "program_me", make.mixEffects, "program_me") { n.me = v; said.append("program ME \(v)") }
        if let v = try flag(a, "smooth_mix") { n.smoothTakes = v; said.append(v ? "smooth mix" : "straight cut") }
        if a.has("mix_seconds") {
            guard let secs = a.number("mix_seconds"), secs >= 0.2, secs <= 3 else { throw EditProblem("mix_seconds must be 0.2–3.") }
            n.transitionFrames = Int((secs * 30).rounded()); said.append("mix \(String(format: "%.1f", secs)) s")
        }
        if let v = try flag(a, "slower_mix_in_worship_and_prayer") {
            n.modeBasedTransitions = v; said.append(v ? "slower mix in worship and prayer" : "same mix all service")
        }
        if let v = try flag(a, "auto_switch_worship") { n.autoSwitchWorship = v; said.append(v ? "may switch by itself in worship" : "no automatic switching in worship") }
        if let v = try flag(a, "auto_switch_invitation") { n.autoSwitchInvitation = v; said.append(v ? "may switch by itself in the invitation" : "no automatic switching in the invitation") }
        if a.has("hold_cameras_while_input_live") {
            if a.isNone("hold_cameras_while_input_live") { n.holdCamerasOnInput = nil; said.append("cameras never hold for another input") }
            else if let v = try ranged(a, "hold_cameras_while_input_live", 1...40, "hold_cameras_while_input_live") {
                n.holdCamerasOnInput = v; said.append("cameras hold still while input \(v) is live")
            }
        }
        if a.has("lower_third_key") {
            if a.isNone("lower_third_key") { n.lowerThirdKey = nil; said.append("no lower-third button") }
            else if let v = try ranged(a, "lower_third_key", keys, "lower_third_key") { n.lowerThirdKey = v; said.append("lower thirds on \(make.keyName(v).lowercased())") }
        }
        if let list = a.objects("extra_buttons") {
            n.extraSources = try list.map { b in
                guard let name = b.string("name"), !name.isEmpty, let source = b.string("source"), !source.isEmpty else {
                    throw EditProblem("Each extra button needs a name and a source (like IN:4).")
                }
                guard make.understands(source) else {
                    throw EditProblem("An ATEM button's source is IN:4, MP:1 (media player), COL:1, SS:1 (super source), BLACK, BARS, MACRO:2 or AUX:1:IN:4, not “\(source)”.")
                }
                let id = s.extraSources.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.id ?? UUID()
                return SwitcherButtonConfig(id: id, name: name, source: source.uppercased())
            }
            said.append("extra buttons: " + (n.extraSources.isEmpty ? "none" : n.extraSources.map { "\($0.name) (\($0.source))" }.joined(separator: ", ")))
        }
        if let list = a.objects("key_buttons") {
            n.extraKeys = try list.map { b in
                guard let name = b.string("name"), !name.isEmpty, let key = b.int("key"), keys.contains(key) else {
                    throw EditProblem("Each key button needs a name and a key number 1–\(keys.upperBound).")
                }
                let id = s.extraKeys.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.id ?? UUID()
                return SwitcherKeyConfig(id: id, name: name, keyNumber: key)
            }
            said.append("key buttons: " + (n.extraKeys.isEmpty ? "none" : n.extraKeys.map { "\($0.name) (key \($0.keyNumber))" }.joined(separator: ", ")))
        }
        if a.has("lyrics_repair") {
            guard let o = a.object("lyrics_repair") else { throw EditProblem("lyrics_repair must be {on, key, blend, lyrics_input, recording_bank, recording_number, remember_now, forget}.") }
            var r = n.keyRepair
            try rossOnly(o, ["blend", "lyrics_input", "recording_bank", "recording_number"])
            if make == .ross, o.has("remember_now") || o.has("forget") { throw EditProblem("remember_now and forget are only for an ATEM. A Ross can't be asked how its key is set up.") }
            if let v = try flag(o, "on") { r.enabled = v; said.append(v ? "lyrics repair on" : "lyrics repair off") }
            if let v = try ranged(o, "key", keys, "key") { r.key = v; said.append("repairs \(make.keyName(v).lowercased())") }
            if o.bool("forget") == true { r.atemLook = nil; said.append("forgot how lyrics should look") }
            if let v = o.string("blend") {
                guard let b = KeyRepairConfig.Blend(rawValue: v.lowercased()) else {
                    throw EditProblem("blend must be " + KeyRepairConfig.Blend.allCases.map(\.rawValue).joined(separator: ", ") + ".")
                }
                r.blend = b; said.append("lyrics blend \(b.rawValue.replacingOccurrences(of: "_", with: " "))")
            }
            if o.has("lyrics_input") {
                if o.isNone("lyrics_input") { r.input = nil; said.append("lyrics input not set") }
                else if let v = try ranged(o, "lyrics_input", KeyRepairConfig.inputs, "lyrics_input") { r.input = v; said.append("lyrics come in on input \(v)") }
            }
            if let v = try ranged(o, "recording_bank", KeyRepairConfig.banks, "recording_bank") { r.controlBank = v; said.append("recording in bank \(v)") }
            if o.has("recording_number") {
                if o.isNone("recording_number") { r.controlNumber = nil; said.append("no recording on the switcher") }
                else if let v = try ranged(o, "recording_number", KeyRepairConfig.controls, "recording_number") { r.controlNumber = v; said.append("runs custom control \(v)") }
            }
            n.keyRepair = r
        }
        s = n
        return said
    }

    // MARK: Following slides

    public static let keywordModes: [(key: String, mode: ServiceMode)] = [
        ("worship", .worship), ("preaching", .preaching), ("announcements", .announcements),
        ("prayer", .prayer), ("invitation", .invitation),
    ]

    public static func cueSync(_ c: inout CueSyncConfig, _ a: ToolArgs, keys: ClosedRange<Int> = SwitcherMake.ross.keys) throws -> [String] {
        var n = c
        var said: [String] = []
        if let v = try flag(a, "change_moment_from_slides") { n.enabled = v; said.append(v ? "slides change the service moment" : "slides don't change the service moment") }
        if let words = a.object("moment_keywords") {
            for (key, mode) in keywordModes {
                guard let w = words.string(key) else { continue }
                switch mode {
                case .worship: n.worshipKeywords = w
                case .preaching: n.preachingKeywords = w
                case .announcements: n.announcementsKeywords = w
                case .prayer: n.prayerKeywords = w
                case .invitation: n.invitationKeywords = w
                case .manual: break
                }
                said.append("\(mode.title) words: \(w)")
            }
        }
        if a.has("worship_lyrics_key") {
            if a.isNone("worship_lyrics_key") { n.worshipKeyer = nil; said.append("no lyrics key in worship") }
            else if let v = try ranged(a, "worship_lyrics_key", keys, "worship_lyrics_key") { n.worshipKeyer = v; said.append("lyrics key \(v) on in worship") }
        }
        c = n
        return said
    }

    public static func programFeed(_ f: inout ProgramFeedConfig, _ a: ToolArgs) throws -> [String] {
        guard let o = a.object("program_feed") else { return [] }
        var n = f
        var said: [String] = []
        if let v = try flag(o, "on") { n.enabled = v; said.append(v ? "watching the program feed" : "not watching the program feed") }
        if let v = o.string("input") { n.input = v; said.append("program feed input “\(v)”") }
        if let v = o.string("format") { n.format = v; said.append(v.isEmpty ? "program feed format found automatically" : "program feed format \(v)") }
        f = n
        return said
    }

    // MARK: Recording

    public static func recording(_ c: inout RecordingConfig, _ a: ToolArgs) throws -> [String] {
        var n = c
        var said: [String] = []
        if a.has("hyperdecks") {
            guard let list = a.objects("hyperdecks") else { throw EditProblem("Send hyperdecks as a list (empty for none).") }
            var decks: [HyperDeckConfig] = []
            for item in list {
                guard let name = item.string("name"), !name.isEmpty else { throw EditProblem("Every HyperDeck needs a name.") }
                guard !decks.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { throw EditProblem("Two HyperDecks are both called “\(name)”.") }
                var deck = c.hyperDecks.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } ?? HyperDeckConfig(name: name, host: "")
                deck.name = name
                if let host = item.string("address") { deck.host = host }
                guard !deck.host.isEmpty else { throw EditProblem("“\(name)” needs its address.") }
                if let port = try ranged(item, "control_port", 1...65535, "control_port") { deck.port = port }
                decks.append(deck)
            }
            n.hyperDecks = decks
            said.append(decks.isEmpty ? "no HyperDecks" : "HyperDecks: " + decks.map { "\($0.name) at \($0.host)" }.joined(separator: ", "))
        }
        if let v = try flag(a, "record_on_atem") { n.atemRecords = v; said.append(v ? "the ATEM records too" : "the ATEM doesn't record") }
        if let v = a.string("web_presenter") { n.encoderHost = v; said.append(v.isEmpty ? "no Web Presenter or Streaming Encoder" : "Go live starts the Web Presenter or Streaming Encoder at \(v)") }
        if let v = try ranged(a, "web_presenter_port", 1...65535, "web_presenter_port") { n.encoderPort = v; said.append("its port is \(v)") }
        if let v = try flag(a, "stream_from_atem") { n.atemStreams = v; said.append(v ? "Go live button for the ATEM's stream" : "no Go live button") }
        if let v = try ranged(a, "warn_when_minutes_left", RecordingConfig.lowDiskRange, "warn_when_minutes_left") {
            n.lowDiskMinutes = v; said.append("warns under \(v) minutes of disk")
        }
        if let v = try flag(a, "warn_when_silent") { n.warnsWhenSilent = v; said.append(v ? "warns when there's no sound" : "doesn't warn about silence") }
        if let v = try ranged(a, "silent_seconds", RecordingConfig.silentRange, "silent_seconds") {
            n.silentSeconds = v; said.append("silence counts after \(v) seconds")
        }
        c = n
        return said
    }

    /// Listening to the director: on, listen only or off, and what the director calls each source.
    /// The sound input is chosen by name on the Mac's side, which knows what's plugged in.
    public static func voice(_ v: inout VoiceConfig, _ a: ToolArgs, sources: [VoiceSource]) throws -> [String] {
        var n = v
        var said: [String] = []
        if let m = a.string("mode") {
            let map: [String: VoiceMode] = ["off": .off, "listen_only": .listen, "follow_calls": .follow]
            guard let mode = map[m] else { throw EditProblem("mode must be off, listen_only or follow_calls.") }
            n.mode = mode
            said.append(mode == .off ? "not listening to the director" : mode == .listen ? "listening only, doing nothing" : "following the director's calls")
        }
        if a.has("calls") {
            guard let list = a.objects("calls") else { throw EditProblem("Send calls as a list.") }
            for item in list {
                guard let name = item.string("source"),
                      let s = sources.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                    throw EditProblem("Each call needs a source, one of: " + sources.map(\.name).joined(separator: ", ") + ".")
                }
                var call = n.call(for: s.id)
                if item.has("number") {
                    if item.isNone("number") || item.int("number") == 0 { call.number = nil }
                    else if let num = try ranged(item, "number", 1...99, "number") {
                        if let other = sources.first(where: { $0.id != s.id && n.call(for: $0.id).number == num }) {
                            throw EditProblem("\(other.name) is already number \(num).")
                        }
                        call.number = num
                    }
                }
                if let also = item.string("also_called") { call.name = also }
                n.setCall(call, for: s.id)
                said.append("\(s.name): " + [call.number.map { "number \($0)" } ?? "numbered by its place", call.name.isEmpty ? nil : "also “\(call.name)”"]
                    .compactMap { $0 }.joined(separator: ", "))
            }
        }
        v = n
        return said
    }

    public static func remoteControl(_ r: inout RemoteControlConfig, _ a: ToolArgs) throws -> [String] {
        var n = r
        var said: [String] = []
        if let v = try flag(a, "remote_control_on") { n.enabled = v; said.append(v ? "remote control on" : "remote control off") }
        if let v = try ranged(a, "remote_control_port", 1024...65535, "remote_control_port") { n.port = v; said.append("remote control port \(v)") }
        r = n
        return said
    }

    // MARK: Follow framing

    public static func followFraming(_ f: inout FollowFraming, _ a: ToolArgs) throws -> [String] {
        var said: [String] = []
        if let h = a.string("headroom") {
            guard let v = Headroom(rawValue: h) else { throw EditProblem("headroom must be less, normal or more.") }
            f.headroom = v; said.append(v.label.lowercased())
        }
        if let p = a.string("placement") {
            let map: [String: Placement] = ["automatic": .automatic, "centre": .centre, "center": .centre,
                                            "left_third": .leftThird, "right_third": .rightThird]
            guard let v = map[p] else { throw EditProblem("placement must be automatic, centre, left_third or right_third.") }
            f.placement = v; said.append(v.label.lowercased())
        }
        return said
    }
}
