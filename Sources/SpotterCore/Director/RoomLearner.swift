import Foundation

/// One reading of where a camera was pointed, kept while Spotter learns the room.
public struct RoomSample: Codable, Hashable, Sendable {
    /// Seconds since 1970.
    public var t: Double
    public var pan: Int
    public var tilt: Int
    public var zoom: Int

    public init(t: Double, position: PTZPosition) {
        self.t = t; pan = position.pan; tilt = position.tilt; zoom = position.zoom
    }

    public var position: PTZPosition { PTZPosition(pan: pan, tilt: tilt, zoom: zoom) }
}

/// A place a camera kept coming back to and staying on, offered for the room map. Keeping it
/// saves it as a shot on that camera, tagged with what it shows.
public struct PlaceProposal: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    /// The camera's address. Imported places find their camera by it.
    public var cameraAddress: String
    /// The camera on this Mac, once found.
    public var cameraID: UUID?
    public var position: PTZPosition
    /// How long the camera stayed here, over all its visits.
    public var seconds: Double
    public var visits: Int
    public var name: String
    public var place: PlaceKind?
    /// Claude saw faces in the congregation in the picture.
    public var facesShow: Bool
    /// Claude has looked at the picture.
    public var named: Bool
    /// A small JPEG of what the camera showed here.
    public var picture: Data?
    /// Where it came from, shown instead of how long the camera stayed (e.g. "Found by the room survey").
    public var note: String?

    public init(id: UUID = UUID(), cameraAddress: String, cameraID: UUID? = nil, position: PTZPosition,
                seconds: Double, visits: Int, name: String, place: PlaceKind? = nil, facesShow: Bool = false,
                named: Bool = false, picture: Data? = nil, note: String? = nil) {
        self.id = id; self.cameraAddress = cameraAddress; self.cameraID = cameraID; self.position = position
        self.seconds = seconds; self.visits = visits; self.name = name; self.place = place
        self.facesShow = facesShow; self.named = named; self.picture = picture; self.note = note
    }

    enum CodingKeys: String, CodingKey {
        case id, cameraAddress, cameraID, position, seconds, visits, name, place, facesShow, named, picture, note
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        cameraAddress = (try? c.decodeIfPresent(String.self, forKey: .cameraAddress)) ?? ""
        cameraID = try? c.decodeIfPresent(UUID.self, forKey: .cameraID)
        position = try c.decode(PTZPosition.self, forKey: .position)
        seconds = (try? c.decodeIfPresent(Double.self, forKey: .seconds)) ?? 0
        visits = (try? c.decodeIfPresent(Int.self, forKey: .visits)) ?? 1
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Place"
        place = try? c.decodeIfPresent(PlaceKind.self, forKey: .place)
        facesShow = (try? c.decodeIfPresent(Bool.self, forKey: .facesShow)) ?? false
        named = (try? c.decodeIfPresent(Bool.self, forKey: .named)) ?? false
        picture = try? c.decodeIfPresent(Data.self, forKey: .picture)
        note = try? c.decodeIfPresent(String.self, forKey: .note)
    }

    /// Plain words for how long the camera stayed here.
    public var timeDescription: String {
        let minutes = Int((seconds / 60).rounded())
        let time = seconds < 60 ? "under a minute" : minutes == 1 ? "1 minute" : "\(minutes) minutes"
        return visits > 1 ? "\(time), \(visits) visits" : time
    }
}

/// Places saved to a file, to bring a room map from one Mac to another.
public struct PlacesFile: Codable, Sendable {
    public var version: Int
    /// Where the places came from, e.g. "Sunday service, 13 December 2026".
    public var source: String
    public var places: [PlaceProposal]

    public init(source: String, places: [PlaceProposal]) {
        version = 1; self.source = source; self.places = places
    }

    /// Fills in which camera on this Mac each place belongs to, by address. Places whose camera
    /// isn't here keep no camera, and can't be kept.
    public func matched(to cameras: [CameraConfig]) -> [PlaceProposal] {
        places.map { p in
            var p = p
            let address = p.cameraAddress.trimmingCharacters(in: .whitespaces)
            p.cameraID = cameras.first { !address.isEmpty && $0.host.trimmingCharacters(in: .whitespaces) == address }?.id
            return p
        }
    }
}

