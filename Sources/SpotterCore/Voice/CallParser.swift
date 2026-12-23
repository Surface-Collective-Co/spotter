import Foundation

/// What the director asked for.
public enum DirectorCall: Equatable, Sendable {
    public enum Transition: String, Equatable, Sendable { case cut, mix }
    public enum Nudge: String, Equatable, Sendable, CaseIterable {
        case zoomIn, zoomOut, panLeft, panRight, tiltUp, tiltDown
        /// Finishes "Spotter will …".
        public var words: String {
            switch self {
            case .zoomIn: return "push in on"
            case .zoomOut: return "go wider on"
            case .panLeft: return "pan left on"
            case .panRight: return "pan right on"
            case .tiltUp: return "tilt up on"
            case .tiltDown: return "tilt down on"
            }
        }
    }

    /// Line this source up next.
    case ready(UUID, Transition?)
    /// Put this source live (nil: the one readied).
    case take(UUID?, Transition?)
    case nudge(UUID, Nudge)
    case shot(UUID, UUID)
    case move(UUID, UUID)
    /// Give the camera back to Spotter.
    case resume(UUID)
    case key(Int, on: Bool)
    case fadeToBlack
    /// A number no source has.
    case unknown(Int)
}

/// A switcher key the director can call by name ("lyrics in").
public struct VoiceKey: Equatable, Sendable {
    public var name: String
    public var number: Int
    public init(name: String, number: Int) { self.name = name; self.number = number }
}

/// Everything the director can name right now.
public struct CallVocabulary: Equatable, Sendable {
    public var sources: [VoiceSource]
    public var keys: [VoiceKey]
    public init(sources: [VoiceSource], keys: [VoiceKey] = []) { self.sources = sources; self.keys = keys }

    /// Words to help the recognizer: the call words and every name.
    public var hints: [String] {
        var words = ["ready", "standby", "take", "cut", "dissolve", "camera", "push in", "wider", "tighten",
                     "pan left", "pan right", "tilt up", "tilt down", "fade to black"]
        for s in sources {
            words += s.spokenNames
            words += s.shots.map(\.name) + s.moves.map(\.name)
            words.append("camera \(s.number)")
            words.append("take \(s.number)")
            words.append("ready \(s.number)")
        }
        words += keys.flatMap { ["\($0.name) in", "\($0.name) out"] }
        var seen = Set<String>()
        return words.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}

public enum CallParse: Equatable, Sendable {
    /// Not a call starting here.
    case none
    /// Could become one with more words.
    case incomplete
    /// A call, using this many words. `waitForQuiet`: more words could still change it
    /// ("take…" may be "take three"), so act only once the director has paused. `long`: a pause
    /// longer still, for a call that's only a guess at what was said ("cut to…" read as "cut two").
    case call(DirectorCall, words: Int, waitForQuiet: Bool, long: Bool = false)
}

/// Reads the director's words. Pure: words in, call out.
public enum CallParser {
    // MARK: Words

    static let hardNumbers: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
        "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20,
    ]
    /// Words a recognizer writes for a number, which are often just ordinary words.
    static let softNumbers: [String: Int] = ["won": 1, "to": 2, "too": 2, "tu": 2, "for": 4, "fore": 4, "ate": 8, "tree": 3]
    static let leadIns: Set<String> = ["okay", "ok", "alright", "and", "now", "then", "so", "um", "uh", "please", "and,"]
    static let cameraWords: Set<String> = ["camera", "cam", "cameras", "number"]
    static let fillers: Set<String> = ["a", "little", "bit", "touch", "slightly", "just", "nice", "and", "slowly"]

    /// Lower case, numbers as digits, no punctuation. "Take Two!" → ["take", "2"].
    public static func words(_ text: String) -> [String] {
        let cleaned = text.lowercased()
            .replacingOccurrences(of: "’", with: "")
            .replacingOccurrences(of: "'", with: "")
            .map { $0.isLetter || $0.isNumber ? $0 : " " }
        return String(cleaned).split(separator: " ").map { word in
            let w = String(word)
            if let n = hardNumbers[w] { return String(n) }
            return w
        }
    }

    // MARK: Parsing

