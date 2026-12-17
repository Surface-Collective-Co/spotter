import Foundation

/// Something about recording or streaming that a person should know.
public struct RecordingWarning: Equatable, Sendable, Identifiable {
    public enum Level: String, Sendable { case notice, serious }
    public var level: Level
    public var text: String
    /// The recorder (or stream) that stopped. It already happened, so a person can put it away.
    public var about: String?
    public var canDismiss: Bool { about != nil }
    public var id: String { text }
}

/// Decides when to warn about recording and the live stream. Never starts or stops anything.
/// Pure, so it can be tested on its own.
public struct RecordingWatch: Sendable {
    public struct Recorder: Equatable, Sendable {
        public var id: String
        public var name: String
        public var report: RecorderReport
        public init(id: String, name: String, report: RecorderReport) { self.id = id; self.name = name; self.report = report }
    }

    public struct Facts: Sendable {
        public var recorders: [Recorder]
        public var stream: StreamReport?
        public var mode: ServiceMode
        public var rehearsal: Bool
        public var lowDiskSeconds: Int
        public init(recorders: [Recorder], stream: StreamReport? = nil, mode: ServiceMode, rehearsal: Bool = false, lowDiskSeconds: Int = 1800) {
            self.recorders = recorders; self.stream = stream; self.mode = mode; self.rehearsal = rehearsal; self.lowDiskSeconds = lowDiskSeconds
        }
    }

    /// Time to press Record after choosing the first part of the service.
    static let timeToStart = 15.0
    /// How long Hands Off may last before asking whether the recording was forgotten.
    static let forgotten = 600.0
    static let veryLowDisk = 600
    /// After this in Hands Off, a recording someone ended at the recorder is old news.
    static let oldNews = 300.0
    static let timeToAnswer = 8.0
    static let timeToGoLive = 20.0

    private struct Memory: Sendable {
        var seen = false
        var recording = false
        var since: Double?
        var stopExpected = false
        /// Nobody asked for this stop, and nobody has put it away yet.
        var stoppedAt: Double?
        /// Someone stopped it, or has seen that it stopped, so it isn't missed until the next part of the service.
        var quiet = false
        var lostAt: Double?
        var wasLow = false
    }
    private var memories: [String: Memory] = [:]
    private var mode: ServiceMode?
    private var modeSince = 0.0
    private var serviceSince = 0.0

    private var wasLive = false
    private var streamEndExpected = false
    private var streamStoppedAt: Double?
    private var streamGaveUp = false
    static let streamID = "the live stream"
    private var connectingSince: Double?
    private var liveSince: Double?
    private var streamSeen = false
    private var streamWasSlow = false
    /// What's waiting to go out, in percent, before the internet counts as too slow.
    static let slowBuffer = 50, verySlowBuffer = 80

    public private(set) var warnings: [RecordingWarning] = []

    public init() {}

    /// Someone pressed Record, so every recorder is missed again if it isn't recording.
    public mutating func expectStart() {
        for id in memories.keys { memories[id]?.quiet = false }
    }

    /// Someone pressed Stop in Spotter, which is for every recorder.
    public mutating func expectStop() {
        for id in memories.keys {
            let wasRecording = memories[id]?.recording == true
            memories[id]?.stopExpected = wasRecording
            memories[id]?.stoppedAt = nil
            memories[id]?.quiet = true
        }
    }

    /// The stop didn't go through after all. One that wasn't recording anyway isn't missed.
    public mutating func stopFailed(_ id: String) {
        memories[id]?.stopExpected = false
        if memories[id]?.recording == true { memories[id]?.quiet = false }
    }

    /// It's another recorder from now on (a new address), so what the old one did doesn't count.
    public mutating func forget(_ id: String) { memories[id] = nil }

    /// Something else streams from now on.
    public mutating func forgetStream() {
        wasLive = false; streamStoppedAt = nil; connectingSince = nil; streamEndExpected = false; streamSeen = false; streamWasSlow = false
    }