/// Finds the places each camera stopped and stayed on. Looks only at where the cameras were
/// pointed; it never moves one.
public enum RoomLearner {
    public struct Rules: Sendable {
        /// How far the camera may drift and still be "on the same place" (160 units a degree).
        public var panTilt = 320
        public var zoom = 600
        /// Stays shorter than this aren't places.
        public var minSeconds = 20.0
        /// Readings further apart than this break a stay (Spotter wasn't watching in between).
        public var maxGap = 10.0
        /// Stays this close together count as one place (the same subject, framed a little
        /// differently). Also how close a saved shot must be to count as already saved.
        public var samePlacePanTilt = 640
        public var samePlaceZoom = 1000
        /// Places offered per camera, longest first.
        public var limit = 8
        public init() {}
    }

    /// One stretch of time the camera stayed put.
    public struct Stay: Hashable, Sendable {
        public var start: Double
        public var end: Double
        public var position: PTZPosition
        public var seconds: Double { end - start }
        public var middle: Double { (start + end) / 2 }
    }

    /// A place, put together from one or more stays.
    public struct Place: Hashable, Sendable {
        public var position: PTZPosition
        public var seconds: Double
        public var visits: Int
        /// The longest stay here, for choosing its picture.
        public var longest: Stay
    }

    public static func close(_ a: PTZPosition, _ b: PTZPosition, rules: Rules = Rules()) -> Bool {
        abs(a.pan - b.pan) <= rules.panTilt && abs(a.tilt - b.tilt) <= rules.panTilt && abs(a.zoom - b.zoom) <= rules.zoom
    }

    /// Stretches where the camera stayed within `rules` of where the stretch began, for at least
    /// `minSeconds`.
    public static func stays(_ samples: [RoomSample], rules: Rules = Rules()) -> [Stay] {
        let sorted = samples.sorted { $0.t < $1.t }
        var out: [Stay] = []
        var run: [RoomSample] = []

        func finish() {
            guard let first = run.first, let last = run.last, last.t - first.t >= rules.minSeconds else { return }
            out.append(Stay(start: first.t, end: last.t, position: median(run.map(\.position))))
        }

        for s in sorted {
            if let first = run.first, let last = run.last,
               s.t - last.t <= rules.maxGap, close(first.position, s.position, rules: rules) {
                run.append(s)
            } else {
                finish()
                run = [s]
            }
        }
        finish()
        return out
    }

    /// Joins stays at the same spot into places, leaves out spots already saved as shots, and
    /// keeps the `limit` places the camera spent longest on.
    public static func places(from stays: [Stay], skipping saved: [PTZPosition] = [], rules: Rules = Rules()) -> [Place] {
        var same = rules
        same.panTilt = rules.samePlacePanTilt; same.zoom = rules.samePlaceZoom
        // A place takes the spot of its longest stay; a stay joins a place when it's near any
        // stay already in it.
        var places: [(place: Place, spots: [PTZPosition])] = []
        for stay in stays.sorted(by: { $0.seconds > $1.seconds }) {
            if let i = places.firstIndex(where: { $0.spots.contains { close($0, stay.position, rules: same) } }) {
                places[i].place.seconds += stay.seconds
                places[i].place.visits += 1
                places[i].spots.append(stay.position)
            } else {
                places.append((Place(position: stay.position, seconds: stay.seconds, visits: 1, longest: stay), [stay.position]))
            }
        }
        return places.map(\.place)
            .filter { p in !isSaved(p.position, among: saved, rules: rules) }
            .sorted { $0.seconds > $1.seconds }
            .prefix(rules.limit)
            .map { $0 }
    }

    /// Whether a shot close to this framing is already saved.
    public static func isSaved(_ position: PTZPosition, among saved: [PTZPosition], rules: Rules = Rules()) -> Bool {
        var same = rules
        same.panTilt = rules.samePlacePanTilt; same.zoom = rules.samePlaceZoom
        return saved.contains { close($0, position, rules: same) }
    }

    /// The picture taken during this stay closest to its middle, if any.
    public static func pictureTime(for stay: Stay, among times: [Double]) -> Double? {
        times.filter { $0 >= stay.start - 1 && $0 <= stay.end + 1 }
            .min { abs($0 - stay.middle) < abs($1 - stay.middle) }
    }

