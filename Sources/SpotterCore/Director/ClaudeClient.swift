import Foundation

/// Talks to Claude over plain HTTPS (there is no Swift SDK). Spotter uses it to say what the
/// places the cameras stay on show, and later to help direct.
public struct ClaudeClient: Sendable {
    public enum Credential: Sendable, Equatable {
        /// A key from the Claude Console, kept in the keychain.
        case apiKey(String)
        /// A short-lived sign-in token (for testing from a developer's Mac).
        case bearer(String)
    }

    public enum Part: Sendable, Equatable {
        case text(String)
        case jpeg(Data)
    }

    public static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    public static let apiVersion = "2026-10-21"
    public static let haiku = "claude-haiku-5-5"
    public static let sonnet = "claude-sonnet-5-5"

    public var credential: Credential
    public var model: String
    public var timeout: TimeInterval
    /// How hard Claude thinks: "low" (quick and cheap) up to "high".
    public var effort = "low"
    private let session: URLSession

    public init(credential: Credential, model: String = haiku, timeout: TimeInterval = 30, session: URLSession = .shared) {
        self.credential = credential; self.model = model; self.timeout = timeout; self.session = session
    }

    /// Asks once and decodes the answer, which Claude must give in the shape of `schema` (JSON
    /// Schema, as text).
    public func ask<T: Decodable>(_ type: T.Type, system: String, parts: [Part], schema: String,
                                  maxTokens: Int = 2000) async throws -> (answer: T, usage: ClaudeUsage) {
        let request = try makeRequest(system: system, parts: parts, schema: schema, maxTokens: maxTokens)
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch let e as URLError where e.code == .timedOut {
            throw ClaudeError.tooSlow
        } catch {
            throw ClaudeError.unreachable(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let (text, usage) = try Self.parse(data, status: status)
        do {
            return (try JSONDecoder().decode(T.self, from: text), usage)
        } catch {
            throw ClaudeError.badAnswer
        }
    }

    public func makeRequest(system: String, parts: [Part], schema: String, maxTokens: Int) throws -> URLRequest {
        var r = URLRequest(url: Self.endpoint, timeoutInterval: timeout)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        r.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        switch credential {
        case .apiKey(let key): r.setValue(key, forHTTPHeaderField: "x-api-key")
        case .bearer(let token): r.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        }
        r.httpBody = try Self.body(model: model, system: system, parts: parts, schema: schema, maxTokens: maxTokens, effort: effort)
        return r
    }

    /// The request body. The fixed instructions are marked for caching, so asking again with the
    /// same instructions costs less.
    public static func body(model: String, system: String, parts: [Part], schema: String, maxTokens: Int,
                            effort: String = "low") throws -> Data {
        guard let schemaObject = try? JSONSerialization.jsonObject(with: Data(schema.utf8)) else { throw ClaudeError.badAnswer }
        let content: [[String: Any]] = parts.map {
            switch $0 {
            case .text(let t): return ["type": "text", "text": t]
            case .jpeg(let d):
                return ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": d.base64EncodedString()]]
            }
        }
        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]],
            "output_config": ["effort": effort, "format": ["type": "json_schema", "schema": schemaObject]],
            "messages": [["role": "user", "content": content]],
        ]
        return try JSONSerialization.data(withJSONObject: body)
    }

    /// The answer's text (JSON in the requested shape) and what it cost, or why there's no answer.
    public static func parse(_ data: Data, status: Int) throws -> (text: Data, usage: ClaudeUsage) {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard status == 200 else {
            let message = (object["error"] as? [String: Any])?["message"] as? String ?? "no details"
            throw ClaudeError.http(status, message)
        }
        let u = object["usage"] as? [String: Any] ?? [:]
        let usage = ClaudeUsage(input: u["input_tokens"] as? Int ?? 0, output: u["output_tokens"] as? Int ?? 0,
                                cacheRead: u["cache_read_input_tokens"] as? Int ?? 0,
                                cacheWrite: u["cache_creation_input_tokens"] as? Int ?? 0)
        switch object["stop_reason"] as? String {
        case "refusal": throw ClaudeError.refused
        case "max_tokens": throw ClaudeError.cutOff
        default: break
        }
        let blocks = object["content"] as? [[String: Any]] ?? []
        let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        guard !text.isEmpty else { throw ClaudeError.badAnswer }
        return (Data(text.utf8), usage)
    }
}

public struct ClaudeUsage: Sendable, Equatable {
    public var input: Int
    public var output: Int
    public var cacheRead: Int
    public var cacheWrite: Int

    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite
    }

    /// Dollars, at the model's price per million tokens.
    public func dollars(_ price: ClaudePrice = .haiku) -> Double {
        (Double(input) * price.input + Double(output) * price.output
            + Double(cacheRead) * price.cacheRead + Double(cacheWrite) * price.cacheWrite) / 1_000_000
    }
}

