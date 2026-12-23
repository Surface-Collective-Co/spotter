import Foundation

/// A call heard, with the words it was heard as.
public struct HeardCall: Equatable, Sendable {
    public var call: DirectorCall
    public var words: String
    public init(call: DirectorCall, words: String) { self.call = call; self.words = words }
}

/// Follows one stretch of the recognizer's growing guess at what was said, and hands out each
/// call once, as soon as it's complete. Pure: the clock comes in from outside.
///
/// A call has to start a phrase (after a pause, or right after another call), so a camera
/// operator's "I'll take two of those" mid-sentence does nothing.
public struct CallListener: Sendable {
    /// A pause this long starts a new phrase.
    public static let phraseGap = 0.7
    /// How long the words must stay the same before a call is acted on.
    public static let settle = 0.25
    /// The same, for a call more words could still change ("take…" may be "take three").
    public static let quiet = 0.8
    /// For a call that's only a guess ("cut to…" read as "cut two"): it may yet be "cut to black".
    public static let longQuiet = 1.5

    private var words: [String] = []
    private var changedAt: Double = -.infinity
    /// Where the next call may start; everything before it is done with.
    private var next = 0
    /// Where phrases begin, after a pause.
    private var phraseStarts: Set<Int> = [0]
    private var final = false

    public init() {}

    /// The recognizer's newest guess for this stretch. Returns the calls now complete.
    public mutating func hear(_ text: String, isFinal: Bool = false, now: Double, _ vocab: CallVocabulary) -> [HeardCall] {
        let new = CallParser.words(text)
        if new != words {
            if new.count > words.count, now - changedAt >= Self.phraseGap, changedAt.isFinite {
                // Words already there were spoken before the pause; the new ones start a phrase.
                phraseStarts.insert(Self.commonPrefix(words, new))
            }
            words = new
            changedAt = now
            if next > words.count { next = words.count }
        }
        final = final || isFinal
        return take(now: now, vocab)
    }

    /// Time passing with nothing new heard: a call waiting for quiet may now be complete.
    public mutating func tick(now: Double, _ vocab: CallVocabulary) -> [HeardCall] { take(now: now, vocab) }

    private mutating func take(now: Double, _ vocab: CallVocabulary) -> [HeardCall] {
        var heard: [HeardCall] = []
        let still = now - changedAt
        while next < words.count {
            guard phraseStarts.contains(next) else {
                // Mid-phrase: skip to where the next phrase starts.
                guard let start = phraseStarts.filter({ $0 > next }).min(), start <= words.count else { next = words.count; break }
                next = start
                continue
            }
            switch CallParser.parse(words, from: next, vocab) {
            case .none:
                // Not a call: the rest of this phrase is chatter.
                next += 1
                while next < words.count, !phraseStarts.contains(next) { next += 1 }
            case .incomplete:
                if final || still >= Self.phraseGap * 3 {
                    next += 1
                    continue
                }
                return heard
            case let .call(call, used, waitForQuiet, long):
                let needed = long ? Self.longQuiet : waitForQuiet ? Self.quiet : Self.settle
                guard final || still >= needed else { return heard }
                heard.append(HeardCall(call: call, words: words[next..<(next + used)].joined(separator: " ")))
                next += used
                phraseStarts.insert(next)
            }
        }
        return heard
    }

    static func commonPrefix(_ a: [String], _ b: [String]) -> Int {
        var i = 0
        while i < a.count, i < b.count, a[i] == b[i] { i += 1 }
        return i
    }
}

/// What was readied, for a bare "take". Forgotten after 30 seconds.
public struct ReadiedSource: Equatable, Sendable {
    public static let lasts = 30.0
    public var id: UUID
    public var transition: DirectorCall.Transition?
    public var at: Double
    public init(id: UUID, transition: DirectorCall.Transition?, at: Double) { self.id = id; self.transition = transition; self.at = at }
    public func isFresh(now: Double) -> Bool { now - at <= Self.lasts }
}