    /// Places for one camera, ready to review. Names are placeholders until someone (or Claude)
    /// says what they show.
    public static func proposals(samples: [RoomSample], pictureTimes: [Double], picture: (Double) -> Data?,
                                 camera: CameraConfig, rules: Rules = Rules()) -> [PlaceProposal] {
        let found = places(from: stays(samples, rules: rules), skipping: camera.shots.map(\.position), rules: rules)
        return found.enumerated().map { i, p in
            PlaceProposal(cameraAddress: camera.host, cameraID: camera.id, position: p.position, seconds: p.seconds,
                          visits: p.visits, name: "\(camera.name) place \(i + 1)",
                          picture: pictureTime(for: p.longest, among: pictureTimes).flatMap(picture))
        }
    }

    static func median(_ positions: [PTZPosition]) -> PTZPosition {
        func mid(_ v: [Int]) -> Int { let s = v.sorted(); return s[s.count / 2] }
        return PTZPosition(pan: mid(positions.map(\.pan)), tilt: mid(positions.map(\.tilt)), zoom: mid(positions.map(\.zoom)))
    }
}

/// Where the readings and pictures go while Spotter learns the room: one folder per camera,
/// next to the settings file (never in the code).
public final class RoomLog: @unchecked Sendable {
    public let folder: URL
    private let lock = NSLock()

    public init(folder: URL) { self.folder = folder }

    /// Beside the settings file, so test copies keep their own.
    public convenience init(settingsURL: URL) {
        self.init(folder: settingsURL.deletingLastPathComponent().appendingPathComponent("Room learning", isDirectory: true))
    }

    private func cameraFolder(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func positionsFile(_ id: UUID) -> URL { cameraFolder(id).appendingPathComponent("positions.jsonl") }
    private func picturesFolder(_ id: UUID) -> URL { cameraFolder(id).appendingPathComponent("pictures", isDirectory: true) }

    public func add(_ sample: RoomSample, camera: UUID) {
        guard var line = try? JSONEncoder().encode(sample) else { return }
        line.append(0x0A)
        lock.withLock {
            let url = positionsFile(camera)
            try? FileManager.default.createDirectory(at: cameraFolder(camera), withIntermediateDirectories: true)
            if let h = try? FileHandle(forWritingTo: url) {
                defer { try? h.close() }
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: line)
            } else {
                try? line.write(to: url)
            }
        }
    }

    public func addPicture(_ jpeg: Data, camera: UUID, at t: Double) {
        lock.withLock {
            let dir = picturesFolder(camera)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? jpeg.write(to: dir.appendingPathComponent("\(Int(t)).jpg"))
        }
    }

    public func samples(camera: UUID) -> [RoomSample] {
        guard let data = lock.withLock({ try? Data(contentsOf: positionsFile(camera)) }) else { return [] }
        let decoder = JSONDecoder()
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(RoomSample.self, from: Data($0)) }
    }

    public func pictureTimes(camera: UUID) -> [Double] {
        let names = lock.withLock { (try? FileManager.default.contentsOfDirectory(atPath: picturesFolder(camera).path)) ?? [] }
        return names.compactMap { $0.hasSuffix(".jpg") ? Double($0.dropLast(4)) : nil }.sorted()
    }

    public func picture(camera: UUID, at t: Double) -> Data? {
        lock.withLock { try? Data(contentsOf: picturesFolder(camera).appendingPathComponent("\(Int(t)).jpg")) }
    }

    /// Readings and pictures kept so far, over all cameras.
    public func counts() -> (readings: Int, pictures: Int) {
        let ids = lock.withLock { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }
            .compactMap(UUID.init(uuidString:))
        return ids.reduce((0, 0)) { sum, id in (sum.0 + samples(camera: id).count, sum.1 + pictureTimes(camera: id).count) }
    }

    public func clear() { lock.withLock { try? FileManager.default.removeItem(at: folder) } }

    public func proposals(for camera: CameraConfig, rules: RoomLearner.Rules = RoomLearner.Rules()) -> [PlaceProposal] {
        RoomLearner.proposals(samples: samples(camera: camera.id), pictureTimes: pictureTimes(camera: camera.id),
                              picture: { self.picture(camera: camera.id, at: $0) }, camera: camera, rules: rules)
    }
}
