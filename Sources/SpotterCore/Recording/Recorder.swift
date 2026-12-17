import Foundation

/// A HyperDeck recorder on the network.
public struct HyperDeckConfig: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var host: String
    public var port: Int
    public init(id: UUID = UUID(), name: String, host: String, port: Int = Int(HyperDeckClient.defaultPort)) {
        self.id = id; self.name = name; self.host = host; self.port = port
    }
}

/// Recording the service, and going live. People press the buttons; Spotter watches and warns.
public struct RecordingConfig: Codable, Hashable, Sendable {
    public static let lowDiskRange = 5...120
    public static let silentRange = 10...120
    public var hyperDecks: [HyperDeckConfig]
    /// Record on the ATEM itself, for models that can.
    public var atemRecords: Bool
    /// Show Go live, for an ATEM that can stream by itself.
    public var atemStreams: Bool
    /// A Blackmagic Web Presenter or Streaming Encoder. With an address here, Go live starts this one, not the ATEM.
    public var encoderHost: String
    public var encoderPort: Int
    /// Warn once fewer minutes than this fit on the disks.
    public var lowDiskMinutes: Int
    /// Warn when the ATEM's sound has been silent for this many seconds.
    public var warnsWhenSilent: Bool
    public var silentSeconds: Int

    public init(hyperDecks: [HyperDeckConfig] = [], atemRecords: Bool = false, atemStreams: Bool = false, lowDiskMinutes: Int = 30,
                warnsWhenSilent: Bool = true, silentSeconds: Int = 30, encoderHost: String = "", encoderPort: Int = Int(EncoderClient.defaultPort)) {
        self.encoderHost = encoderHost; self.encoderPort = encoderPort
        self.hyperDecks = hyperDecks; self.atemRecords = atemRecords; self.atemStreams = atemStreams
        self.lowDiskMinutes = min(max(lowDiskMinutes, Self.lowDiskRange.lowerBound), Self.lowDiskRange.upperBound)
        self.warnsWhenSilent = warnsWhenSilent
        self.silentSeconds = min(max(silentSeconds, Self.silentRange.lowerBound), Self.silentRange.upperBound)
    }
}

extension HyperDeckConfig {
    enum CodingKeys: String, CodingKey { case id, name, host, port }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID(),
                  name: (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "HyperDeck",
                  host: (try? c.decodeIfPresent(String.self, forKey: .host)) ?? "",
                  port: (try? c.decodeIfPresent(Int.self, forKey: .port)) ?? Int(HyperDeckClient.defaultPort))
    }
}

extension RecordingConfig {
    enum CodingKeys: String, CodingKey { case hyperDecks, atemRecords, atemStreams, lowDiskMinutes, warnsWhenSilent, silentSeconds, encoderHost, encoderPort }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(hyperDecks: (try? c.decodeIfPresent([HyperDeckConfig].self, forKey: .hyperDecks)) ?? [],
                  atemRecords: (try? c.decodeIfPresent(Bool.self, forKey: .atemRecords)) ?? false,
                  atemStreams: (try? c.decodeIfPresent(Bool.self, forKey: .atemStreams)) ?? false,
                  lowDiskMinutes: (try? c.decodeIfPresent(Int.self, forKey: .lowDiskMinutes)) ?? 30,
                  warnsWhenSilent: (try? c.decodeIfPresent(Bool.self, forKey: .warnsWhenSilent)) ?? true,
                  silentSeconds: (try? c.decodeIfPresent(Int.self, forKey: .silentSeconds)) ?? 30,
                  encoderHost: (try? c.decodeIfPresent(String.self, forKey: .encoderHost)) ?? "",
                  encoderPort: (try? c.decodeIfPresent(Int.self, forKey: .encoderPort)) ?? Int(EncoderClient.defaultPort))
    }
}

/// What a recorder says about itself right now, whoever made it.
public struct RecorderReport: Equatable, Sendable {
    public enum Fault: Equatable, Sendable {
        case noDisk, diskFull, diskError, unformatted, droppingFrames, noPicture, cantRecord

        /// Finishes a sentence that starts with "it" or the recorder's name.
        public var words: String {
            switch self {
            case .noDisk: return "has no disk"
            case .diskFull: return "has a full disk"
            case .diskError: return "has a problem with its disk"
            case .unformatted: return "has a disk that needs formatting"
            case .droppingFrames: return "is dropping frames (its disk may be too slow)"
            case .noPicture: return "has no picture coming in"
            case .cantRecord: return "can't record by itself"
            }
        }
    }

    public var connected = false
    /// Why it isn't connected, once that's known.
    public var problem: String?
    public var model = ""
    public var isRecording = false
    /// How much more fits on all its disks, when it says.
    public var secondsLeft: Int?
    public var fault: Fault?

    public init() {}
}

/// What an ATEM says about its live stream.
public struct StreamReport: Equatable, Sendable {
    public enum Phase: String, Equatable, Sendable { case off, connecting, live, stopping }
    public var connected = false
    /// False for an ATEM that can't stream by itself.
    public var canStream = true
    public var phase = Phase.off
    public var failed = false
    /// It was live and lost its way out, rather than only just starting.
    public var interrupted = false
    /// Where it goes, e.g. "YouTube". Never the stream key, which Spotter doesn't read.
    public var service = ""
    /// What streams, to say "the ATEM" or "the Web Presenter".
    public var device = "ATEM"
    public var model = ""
    /// Why it isn't connected, once that's known.
    public var problem: String?
    public var bitsPerSecond: Int?
    /// How much is waiting to go out, 0 to 100. It fills up when the internet is too slow.
    public var bufferPercent: Int?
    /// How long it's been live, when it says.
    public var seconds: Int?

    public init() {}
}

public enum RecordingWords {
    /// "3 h 10 min", "25 min", "under a minute".
    public static func timeLeft(_ seconds: Int) -> String {
        let minutes = max(0, seconds) / 60
        if minutes < 1 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// "0:42:10"
    public static func clock(_ seconds: Int) -> String {
        String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}