    public mutating func expectStreamEnd() { streamEndExpected = true; streamStoppedAt = nil }
    public mutating func streamEndFailed() { streamEndExpected = false }

    /// A person has seen that this recorder, or the stream, stopped.
    public mutating func dismiss(_ about: String) {
        if about == Self.streamID { streamStoppedAt = nil; return }
        guard memories[about]?.stoppedAt != nil else { return }
        memories[about]?.stoppedAt = nil
        memories[about]?.quiet = true
    }

    /// When this recorder started, if Spotter saw it happen.
    public func since(_ id: String) -> Double? { memories[id].flatMap { $0.recording ? $0.since : nil } }
    public var streamingSince: Double? { wasLive ? liveSince : nil }

    /// Takes in how things are now. Returns what to write in the timeline.
    public mutating func update(_ f: Facts, now: Double) -> [String] {
        var events: [String] = []
        var out: [RecordingWarning] = []
        if mode != f.mode {
            if mode == nil || mode == .manual { serviceSince = now }
            if mode != nil, f.mode != .manual { expectStart() }
            mode = f.mode
            modeSince = now
        }
        let inService = f.mode != .manual && !f.rehearsal
        memories = memories.filter { id, _ in f.recorders.contains { $0.id == id } }

        var idle: [Recorder] = []
        for r in f.recorders {
            var m = memories[r.id] ?? Memory()
            defer { memories[r.id] = m }
            let report = r.report
            guard report.connected else {
                let lostAt = m.lostAt ?? now
                m.lostAt = lostAt
                // It may well still be recording: Spotter just can't see it.
                if now - lostAt >= Self.timeToAnswer, m.recording || inService {
                    out.append(.init(level: .serious, text: "Can't reach \(r.name), so Spotter can't tell whether it's recording."))
                }
                continue
            }
            m.lostAt = nil
            if report.isRecording {
                if !m.recording {
                    // Already going when Spotter first looked: no telling since when.
                    m.since = m.seen ? now : nil
                    m.stopExpected = false
                    m.quiet = false
                    events.append(m.seen ? "\(r.name) started recording" : "\(r.name) is recording")
                }
                m.stoppedAt = nil
            } else if m.recording {
                if !m.stopExpected { m.stoppedAt = now }
                events.append("\(r.name) stopped recording" + (m.stopExpected ? "" : ", and nobody pressed Stop in Spotter"))
                m.stopExpected = false
            }
            m.seen = true
            m.recording = report.isRecording
            // Old news, so it doesn't come back at the next service.
            if let at = m.stoppedAt, !inService, now - at >= Self.oldNews { m.stoppedAt = nil }

            if report.isRecording {
                let low = report.secondsLeft.map { $0 < f.lowDiskSeconds } ?? false
                if let left = report.secondsLeft, low {
                    out.append(.init(level: left < Self.veryLowDisk ? .serious : .notice,
                                     text: "\(r.name) has room for only \(RecordingWords.timeLeft(left)) more."))
                    if !m.wasLow { events.append("\(r.name) is running out of disk: \(RecordingWords.timeLeft(left)) left") }
                }
                m.wasLow = low
                if let fault = report.fault, fault != .diskFull || !low {
                    out.append(.init(level: fault == .droppingFrames ? .notice : .serious, text: "\(r.name) is recording, but it \(fault.words)."))
                }
            } else if m.stoppedAt != nil {
                out.append(.init(level: .serious, text: "\(r.name) stopped recording" + (report.fault.map { ": it \($0.words)." } ?? ", and nobody pressed Stop in Spotter."),
                                 about: r.id))
            } else {
                idle.append(r)
            }
        }

        let missed = idle.filter { memories[$0.id]?.quiet != true }
        if inService, now - serviceSince >= Self.timeToStart, !missed.isEmpty {
            if missed.count == f.recorders.count {
                let why = missed.compactMap { r in r.report.fault.map { "\(r.name) \($0.words)." } }
                out.append(.init(level: .serious, text: (["Nothing is recording."] + (why.isEmpty ? ["Press Record."] : why)).joined(separator: " ")))
            } else {
                for r in missed {
                    out.append(.init(level: .serious, text: "\(r.name) isn't recording" + (r.report.fault.map { ": it \($0.words)." } ?? ".")))
                }
            }
        }

        updateStream(f, inService: inService, now: now, &out, &events)

        if f.mode == .manual, now - modeSince >= Self.forgotten {
            let recording = f.recorders.contains { $0.report.connected && $0.report.isRecording }
            let live = f.stream?.phase == .live && f.stream?.connected == true
            if recording || live {
                let what = [live ? "live" : nil, recording ? "recording" : nil].compactMap { $0 }.joined(separator: " and ")
                let press = [live ? "End stream" : nil, recording ? "Stop" : nil].compactMap { $0 }.joined(separator: " and ")
                out.append(.init(level: .notice, text: "Still \(what). If the service is over, press \(press)."))
            }
        }
        // Most serious first, otherwise in the order they were found.
        warnings = out.filter { $0.level == .serious } + out.filter { $0.level == .notice }
        return events
    }