    public static func parse(_ words: [String], from start: Int = 0, _ vocab: CallVocabulary) -> CallParse {
        var i = start
        var skipped = 0
        while i < words.count, leadIns.contains(words[i]), skipped < 3 { i += 1; skipped += 1 }
        guard i < words.count else { return .incomplete }
        let w = words[i]
        func done(_ call: DirectorCall, _ end: Int, _ wait: Bool) -> CallParse { .call(call, words: end - start, waitForQuiet: wait) }

        // Ready / standby.
        if w == "ready" || w == "standby" || (w == "stand" && word(words, i + 1) == "by") {
            var j = i + (w == "stand" ? 2 : 1)
            var transition: DirectorCall.Transition?
            if let t = word(words, j).flatMap(transitionWord) { transition = t; j += 1 }
            switch source(words, j, vocab) {
            case .none: return .none
            case .incomplete: return .incomplete
            case let .unknown(n, end, soft): return done(.unknown(n), end, soft)
            case let .found(s, end, wait): return done(.ready(s.id, transition), end, wait)
            }
        }

        // Fade / cut / go to black.
        if (w == "fade" || w == "cut" || w == "go") {
            let rest = Array(words.dropFirst(i + 1).prefix(2))
            if rest == ["to", "black"] { return done(.fadeToBlack, i + 3, false) }
            if w == "fade" {
                if rest.isEmpty || rest == ["to"] { return .incomplete }
                if rest.first == "out" || rest.first == "black" { return done(.fadeToBlack, i + 2, false) }
                return .none
            }
            if rest == ["to"] && w == "go" { return .incomplete }
        }

        // Take / go / cut / dissolve / mix.
        if let transition = takeWord(w) {
            var j = i + 1
            guard j < words.count else { return done(.take(nil, transition), j, true) }
            // "take it", but not "take it easy" or "take that back".
            if words[j] == "it" || words[j] == "that" || words[j] == "this" {
                guard j + 1 < words.count else { return done(.take(nil, transition), j + 1, true) }
                return startsCall(words, j + 1, vocab) ? done(.take(nil, transition), j + 1, false) : .none
            }
            // "dissolve to two", "go to pulpit": the "to" is only a "to" when more follows.
            if words[j] == "to" || words[j] == "on" {
                guard j + 1 < words.count else {
                    if words[j] == "on" { return .incomplete }
                    // "cut to" might still be "cut to three", or it may be what the recognizer made of "cut two".
                    return sourceWithNumber(2, vocab).map { .call(.take($0.id, transition), words: j + 1 - start, waitForQuiet: true, long: true) } ?? .incomplete
                }
                if isSourceStart(words, j + 1, vocab) { j += 1 }
            }
            switch source(words, j, vocab) {
            case .none: return .none
            case .incomplete: return .incomplete
            case let .unknown(n, end, soft): return done(.unknown(n), end, soft)
            case let .found(s, end, wait): return done(.take(s.id, transition), end, wait)
            }
        }

        // A key: "lyrics in", "lyrics out".
        for key in vocab.keys.sorted(by: { $0.name.count > $1.name.count }) {
            switch match(Self.words(key.name), words, i) {
            case .none: continue
            case .partial: return .incomplete
            case .full(let end):
                guard let next = word(words, end) else { return .incomplete }
                if ["in", "on", "up"].contains(next) { return done(.key(key.number, on: true), end + 1, false) }
                if ["out", "off", "down", "away"].contains(next) { return done(.key(key.number, on: false), end + 1, false) }
                return .none
            }
        }

        // A camera first, then what it should do: "two push in", "camera three go to pulpit".
        switch source(words, i, vocab) {
        case .none, .unknown: return .none
        case .incomplete: return .incomplete
        case let .found(s, end, _):
            switch cameraCall(s, words, end) {
            case .none: return .none
            case .incomplete: return .incomplete
            case let .call(call, used, wait, _): return done(call, used, wait)
            }
        }
    }

    /// Whether another call starts at `i` ("take it, ready three").
    static func startsCall(_ words: [String], _ i: Int, _ vocab: CallVocabulary) -> Bool {
        guard let w = word(words, i) else { return false }
        return ["ready", "standby", "stand", "take", "go", "cut", "dissolve", "mix", "fade"].contains(w)
    }

    private static func transitionWord(_ w: String) -> DirectorCall.Transition? {
        switch w {
        case "cut": return .cut
        case "dissolve", "mix": return .mix
        default: return nil
        }
    }

    /// The transition a take word asks for: .some(nil) for the usual one.
    private static func takeWord(_ w: String) -> DirectorCall.Transition?? {
        switch w {
        case "take", "go": return .some(nil)
        case "cut": return .some(.cut)
        case "dissolve", "mix": return .some(.mix)
        default: return nil
        }
    }

    private static func word(_ words: [String], _ i: Int) -> String? { i < words.count ? words[i] : nil }

    enum SourceMatch {
        case none, incomplete
        case unknown(Int, end: Int, soft: Bool)
        case found(VoiceSource, end: Int, wait: Bool)
    }

    private static func sourceWithNumber(_ n: Int, _ vocab: CallVocabulary) -> VoiceSource? {
        vocab.sources.first { $0.number == n }
    }

    private static func isSourceStart(_ words: [String], _ i: Int, _ vocab: CallVocabulary) -> Bool {
        guard let w = word(words, i) else { return false }
        if cameraWords.contains(w) || Int(w) != nil || softNumbers[w] != nil { return true }
        return vocab.sources.contains { s in s.spokenNames.contains { name in
            if case .none = match(Self.words(name), words, i) { return false }
            return true
        } }
    }

