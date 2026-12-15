import CoreVideo
import Foundation

/// Watching the switcher's program output (the stream feed): which input to use, and whether to.
public struct ProgramFeedConfig: Codable, Hashable, Sendable {
    public var enabled: Bool = false
    /// The Mac video input's name, e.g. "DeckLink Quad (8)".
    public var input: String = ""
    /// The format to ask the input for, e.g. "1080i59.94". Empty means Spotter works it out.
    public var format: String = ""

    public init(enabled: Bool = false, input: String = "", format: String = "") {
        self.enabled = enabled; self.input = input; self.format = format
    }

    enum CodingKeys: String, CodingKey { case enabled, input, format }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        input = (try? c.decodeIfPresent(String.self, forKey: .input)) ?? ""
        format = (try? c.decodeIfPresent(String.self, forKey: .format)) ?? ""
    }
}

/// A tiny grey copy of a picture (64 × 36, brightness 0…1, row by row from the top left), enough
/// to tell which camera a picture came from.
public struct Thumb: Equatable, Sendable {
    public static let width = 64, height = 36
    public var luma: [Float]

    public init(luma: [Float]) {
        precondition(luma.count == Self.width * Self.height)
        self.luma = luma
    }

    public var mean: Double { Double(luma.reduce(0, +)) / Double(luma.count) }

    public var spread: Double {
        let m = mean
        return (luma.reduce(0.0) { $0 + (Double($1) - m) * (Double($1) - m) } / Double(luma.count)).squareRoot()
    }

    /// Average difference in brightness from another (0 = the same).
    public func difference(to other: Thumb) -> Double {
        zip(luma, other.luma).reduce(0.0) { $0 + Double(abs($1.0 - $1.1)) } / Double(luma.count)
    }
}

/// What the program feed shows.
public enum ProgramReading: Equatable, Sendable {
    /// One of Spotter's cameras.
    case camera(UUID)
    /// None of the cameras: slides, a video, graphics or another source.
    case other
    /// Too close to call (in the middle of a mix, or covered by graphics).
    case unsure
    case black
}

/// Works out which camera is on the program feed by comparing tiny pictures. Pure, so it's tested
/// without video.
///
/// The comparison is made in a 4 × 4 grid: each square's pattern of light and dark is compared,
/// ignoring brightness and contrast (the switcher's output and a camera's own stream are coloured
/// a little differently), and the middle score of the squares counts. Lyrics or a caption keyed
/// over the bottom of the picture cover only a few squares, so they don't hide the camera.
public struct ProgramMatcher: Sendable {
    /// A camera this similar to the program, and clearly more similar than any other, is on air.
    public var matchScore = 0.6
    public var margin = 0.12
    /// When no camera is even this similar, something else is on the screen.
    public var otherScore = 0.35
    /// Which square's score counts, from the worst (0) to the best (1). The 70% mark ignores
    /// squares covered by lyrics or a caption: tested on real 2026-12-13 church pictures with lyrics
    /// drawn over the bottom third, it named the right camera 573 times in 574 and never a wrong one.
    public var cellRank = 0.7
    /// Readings in a row needed before what's on air changes (at 4 a second, half a second).
    public var steadyReadings = 2
    /// The camera pictures to compare with: the last few seconds, because the program feed and
    /// the cameras' own streams arrive with different delays.
    public var memorySeconds = 4.0
    /// Unsure this long (graphics over everything, two cameras showing the same thing), Spotter
    /// stops saying a camera is on air.
    public var unsureSeconds = 3.0
    /// The program staying exactly the same this long, while the camera it showed keeps
    /// changing, means the feed has frozen.
    public var frozenSeconds = 10.0

    public private(set) var onAir: ProgramReading = .unsure
    public private(set) var lastReading: ProgramReading = .unsure
    public private(set) var scores: [UUID: Double] = [:]
    public private(set) var frozen = false

    private var history: [UUID: [(t: Double, thumb: Thumb)]] = [:]
    private var pending: (reading: ProgramReading, count: Int)?
    private var unsureSince: Double?
    private var lastProgram: Thumb?
    private var stillSince: Double?
    private var lastCamera: UUID?
    private var cameraAtStill: Thumb?

    public init() {}

    /// The camera on air, if it's one of Spotter's.
    public var cameraOnAir: UUID? {
        if case .camera(let id) = onAir { return id }
        return nil
    }

