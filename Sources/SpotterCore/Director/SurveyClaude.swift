import CoreGraphics
import Foundation

/// What the room survey asks Claude: what's in a wide picture, whether a framing is right, and
/// what role the person at a spot has.
public enum SurveyClaude {
    static var kinds: String { PlaceKind.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ",") }

    static let seatsRule = """
    The congregation is the people sitting or standing in the seats, facing the stage. People on \
    the stage (a speaker, singers, musicians, a choir) are never the congregation. seats: "none" if \
    no one in the seats is in the picture; "backs" if only the backs or tops of their heads show; \
    "faces" if you can see the faces of people in the seats.
    """

    // MARK: - Finding things in a wide picture

    public struct Found: Decodable, Equatable, Sendable {
        public var things: [Thing]
        public init(things: [Thing]) { self.things = things }
    }

    public struct Thing: Decodable, Equatable, Sendable {
        public var name: String
        public var kind: String
        /// Middle of the thing, as shares of the picture's width and height from the top left.
        public var x: Double
        public var y: Double
        /// Its size, as shares of the picture's width and height.
        public var width: Double
        public var height: Double
        public var seats: String

        public init(name: String, kind: String, x: Double, y: Double, width: Double, height: Double, seats: String = "none") {
            self.name = name; self.kind = kind; self.x = x; self.y = y; self.width = width; self.height = height; self.seats = seats
        }
    }

    public static let findSystem = """
    You look at one wide picture from a robotic camera in a church. Spotter, the app that runs the \
    cameras, is surveying the room to learn what there is to film, so it can point the camera \
    straight at each thing later.

    List only these, if you can see them. They are the shots camera operators use in a service:
    - the pulpit or lectern, or where someone stands to speak (kind speaker)
    - the whole stage (kind stageWide)
    - where singers stand: the centre mic where a worship leader would lead, the choir area, \
    or the band area as a whole (kind singers)
    - the seats, as one whole area (kind congregation)
    - a communion table or baptistery, if there is one (kind other)

    Leave out everything else: instruments on their own (an instrument in an empty room only shows \
    where it was left), microphone stands on their own away from where singers stand, screens, \
    walls, ceilings, lights, speakers, doors and empty chairs. A thing cut off at the edge of the \
    picture still counts. If people are on the stage, still list only the places above.

    For each: name in 1 to 4 plain words a volunteer would recognise ("Pulpit", "Whole stage", \
    "Centre mic", "Choir", "Band", "Seats", "Communion table"); kind as above; x and y = the \
    middle of the thing as shares of the picture's width and height from the top left (0 to 1); \
    width and height = its size as shares of the picture; seats as below, for the area around \
    that thing.

    \(seatsRule)

    If there is nothing worth filming, give an empty list.
    """

    public static var findSchema: String {
        """
        {"type":"object","additionalProperties":false,"properties":{"things":{"type":"array","items":\
        {"type":"object","additionalProperties":false,"properties":{"name":{"type":"string"},\
        "kind":{"type":"string","enum":[\(kinds)]},"x":{"type":"number"},"y":{"type":"number"},\
        "width":{"type":"number"},"height":{"type":"number"},\
        "seats":{"type":"string","enum":["none","backs","faces"]}},\
        "required":["name","kind","x","y","width","height","seats"]}}},"required":["things"]}
        """
    }

    /// Finding things uses Sonnet: in testing on a real church stage Haiku missed the singers and a
    /// guitarist and mistook the backs of heads for faces; Sonnet got them all, for about a cent
    /// a picture.
    public static let findModel = ClaudeClient.sonnet

    public static func find(_ picture: Data, client: ClaudeClient) async throws -> (Found, ClaudeUsage) {
        try await client.ask(Found.self, system: findSystem, parts: [.text("The wide picture:"), .jpeg(picture)],
                             schema: findSchema, maxTokens: 4000)
    }

    /// Claude's finds in one picture, placed in the room.
    public static func things(_ found: Found, at p: PTZPosition, lens: LensCalibration) -> [FoundThing] {
        found.things.compactMap { t in
            guard (0...1).contains(t.x), (0...1).contains(t.y) else { return nil }
            let name = t.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            let c = RoomSurvey.position(of: CGPoint(x: t.x, y: t.y), at: p, lens: lens)
            let faces = t.seats == "faces"
            return FoundThing(name: String(name.prefix(40)), kind: faces ? .congregation : (PlaceKind(rawValue: t.kind) ?? .other),
                              pan: c.pan, tilt: c.tilt,
                              width: max(0, min(1, t.width)) * lens.panUnitsAcross(zoom: p.zoom),
                              height: max(0, min(1, t.height)) * lens.tiltUnitsDown(zoom: p.zoom),
                              facesShow: faces, offCentre: hypot(t.x - 0.5, t.y - 0.5))
        }
    }

    // MARK: - Checking a framing

    public static let checkSystem = """
    You check one framing from a robotic camera in a church, for a shot the camera will use during \
    services. You are told what the shot should show and how tight it should be:
    - close: the thing fills most of the picture. For a pulpit or a mic stand, frame the head and \
    shoulders of a person who would stand there, so leave room above it for them.
    - medium: the thing with some room around it. For a pulpit or mic stand, a person there from \
    the waist up.
    - wide: the thing with plenty of the room around it.

    verdict: "good" if a camera operator would use it as it is; "adjust" if it needs moving; \
    "missing" if the thing isn't in the picture at all. For "adjust": right = how far to move the \
    middle of the picture, as a share of its width (positive = to the right, -0.5 to 0.5); down = \
    the same for height (positive = down); zoom = "in", "out" or "same". Small misses don't matter: \
    say "good" unless something important is cut off or it is clearly off-centre or the wrong size.

    \(seatsRule)
    """

    public static var checkSchema: String {
        """
        {"type":"object","additionalProperties":false,"properties":{\
        "verdict":{"type":"string","enum":["good","adjust","missing"]},\
        "right":{"type":"number"},"down":{"type":"number"},\
        "zoom":{"type":"string","enum":["in","out","same"]},\
        "seats":{"type":"string","enum":["none","backs","faces"]}},\
        "required":["verdict","right","down","zoom","seats"]}
        """
    }

    public static func check(_ picture: Data, shows: String, size: ShotSize, client: ClaudeClient) async throws -> (ShotCheck, ClaudeUsage) {
        try await client.ask(ShotCheck.self, system: checkSystem,
                             parts: [.text("The shot should show: \(shows). Framing: \(size.rawValue)."), .jpeg(picture)],
                             schema: checkSchema, maxTokens: 1000)
    }

    // MARK: - Naming a person's spot

    public static let spotSystem = """
    You look at one picture from a robotic camera in a church during a warm-up or rehearsal. The \
    camera is pointed at a spot where someone stood. Say the role of the person in the middle of \
    the picture (the one the camera is framed on, not others at the edges), so a volunteer can pick \
    this spot later. Say what they are doing, not what is near them: a singer standing next to the \
    pulpit is a singer. Use 1 to 4 plain words such as "Worship \
    leader", "Singer, left mic", "Bass player", "Drummer", "Pianist", "Speaker at pulpit". Never \
    guess or give a person's name. kind: speaker (someone speaking at a pulpit or lectern), \
    instrument (someone playing), singers (a singer or the band together), other.

    \(seatsRule)
    """

    public static var spotSchema: String { RoomNamer.schema }

    /// Naming a role uses Sonnet as well: in testing Haiku called a singer "Speaker at pulpit"
    /// because the pulpit was in the picture too.
    public static let spotModel = ClaudeClient.sonnet

    public static func nameSpot(_ picture: Data, client: ClaudeClient) async throws -> (RoomNamer.Answer, ClaudeUsage) {
        try await client.ask(RoomNamer.Answer.self, system: spotSystem, parts: [.text("The picture:"), .jpeg(picture)],
                             schema: spotSchema, maxTokens: 1000)
    }
}