    /// A source named at `i`: "2", "camera two", "pulpit".
    static func source(_ words: [String], _ start: Int, _ vocab: CallVocabulary) -> SourceMatch {
        var i = start
        var saidCamera = false
        while let w = word(words, i), cameraWords.contains(w) { i += 1; saidCamera = true }
        guard let w = word(words, i) else { return .incomplete }
        // A soft number followed by a real one is just a word: "ready for two".
        if softNumbers[w] != nil, isSourceStart(words, i + 1, vocab), word(words, i + 1).map(cameraWords.contains) != true {
            return source(words, i + 1, vocab)
        }
        if let n = Int(w) {
            if let s = sourceWithNumber(n, vocab) { return .found(s, end: i + 1, wait: false) }
            return .unknown(n, end: i + 1, soft: false)
        }
        // Names, longest first, so "center wide" beats "center".
        var best: (VoiceSource, Int)?
        var couldGrow = false
        for s in vocab.sources {
            for name in s.spokenNames {
                switch match(Self.words(name), words, i) {
                case .none: break
                case .partial: couldGrow = true
                case .full(let end):
                    if end > (best?.1 ?? 0) { best = (s, end) }
                }
            }
        }
        if let best {
            // The words ran out on a name that's also the start of a longer one.
            return .found(best.0, end: best.1, wait: couldGrow && best.1 >= words.count)
        }
        if couldGrow { return .incomplete }
        if let n = softNumbers[w], saidCamera || i + 1 >= words.count {
            if let s = sourceWithNumber(n, vocab) { return .found(s, end: i + 1, wait: true) }
            return .unknown(n, end: i + 1, soft: true)
        }
        return .none
    }

    enum PhraseMatch: Equatable { case none, partial, full(end: Int) }

    /// Whether `phrase` is said at `i`; `.partial` when the words run out partway through it.
    static func match(_ phrase: [String], _ words: [String], _ i: Int) -> PhraseMatch {
        guard !phrase.isEmpty, i < words.count else { return .none }
        for (k, p) in phrase.enumerated() {
            guard i + k < words.count else { return .partial }
            if words[i + k] != p { return .none }
        }
        return .full(end: i + phrase.count)
    }

    static let nudges: [([String], DirectorCall.Nudge)] = [
        (["push", "in"], .zoomIn), (["push"], .zoomIn), (["tighten", "up"], .zoomIn), (["tighten"], .zoomIn),
        (["tighter"], .zoomIn), (["zoom", "in"], .zoomIn), (["closer"], .zoomIn), (["get", "tighter"], .zoomIn),
        (["go", "wider"], .zoomOut), (["wider"], .zoomOut), (["widen", "out"], .zoomOut), (["widen"], .zoomOut),
        (["pull", "out"], .zoomOut), (["pull", "back"], .zoomOut), (["zoom", "out"], .zoomOut),
        (["loosen", "up"], .zoomOut), (["loosen"], .zoomOut), (["looser"], .zoomOut), (["get", "wider"], .zoomOut),
        (["pan", "left"], .panLeft), (["pan", "right"], .panRight), (["tilt", "up"], .tiltUp), (["tilt", "down"], .tiltDown),
    ]
    static let resumes: [[String]] = [["follow"], ["back", "to", "spotter"], ["auto"], ["spotter", "drive"], ["let", "spotter", "drive"]]

    /// What a named camera should do. `end` in the call is where its words stop.
    /// `.incomplete` while the words stop partway through something it could become ("two pan…").
    private static func cameraCall(_ s: VoiceSource, _ words: [String], _ start: Int) -> CallParse {
        var i = start
        while let w = word(words, i), fillers.contains(w) || w == "go" && word(words, i + 1) == "to" { i += 1 }
        guard let w = word(words, i) else { return .incomplete }
        // "go to pulpit" (the "go" was skipped above), "to pulpit", "play slow push".
        if w == "to" || w == "play" {
            let playing = w == "play"
            let items = playing ? s.moves : s.shots
            guard i + 1 < words.count else { return items.isEmpty ? .none : .incomplete }
            var best: (VoiceSource.Named, Int)?
            var couldGrow = false
            for item in items {
                switch match(Self.words(item.name), words, i + 1) {
                case .none: break
                case .partial: couldGrow = true
                case .full(let end): if end > (best?.1 ?? 0) { best = (item, end) }
                }
            }
            if let best {
                let call: DirectorCall = playing ? .move(s.id, best.0.id) : .shot(s.id, best.0.id)
                return .call(call, words: best.1, waitForQuiet: couldGrow && best.1 >= words.count)
            }
            return couldGrow ? .incomplete : .none
        }
        var best: (DirectorCall.Nudge, Int)?
        var couldGrow = false
        for (phrase, nudge) in nudges {
            switch match(phrase, words, i) {
            case .none: break
            case .partial: couldGrow = true
            case .full(let end): if end > (best?.1 ?? 0) { best = (nudge, end) }
            }
        }
        for phrase in resumes {
            switch match(phrase, words, i) {
            case .none: break
            case .partial: couldGrow = true
            case .full(let end): return .call(.resume(s.id), words: end, waitForQuiet: false)
            }
        }
        // "push" alone could still become "push in"; either way it's the same nudge.
        if let best { return .call(.nudge(s.id, best.0), words: best.1, waitForQuiet: false) }
        // "go" at the end may still be "go wider" or "go to…".
        if couldGrow || (w == "go" && i + 1 >= words.count) { return .incomplete }
        return .none
    }
}
