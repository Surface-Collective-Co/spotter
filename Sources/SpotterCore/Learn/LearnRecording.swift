import Foundation

/// One person spotted in the camera's picture while Spotter was watching.
public struct LearnPerson: Codable, Equatable, Sendable {
    /// Middle across the picture (0 = left, 1 = right).
    public var x: Double
    /// Vertical middle of the upper-body box (0 = top, 1 = bottom).
    public var y: Double
    /// Bottom edge of the upper-body box (waist/hips, used to place them on the stage).
    public var bottom: Double
    public var height: Double
    public var torso: Double?
    public var facing: Double?
    /// Speed across the picture in picture-widths per second.
    public var speed: Double?

    public init(x: Double, y: Double, bottom: Double, height: Double, torso: Double? = nil, facing: Double? = nil, speed: Double? = nil) {
        self.x = x; self.y = y; self.bottom = bottom; self.height = height
        self.torso = torso; self.facing = facing; self.speed = speed
    }
}

/// One reading of where a camera pointed while Spotter watched the operators.
public struct LearnSample: Codable, Equatable, Sendable {
    public var t: Double
    /// The camera's key (its id in Spotter, or its address in a recording made outside Spotter).
    public var camera: String
    public var pan: Int
    public var tilt: Int
    public var zoom: Int
    /// Whether it was on the screen; nil when nothing could tell (no tally, no program feed).
    public var onAir: Bool?
    public var mode: ServiceMode?
    /// Moved by a person, not by Spotter.
    public var byHand: Bool
    /// People spotted in the frame at this moment (nil for older logs or when nobody was seen).
    public var people: [LearnPerson]?

    public init(t: Double, camera: String, position: PTZPosition, onAir: Bool? = nil, mode: ServiceMode? = nil,
                byHand: Bool = true, people: [LearnPerson]? = nil) {
        self.t = t; self.camera = camera; pan = position.pan; tilt = position.tilt; zoom = position.zoom
        self.onAir = onAir; self.mode = mode; self.byHand = byHand
        self.people = (people?.isEmpty == true) ? nil : people
    }

    public var position: PTZPosition { PTZPosition(pan: pan, tilt: tilt, zoom: zoom) }
}

/// Something that happened: a cut to a camera, or the service moving to another moment.
public struct LearnEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case cut, mode, start, stop }
    public var t: Double
    public var kind: Kind
    public var camera: String?
    public var mode: ServiceMode?
    public init(t: Double, kind: Kind, camera: String? = nil, mode: ServiceMode? = nil) {
        self.t = t; self.kind = kind; self.camera = camera; self.mode = mode
    }
}

/// What the analysis needs to know about a camera, saved with the session so it can be read
/// again later even if the camera's settings change.
public struct LearnCamera: Codable, Equatable, Sendable {
    public var key: String
    public var name: String
    public var lens: LensCalibration?
    public var stageZone: StageZone?
    public var shots: [SavedShot]

    public init(key: String, name: String, lens: LensCalibration? = nil, stageZone: StageZone? = nil, shots: [SavedShot] = []) {
        self.key = key; self.name = name; self.lens = lens; self.stageZone = stageZone; self.shots = shots
    }

    public init(_ c: CameraConfig) {
        self.init(key: c.id.uuidString, name: c.name, lens: c.lens, stageZone: c.stageZone, shots: c.shots)
    }

    public var lensOrGuess: LensCalibration { lens ?? .marshallGuess }
}

/// One watched stretch: a whole service with the Learn switch on, or a stretch of quiet learning.
public struct LearnSessionInfo: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case service, quiet, recording }
    public var kind: Kind
    public var started: Date
    public var ended: Date?
    public var cameras: [LearnCamera]
    /// The worship hold time when the session started, to compare with what the operators did.
    public var worshipHoldSeconds: Int

    public init(kind: Kind, started: Date, ended: Date? = nil, cameras: [LearnCamera], worshipHoldSeconds: Int = 16) {
        self.kind = kind; self.started = started; self.ended = ended; self.cameras = cameras
        self.worshipHoldSeconds = worshipHoldSeconds
    }
}

/// Everything recorded in one session, ready to analyse.
public struct LearnRecording: Sendable {
    public var info: LearnSessionInfo
    public var samples: [LearnSample]
    public var events: [LearnEvent]
    /// Picture times per camera key.
    public var pictures: [String: [Double]]