    private mutating func updateStream(_ f: Facts, inService: Bool, now: Double, _ out: inout [RecordingWarning], _ events: inout [String]) {
        guard let s = f.stream else {
            forgetStream()
            return
        }
        guard s.connected else {
            if wasLive { out.append(.init(level: .serious, text: "Lost contact with the \(s.device), so Spotter can't tell whether you're still live.")) }
            return
        }
        defer { streamSeen = true }
        let place = s.service.isEmpty ? "" : " on \(s.service)"
        switch s.phase {
        case .live:
            if !wasLive {
                liveSince = s.seconds.map { now - Double($0) } ?? (streamSeen ? now : nil)
                events.append("Live\(place)")
            } else if connectingSince != nil {
                events.append("The live stream is back")
            }
            wasLive = true
            streamStoppedAt = nil
            connectingSince = nil
            let buffer = s.bufferPercent ?? 0
            if buffer >= Self.slowBuffer {
                out.append(.init(level: buffer >= Self.verySlowBuffer ? .serious : .notice,
                                 text: "The internet is too slow for the live stream, so it may freeze for people watching."))
                if !streamWasSlow { events.append("The internet is too slow for the live stream") }
            }
            streamWasSlow = buffer >= Self.slowBuffer
        case .connecting:
            streamStoppedAt = nil
            if connectingSince == nil {
                connectingSince = now
                if wasLive { events.append("The live stream dropped") }
            }
            if wasLive {
                out.append(.init(level: .serious, text: "The live stream dropped. The \(s.device) is trying to reconnect."))
            } else if now - (connectingSince ?? now) >= Self.timeToGoLive {
                out.append(.init(level: .serious, text: "The \(s.device) still can't reach \(s.service.isEmpty ? "the streaming service" : s.service). Check its internet connection and stream key."))
            }
        case .off, .stopping:
            let wasTrying = connectingSince != nil
            connectingSince = nil
            if wasLive {
                events.append("The live stream ended" + (streamEndExpected ? "" : ", and nobody ended it in Spotter"))
                if !streamEndExpected { streamStoppedAt = now; streamGaveUp = false }
                wasLive = false
            } else if wasTrying, !streamEndExpected {
                events.append("The \(s.device) stopped trying to go live")
                streamStoppedAt = now
                streamGaveUp = true
            }
            if let at = streamStoppedAt, !inService, now - at >= Self.oldNews { streamStoppedAt = nil }
            if s.phase == .off { streamEndExpected = false }
            if streamStoppedAt != nil {
                out.append(.init(level: .serious, text: streamGaveUp ? "The \(s.device) stopped trying to go live, so you're not live. Check its internet connection and stream key."
                                                                     : "The live stream stopped, and nobody ended it in Spotter.", about: Self.streamID))
            }
        }
        if s.failed, s.phase != .live { out.append(.init(level: .serious, text: "The \(s.device) has a problem with its live stream. Check its stream settings.")) }
    }
}