    /// A new picture from one of the cameras.
    public mutating func addCamera(_ id: UUID, _ thumb: Thumb, at t: Double) {
        var h = history[id, default: []]
        h.append((t, thumb))
        h.removeAll { t - $0.t > memorySeconds }
        history[id] = h
    }

    public mutating func forgetCamera(_ id: UUID) { history[id] = nil }

    /// A new picture from the program feed; returns what's on air (after steadying).
    @discardableResult
    public mutating func judge(program: Thumb, at t: Double) -> ProgramReading {
        let reading = read(program)
        lastReading = reading
        if case .camera(let id) = reading { lastCamera = id }
        updateFrozen(program, at: t)
        guard reading != .unsure else {
            let since = unsureSince ?? t
            unsureSince = since
            if t - since >= unsureSeconds { onAir = .unsure; pending = nil }
            return onAir
        }
        unsureSince = nil
        if reading == onAir {
            pending = nil
        } else if let p = pending, p.reading == reading {
            pending = (reading, p.count + 1)
        } else {
            pending = (reading, 1)
        }
        // Black is believed at once; the rest once seen a few times running.
        if let p = pending, p.count >= (reading == .black ? 1 : steadyReadings) {
            onAir = reading
            pending = nil
        }
        return onAir
    }

    mutating func read(_ program: Thumb) -> ProgramReading {
        // Black: dark and completely plain. A dim stage still has some detail, so it isn't black.
        if program.mean < 0.08 && program.spread < 0.01 { scores = [:]; return .black }
        scores = history.compactMapValues { h in h.map { Self.similarity(program, $0.thumb, rank: cellRank) }.max() }
        let ranked = scores.sorted { $0.value > $1.value }
        guard let best = ranked.first else { return .other }
        let second = ranked.count > 1 ? ranked[1].value : -1
        if best.value >= matchScore && best.value - second >= margin { return .camera(best.key) }
        if best.value < otherScore { return .other }
        return .unsure
    }

    mutating func updateFrozen(_ program: Thumb, at t: Double) {
        defer { lastProgram = program }
        guard let last = lastProgram, program.difference(to: last) < 0.002 else {
            stillSince = nil
            cameraAtStill = nil
            frozen = false
            return
        }
        if stillSince == nil {
            stillSince = t
            cameraAtStill = lastCamera.flatMap { history[$0]?.last?.thumb }
        }
        // A still picture is only frozen if the camera it showed has moved on since.
        guard let since = stillSince, t - since >= frozenSeconds, let before = cameraAtStill,
              let id = lastCamera, let now = history[id]?.last?.thumb else { return }
        frozen = now.difference(to: before) > 0.02
    }

    /// How alike two pictures are: 1 = the same, 0 = unrelated.
    public static func similarity(_ a: Thumb, _ b: Thumb, grid: Int = 4, rank: Double = 0.5) -> Double {
        let cw = Thumb.width / grid, ch = Thumb.height / grid
        var cells: [Double] = []
        for gy in 0..<grid {
            for gx in 0..<grid {
                var sa = 0.0, sb = 0.0, n = 0.0
                for y in gy * ch..<(gy + 1) * ch {
                    for x in gx * cw..<(gx + 1) * cw {
                        sa += Double(a.luma[y * Thumb.width + x]); sb += Double(b.luma[y * Thumb.width + x]); n += 1
                    }
                }
                let ma = sa / n, mb = sb / n
                var cov = 0.0, va = 0.0, vb = 0.0
                for y in gy * ch..<(gy + 1) * ch {
                    for x in gx * cw..<(gx + 1) * cw {
                        let da = Double(a.luma[y * Thumb.width + x]) - ma, db = Double(b.luma[y * Thumb.width + x]) - mb
                        cov += da * db; va += da * da; vb += db * db
                    }
                }
                let flat = 0.0004 * n   // a square with almost no detail
                if va < flat && vb < flat {
                    // Two plain squares say little (a dark slide and a dark stage are both
                    // plain), so they don't count.
                    continue
                } else if va < flat || vb < flat {
                    cells.append(0)
                } else {
                    cells.append(max(0, cov / (va * vb).squareRoot()))
                }
            }
        }
        // Almost nothing to compare: can't say.
        guard cells.count >= 3 else { return 0.5 }
        cells.sort()
        return cells[min(cells.count - 1, max(0, Int((Double(cells.count - 1) * rank).rounded())))]
    }
}

