import Foundation

/// What the ATEM says about its main sound, as it goes out with the picture.
public struct SoundReport: Equatable, Sendable {
    /// Quieter than this is as good as silent: a mixer's own hiss sits below it.
    public static let silence = -50.0
    /// In decibels: 0 is as loud as it goes.
    public var level: Double
    /// When something was last heard, and when the ATEM last said anything about its sound
    /// (seconds since the Mac started).
    public var heardAt: Double?
    public var at: Double

    public init(level: Double, heardAt: Double?, at: Double) { self.level = level; self.heardAt = heardAt; self.at = at }

    /// Takes in the newest level, left or right, whichever is louder.
    mutating func hear(_ newLevel: Double, now: Double) {
        level = newLevel
        at = now
        if newLevel >= Self.silence { heardAt = now }
    }
}

/// Decides when to say there's no sound going out. Pure, so it can be tested on its own.
public struct SoundWatch: Sendable {
    public static let id = "the sound"

    public struct Facts: Sendable {
        /// nil when the ATEM isn't connected or doesn't tell its levels.
        public var sound: SoundReport?
        /// Live or recording, so people will hear the silence.
        public var goingOut: Bool
        public var mode: ServiceMode
        public var rehearsal: Bool
        /// Faded to black, which usually takes the sound along.
        public var isBlack: Bool
        public var seconds: Int
        public init(sound: SoundReport?, goingOut: Bool, mode: ServiceMode, rehearsal: Bool = false, isBlack: Bool = false, seconds: Int = 30) {
            self.sound = sound; self.goingOut = goingOut; self.mode = mode; self.rehearsal = rehearsal
            self.isBlack = isBlack; self.seconds = seconds
        }
    }

    /// Levels come many times a second. After this long without any, they say nothing about now.
    static let stale = 3.0

    private var watchingSince: Double?
    private var wasGoingOut = false
    private var mode: ServiceMode?
    /// Someone has seen it, so it stays away until there's sound again or the next part of the service.
    private var putAway = false
    private var isSilent = false

    public private(set) var warning: RecordingWarning?

    public init() {}

    public mutating func dismiss() { putAway = true; warning = nil }

    /// Takes in how things are now. Returns what to write in the timeline.
    public mutating func update(_ f: Facts, now: Double) -> [String] {
        if mode != f.mode || (f.goingOut && !wasGoingOut) { putAway = false }
        mode = f.mode
        wasGoingOut = f.goingOut
        // During a service that Spotter isn't recording or sending out, only a church whose sound goes
        // through the ATEM would miss it there: so something has to have been heard first.
        let inService = f.mode != .manual && !f.rehearsal && f.sound?.heardAt != nil
        guard let sound = f.sound, now - sound.at < Self.stale, !f.isBlack, f.goingOut || inService else {
            watchingSince = nil
            isSilent = false
            warning = nil
            return []
        }
        let since = watchingSince ?? now
        watchingSince = since
        guard now - max(since, sound.heardAt ?? since) >= Double(f.seconds) else {
            putAway = false
            warning = nil
            defer { isSilent = false }
            return isSilent ? ["There's sound again"] : []
        }
        let isNew = !isSilent
        isSilent = true
        warning = putAway ? nil : .init(level: f.goingOut ? .serious : .notice,
                                        text: "No sound is coming out of the ATEM. Check the sound desk, and the ATEM's own audio page.", about: Self.id)
        return isNew ? ["No sound from the ATEM for \(f.seconds) seconds"] : []
    }
}