/// Dollars per million tokens.
public struct ClaudePrice: Sendable, Equatable {
    public var input: Double, output: Double, cacheRead: Double, cacheWrite: Double
    /// Claude Haiku 5.5, for prompts under 100,000 tokens.
    public static let haiku = ClaudePrice(input: 0.10, output: 0.50, cacheRead: 0.01, cacheWrite: 0.125)
    /// Claude Sonnet 5.5.
    public static let sonnet = ClaudePrice(input: 2.00, output: 10.00, cacheRead: 0.10, cacheWrite: 2.50)

    public static func of(_ model: String) -> ClaudePrice { model == ClaudeClient.sonnet ? sonnet : haiku }
}

public enum ClaudeError: LocalizedError, Equatable {
    case noKey
    case overBudget(Double)
    case tooSlow
    case unreachable(String)
    case http(Int, String)
    case refused
    case cutOff
    case badAnswer

    public var errorDescription: String? {
        switch self {
        case .noKey: return "Add a Claude key first (Setup → Room)."
        case .overBudget(let cap): return String(format: "This month's Claude limit of $%.2f is used up.", cap)
        case .tooSlow: return "Claude took too long to answer."
        case .unreachable(let why): return "Couldn't reach Claude: \(why)"
        case .http(401, _): return "Claude didn't accept the key. Check it in Setup → Room."
        case .http(429, _): return "Claude is busy. Try again in a minute."
        case .http(let status, let message): return "Claude said no (\(status)): \(message)"
        case .refused: return "Claude declined to answer."
        case .cutOff: return "Claude's answer was cut off."
        case .badAnswer: return "Claude's answer didn't make sense."
        }
    }
}

/// Using Claude from inside Spotter. The key itself is in the keychain, not here.
public struct ClaudeConfig: Codable, Hashable, Sendable {
    /// Spotter stops asking Claude for the rest of the month once this much is spent.
    public var monthlyCapDollars: Double = 5
    /// Dollars spent, by month ("2026-12").
    public var spent: [String: Double] = [:]

    public init() {}

    public static func monthKey(_ date: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    public func spent(on date: Date = Date()) -> Double { spent[Self.monthKey(date)] ?? 0 }
    public func canSpend(on date: Date = Date()) -> Bool { spent(on: date) < monthlyCapDollars }

    public mutating func add(_ dollars: Double, on date: Date = Date()) {
        spent[Self.monthKey(date), default: 0] += dollars
    }

    enum CodingKeys: String, CodingKey { case monthlyCapDollars, spent }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        monthlyCapDollars = (try? c.decodeIfPresent(Double.self, forKey: .monthlyCapDollars)) ?? 5
        spent = (try? c.decodeIfPresent([String: Double].self, forKey: .spent)) ?? [:]
    }
}

/// Asks Claude what a camera's picture shows, to name a place for the room map.
public enum RoomNamer {
    public struct Answer: Decodable, Equatable, Sendable {
        public var name: String
        public var kind: String
        /// People in the seats: "none", "backs" (only the backs or tops of heads) or "faces".
        public var seats: String

        public init(name: String, kind: String, seats: String) { self.name = name; self.kind = kind; self.seats = seats }
        public var facesInSeats: Bool { seats == "faces" }
    }

    public static let system = """
    You look at one still picture from a robotic camera in a church and say what the camera is \
    pointed at, so the camera can be sent back there later. The church uses these names on its \
    camera buttons.

    - name: 1 to 4 plain words a volunteer would recognise, such as "Pulpit", "Piano", \
    "Worship leader", "Choir", "Whole stage", "Drums", "Congregation left", "Screen". \
    Name the place, not the person in it.
    - kind: what the picture is mostly of. speaker (pulpit or where someone speaks), instrument \
    (piano, keys, drums, guitar), singers (singers or the band together), stageWide (the whole \
    stage), congregation (mostly people in the seats), screen (a projection screen), other.
    - seats: the congregation is the people sitting or standing in the seats, facing the stage. \
    People on the stage (a speaker, singers, musicians, a choir) are never the congregation. \
    "none" if no one in the seats is in the picture; "backs" if only the backs or tops of their \
    heads show, as from behind; "faces" if you can see the faces of people in the seats. During \
    the response time after the sermon, pictures with faces in the seats must stay off air.
    """

    public static var schema: String {
        let kinds = PlaceKind.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        return """
        {"type":"object","additionalProperties":false,\
        "properties":{"name":{"type":"string"},"kind":{"type":"string","enum":[\(kinds)]},\
        "seats":{"type":"string","enum":["none","backs","faces"]}},\
        "required":["name","kind","seats"]}
        """
    }

    public static func ask(_ picture: Data, camera: String, client: ClaudeClient) async throws -> (Answer, ClaudeUsage) {
        try await client.ask(Answer.self, system: system,
                             parts: [.text("Picture from \(camera):"), .jpeg(picture)], schema: schema, maxTokens: 1000)
    }

    /// Puts Claude's answer on a place. Faces in the congregation make it a congregation place,
    /// so the invitation rule keeps it off air; someone can change that.
    public static func apply(_ answer: Answer, to p: inout PlaceProposal) {
        let name = answer.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { p.name = String(name.prefix(40)) }
        p.place = answer.facesInSeats ? .congregation : (PlaceKind(rawValue: answer.kind) ?? .other)
        p.facesShow = answer.facesInSeats
        p.named = true
    }
}