/// Runs the matcher away from the screen's thread: keeps the program feed's latest picture, and
/// a few times a second compares it with the cameras' latest pictures.
public final class ProgramWatcher: @unchecked Sendable {
    public struct Result: Sendable {
        public var onAir: ProgramReading
        public var frozen: Bool
        public var scores: [UUID: Double]
        /// The program picture's average brightness (0…1).
        public var brightness: Double
    }

    private let queue = DispatchQueue(label: "spotter.program-watch", qos: .userInitiated)
    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private var latestAt = 0.0
    private var matcher = ProgramMatcher()
    private var busy = false

    public init() {}

    /// From the feed's own queue, for every picture.
    public func setProgram(_ frame: CVPixelBuffer) {
        lock.withLock { latest = frame; latestAt = ProcessInfo.processInfo.systemUptime }
    }

    /// The feed's latest picture, if it's recent.
    public var programFrame: CVPixelBuffer? {
        lock.withLock { ProcessInfo.processInfo.systemUptime - latestAt < 2 ? latest : nil }
    }

    /// Compares the latest pictures; `done` is called on the main queue. Skipped while the last
    /// comparison is still running.
    public func tick(cameras: [UUID: CVPixelBuffer], done: @escaping @Sendable (Result) -> Void) {
        let program: CVPixelBuffer? = lock.withLock {
            guard !busy else { return nil }
            busy = true
            return ProcessInfo.processInfo.systemUptime - latestAt < 2 ? latest : nil
        }
        guard let program else {
            lock.withLock { busy = false }
            return
        }
        let box = FrameBox(program: program, cameras: cameras)
        queue.async { [weak self] in
            guard let self else { return }
            let t = ProcessInfo.processInfo.systemUptime
            for (id, frame) in box.cameras {
                if let th = Thumb(frame) { self.matcher.addCamera(id, th, at: t) }
            }
            let th = Thumb(box.program)
            if let th { self.matcher.judge(program: th, at: t) }
            let r = Result(onAir: self.matcher.onAir, frozen: self.matcher.frozen, scores: self.matcher.scores,
                           brightness: th?.mean ?? 0)
            self.lock.withLock { self.busy = false }
            DispatchQueue.main.async { done(r) }
        }
    }

    public func forgetCamera(_ id: UUID) { queue.async { [weak self] in self?.matcher.forgetCamera(id) } }

    private struct FrameBox: @unchecked Sendable {
        let program: CVPixelBuffer
        let cameras: [UUID: CVPixelBuffer]
    }
}

/// One line of the program log: what was on the screen, and where that camera was pointed.
public struct ProgramLogEntry: Codable, Equatable, Sendable {
    public var t: Double
    /// "camera", "other", "black" or "unsure".
    public var onAir: String
    public var camera: String?
    public var mode: String
    public var pan: Int?
    public var tilt: Int?
    public var zoom: Int?
    /// True when this line is a cut (what's on the screen changed), false for a reading while it stays.
    public var cut: Bool

    public init(t: Double, onAir: String, camera: String? = nil, mode: String, position: PTZPosition? = nil, cut: Bool) {
        self.t = t; self.onAir = onAir; self.camera = camera; self.mode = mode
        pan = position?.pan; tilt = position?.tilt; zoom = position?.zoom; self.cut = cut
    }
}

/// What was on the screen during services, one file a day, next to the settings file. Lets
/// Spotter learn when the operators cut and what the live camera did. No pictures.
public final class ProgramLog: @unchecked Sendable {
    public let folder: URL
    private let lock = NSLock()

    public init(settingsURL: URL) {
        folder = settingsURL.deletingLastPathComponent().appendingPathComponent("Program log", isDirectory: true)
    }

    public func file(for date: Date) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return folder.appendingPathComponent("\(f.string(from: date)).jsonl")
    }

    public func add(_ entry: ProgramLogEntry) {
        guard var line = try? JSONEncoder().encode(entry) else { return }
        line.append(0x0A)
        let url = file(for: Date(timeIntervalSince1970: entry.t))
        lock.withLock {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let h = try? FileHandle(forWritingTo: url) {
                defer { try? h.close() }
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: line)
            } else {
                try? line.write(to: url)
            }
        }
    }

    public func entries(on date: Date) -> [ProgramLogEntry] {
        guard let data = lock.withLock({ try? Data(contentsOf: file(for: date)) }) else { return [] }
        return data.split(separator: 0x0A).compactMap { try? JSONDecoder().decode(ProgramLogEntry.self, from: Data($0)) }
    }
}
