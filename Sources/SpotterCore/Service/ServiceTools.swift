import Foundation

public struct ShotReference: Codable, Hashable, Sendable {
    public let cameraID: UUID
    public let shotID: UUID

    public init(cameraID: UUID, shotID: UUID) {
        self.cameraID = cameraID
        self.shotID = shotID
    }
}

public struct MoveReference: Codable, Hashable, Sendable {
    public let cameraID: UUID
    public let moveID: UUID

    public init(cameraID: UUID, moveID: UUID) {
        self.cameraID = cameraID
        self.moveID = moveID
    }
}

public struct ServiceCue: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var title: String
    public var mode: ServiceMode?
    public var shot: ShotReference?
    /// A move to get ready: the camera waits at its start and plays it when taken live.
    public var move: MoveReference?
    public var planningItemID: String?
    public var presentation = ""
    public var presentationID: UUID?
    public var slide: Int?

    public init(title: String, mode: ServiceMode? = nil, planningItemID: String? = nil) {
        self.title = title
        self.mode = mode
        self.planningItemID = planningItemID
    }

    public mutating func link(_ slide: CueSources.ActiveSlide) {
        presentation = slide.presentation
        presentationID = slide.presentationID
        self.slide = slide.index
    }
}

public struct ServiceEvent: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var date = Date()
    public let message: String

    public init(_ message: String) { self.message = message }
}

public struct ServiceJournal: Sendable {
    public let url: URL

    public init(settingsURL: URL) {
        url = settingsURL.deletingPathExtension().appendingPathExtension("timeline.json")
    }

    public func load() -> [ServiceEvent] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([ServiceEvent].self, from: data)) ?? []
    }

    public func save(_ events: [ServiceEvent]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(events.suffix(400)).write(to: url, options: .atomic)
    }
}

/// The current cue, including manual skips, is scoped to the current service.
public struct CueProgress: Sendable {
    public private(set) var completed: Set<UUID> = []
    public private(set) var skipped: Set<UUID> = []
    public private(set) var lastRun: UUID?

    public init() {}
    public mutating func advance(_ id: UUID, skip: Bool = false) {
        completed.insert(id)
        if skip { skipped.insert(id) }
        else { lastRun = id }
    }

    public mutating func reset() { self = CueProgress() }

    public func next(in cues: [ServiceCue]) -> ServiceCue? {
        cues.first { !completed.contains($0.id) }
    }

    public func matches(_ cue: ServiceCue, presentation: String, slide: Int) -> Bool {
        matches(cue, active: CueSources.ActiveSlide(presentation: presentation, index: slide))
    }

    public func matches(_ cue: ServiceCue, active: CueSources.ActiveSlide) -> Bool {
        guard cue.slide == active.index else { return false }
        if let id = cue.presentationID { return id == active.presentationID }
        return !cue.presentation.isEmpty
            && cue.presentation.compare(active.presentation, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }
}

/// Reconnection and arming start from the current slide. Only later changes can run a cue.
public struct ProPresenterSlideChanges: Sendable {
    private var hasBaseline = false
    private var previous: CueSources.ActiveSlide?

    public init() {}

    public mutating func reset() {
        hasBaseline = false
        previous = nil
    }

    public mutating func observe(_ slide: CueSources.ActiveSlide?) -> (slide: Bool, presentation: Bool) {
        let old = previous
        let hadBaseline = hasBaseline
        previous = slide
        hasBaseline = true
        guard hadBaseline, let slide else { return (false, false) }
        if let newID = slide.presentationID, let oldID = old?.presentationID {
            let change = newID != oldID
            return (change || slide.index != old?.index, change)
        }
        let change = slide.presentation != old?.presentation
        return (change || slide.index != old?.index, change)
    }
}