    public init(info: LearnSessionInfo, samples: [LearnSample], events: [LearnEvent] = [], pictures: [String: [Double]] = [:]) {
        self.info = info; self.samples = samples; self.events = events; self.pictures = pictures
    }

    /// The service moment at time `t`, from mode events, or the samples' own moments.
    public func mode(at t: Double, camera: String? = nil) -> ServiceMode? {
        if let e = events.last(where: { $0.kind == .mode && $0.t <= t }) { return e.mode }
        let near = samples.last { $0.t <= t && (camera == nil || $0.camera == camera) && $0.mode != nil }
        return near?.mode
    }

    /// Whether anything told Spotter which camera was live.
    public var knowsOnAir: Bool { samples.contains { $0.onAir != nil } || events.contains { $0.kind == .cut } }
}

/// Where a session is kept on the Mac: `samples.jsonl`, `events.jsonl`, `session.json` and
/// `pictures/<camera>/<time>.jpg`. Never in the code: the congregation can be in the pictures.
public final class LearnLog: @unchecked Sendable {
    public let folder: URL
    private let lock = NSLock()
    private let encoder = JSONEncoder()

    public init(folder: URL) { self.folder = folder }

    /// `<settings folder>/Learn/<yyyy-MM-dd HHmm>` for a session starting at `date`.
    public static func folder(settingsURL: URL, date: Date) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmm"
        return root(settingsURL: settingsURL).appendingPathComponent(f.string(from: date), isDirectory: true)
    }

    public static func root(settingsURL: URL) -> URL {
        settingsURL.deletingLastPathComponent().appendingPathComponent("Learn", isDirectory: true)
    }

    /// Sessions on disk, newest first.
    public static func sessions(settingsURL: URL) -> [URL] {
        let root = root(settingsURL: settingsURL)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.sorted(by: >).map { root.appendingPathComponent($0, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("session.json").path) }
    }

    /// Keeps the newest `keep` sessions and deletes the rest.
    public static func prune(settingsURL: URL, keep: Int = 12) {
        for old in sessions(settingsURL: settingsURL).dropFirst(keep) { try? FileManager.default.removeItem(at: old) }
    }

    public func write(info: LearnSessionInfo) {
        lock.withLock {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? encoder.encode(info).write(to: folder.appendingPathComponent("session.json"), options: .atomic)
        }
    }

    public func add(_ sample: LearnSample) { append(sample, to: "samples.jsonl") }
    public func add(_ event: LearnEvent) { append(event, to: "events.jsonl") }

    public func addPicture(_ jpeg: Data, camera: String, at t: Double) {
        lock.withLock {
            let dir = folder.appendingPathComponent("pictures/\(camera)", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? jpeg.write(to: dir.appendingPathComponent(String(format: "%.2f.jpg", t)))
        }
    }

    public func picture(camera: String, at t: Double) -> Data? {
        try? Data(contentsOf: folder.appendingPathComponent("pictures/\(camera)").appendingPathComponent(String(format: "%.2f.jpg", t)))
    }

    private func append<T: Encodable>(_ value: T, to file: String) {
        lock.withLock {
            guard var data = try? encoder.encode(value) else { return }
            data.append(0x0A)
            let url = folder.appendingPathComponent(file)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    /// Reads the session back.
    public func read() -> LearnRecording? {
        lock.withLock {
            let d = JSONDecoder()
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("session.json")),
                  let info = try? d.decode(LearnSessionInfo.self, from: data) else { return nil }
            func lines<T: Decodable>(_ file: String, _ type: T.Type) -> [T] {
                guard let text = try? String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8) else { return [] }
                return text.split(separator: "\n").compactMap { try? d.decode(T.self, from: Data($0.utf8)) }
            }
            var pictures: [String: [Double]] = [:]
            let picDir = folder.appendingPathComponent("pictures", isDirectory: true)
            for cam in (try? FileManager.default.contentsOfDirectory(atPath: picDir.path)) ?? [] {
                let files = (try? FileManager.default.contentsOfDirectory(atPath: picDir.appendingPathComponent(cam).path)) ?? []
                pictures[cam] = files.compactMap { $0.hasSuffix(".jpg") ? Double($0.dropLast(4)) : nil }.sorted()
            }
            return LearnRecording(info: info, samples: lines("samples.jsonl", LearnSample.self).sorted { $0.t < $1.t },
                                  events: lines("events.jsonl", LearnEvent.self).sorted { $0.t < $1.t }, pictures: pictures)
        }
    }
}
