import Foundation
import Network

/// One block from a Blackmagic Web Presenter or Streaming Encoder: a heading and named values.
public struct EncoderBlock: Equatable, Sendable {
    public var name: String
    public var values: [String: String] = [:]
}

/// Puts blocks together from whatever pieces the network delivers.
///
/// The encoder sends its stream key and password to everyone who connects. They're secret, so only
/// the values listed here are ever kept; everything else is dropped as it's read.
public struct EncoderReader: Sendable {
    static let kept: [String: Set<String>] = [
        "protocol preamble": ["version"],
        "identity": ["model", "label"],
        "stream settings": ["current platform"],
        "stream state": ["status", "bitrate", "duration", "cache used"],
        "end prelude": [], "ack": [], "nack": [],
    ]
    private static let mostBytes = 1_048_576
    private var pending: [UInt8] = []
    private var open: EncoderBlock?

    public init() {}

    public mutating func take(_ data: Data) -> [EncoderBlock] {
        var out: [EncoderBlock] = []
        pending += data
        while let end = pending.firstIndex(of: 10) {
            let line = String(decoding: pending[..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            pending.removeSubrange(...end)
            if line.isEmpty {
                if let block = open, Self.kept[block.name] != nil { out.append(block) }
                open = nil
            } else if open == nil {
                open = EncoderBlock(name: (line.hasSuffix(":") ? String(line.dropLast()) : line).lowercased())
            } else if let colon = line.firstIndex(of: ":"), let name = open?.name {
                let key = line[..<colon].lowercased()
                if Self.kept[name]?.contains(key) == true {
                    open?.values[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
            }
        }
        // Not an encoder, if a line never ends.
        if pending.count > Self.mostBytes { pending.removeAll() }
        return out
    }
}

extension StreamReport {
    /// Takes in what an encoder said. A change sends only what changed, so the rest stays.
    mutating func apply(_ b: EncoderBlock) {
        switch b.name {
        case "identity":
            if let model = b.values["model"], !model.isEmpty {
                self.model = model
                device = model.localizedCaseInsensitiveContains("web presenter") ? "Web Presenter" : "Streaming Encoder"
            }
        case "stream settings":
            if let place = b.values["current platform"] { service = place }
        case "stream state":
            if let status = b.values["status"]?.lowercased() {
                interrupted = status == "interrupted"
                switch status {
                case "connecting", "interrupted": phase = .connecting
                case "streaming": phase = .live
                case "flushing", "stopping": phase = .stopping
                default: phase = .off
                }
            }
            if let bits = b.values["bitrate"].flatMap({ Int($0) }) { bitsPerSecond = bits }
            if let cache = b.values["cache used"]?.trimmingCharacters(in: CharacterSet(charactersIn: " %")).split(separator: ".").first.flatMap({ Int($0) }) { bufferPercent = cache }
            if let time = b.values["duration"] {
                // Days, hours, minutes, seconds.
                let parts = time.split(separator: ":").compactMap { Int($0) }
                if parts.count == 4 { seconds = ((parts[0] * 24 + parts[1]) * 60 + parts[2]) * 60 + parts[3] }
            }
            if phase != .live { bitsPerSecond = nil; bufferPercent = nil; seconds = nil }
        default: break
        }
    }
}

/// How the encoder is doing, safe to read from anywhere.
public final class EncoderLive: @unchecked Sendable {
    private let lock = NSLock()
    private var value: StreamReport = {
        var s = StreamReport()
        s.device = "Web Presenter"
        return s
    }()
    public var now: StreamReport { lock.withLock { value } }
    func update(_ change: (inout StreamReport) -> Void) { lock.withLock { change(&value) } }
}

/// Stays connected to a Blackmagic Web Presenter or Streaming Encoder (TCP 9977), and starts or ends
/// its stream when someone asks. Letting go of it, or losing it, never ends a stream.
public actor EncoderClient {
    public static let defaultPort: UInt16 = 9977
    public nonisolated let host: String
    public nonisolated let port: UInt16
    public nonisolated let live = EncoderLive()

    private let patience: Double
    private let pace: Double
    private var connection: NWConnection?
    private var runner: Task<Void, Never>?
    private var closed = false
    /// Something sent us anything at all, and whether it said how its stream is doing.
    private var heardAnything = false, isEncoder = false
    private var lastHeard = 0.0
    private var refusals = 0

    public init(host: String, port: UInt16 = EncoderClient.defaultPort, patience: Double = 5, pace: Double = 1) {
        self.host = host; self.port = port; self.patience = patience; self.pace = pace
    }

    deinit { runner?.cancel(); connection?.cancel() }

    private static var clock: Double { ProcessInfo.processInfo.systemUptime }

    /// Connects, and keeps reconnecting until `close`.
    public func start() {
        guard runner == nil, !closed else { return }
        runner = Task { [weak self] in
            var tries = 0.0
            while !Task.isCancelled {
                if await self?.session() == true { tries = 0 }
                tries += 1
                let pause = min(5, tries)
                try? await Task.sleep(for: .seconds(pause))
                if self == nil { return }
            }
        }
    }

    public func close() {
        closed = true
        runner?.cancel()
        runner = nil
        drop(.unreachable)
    }

    /// Goes live with whatever the encoder is set up to stream to, or ends it. Returns once it's on its way.
    public func stream(_ on: Bool) async throws {
        guard live.now.connected else { throw RecorderError.unreachable }
        let going: () -> Bool = { [live] in live.now.phase == .live || live.now.phase == .connecting }
        guard going() != on else { return }
        let before = refusals
        send("STREAM STATE:\nAction: \(on ? "Start" : "Stop")\n\n")
        for tenth in 0..<60 {
            try await Task.sleep(for: .milliseconds(100))
            guard live.now.connected else { throw RecorderError.unreachable }
            if going() == on { return }
            // It may be the last question about its state that was refused, so give it a second.
            if refusals != before, tenth >= 10 { break }
        }
        throw on ? RecorderError.didNotGoLive : .didNotEnd
    }

    // MARK: -

    /// One connection, from hello until it's lost. True if it got as far as saying how it's doing.
    private func session() async -> Bool {
        guard !closed, let p = NWEndpoint.Port(rawValue: port), !host.isEmpty else { return false }
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
        connection = c
        heardAnything = false
        isEncoder = false
        lastHeard = Self.clock
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .waiting: Task { await self?.lost(c) }
            default: break
            }
        }
        c.start(queue: .global(qos: .utility))
        Task { [weak self] in
            var reader = EncoderReader()
            while true {
                let (data, done) = await withCheckedContinuation { (cont: CheckedContinuation<(Data?, Bool), Never>) in
                    c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { d, _, finished, error in
                        cont.resume(returning: (d, finished || error != nil))
                    }
                }
                if data != nil { await self?.heardSomething(from: c) }
                for b in data.map({ reader.take($0) }) ?? [] { await self?.heard(b, from: c) }
                if done { await self?.lost(c); return }
            }
        }
        var answered = false
        while !Task.isCancelled, connection === c {
            try? await Task.sleep(for: .seconds(pace))
            guard connection === c else { break }
            if live.now.connected { answered = true }
            if Self.clock - lastHeard > patience {
                drop(heardAnything && !isEncoder ? .notAnEncoder : .unreachable)
                break
            }
            // It only reports a change of status by itself; the time and speed have to be asked for.
            if live.now.connected { send("STREAM STATE:\n\n") }
        }
        return answered
    }

    func send(_ text: String) {
        connection?.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
    }

    private func heardSomething(from c: NWConnection) { if c === connection { heardAnything = true } }

    private func heard(_ b: EncoderBlock, from c: NWConnection) {
        guard c === connection else { return }
        lastHeard = Self.clock
        if b.name == "nack" { refusals += 1 }
        live.update { $0.apply(b) }
        // Everything there is to know has come once it says how the stream is doing. The router from the
        // same maker says hello the same way, but has no stream.
        if b.name == "stream state", b.values["status"] != nil {
            isEncoder = true
            live.update { $0.connected = true; $0.problem = nil }
        }
    }

    private func lost(_ c: NWConnection) {
        if c === connection { drop(.unreachable) }
    }

    private func drop(_ problem: RecorderError) {
        // A plain cancel still delivers what's waiting to go out, so something a person was told
        // failed could happen minutes later, when the cable is back.
        connection?.forceCancel()
        connection = nil
        let words = problem.errorDescription
        live.update { $0.connected = false; $0.problem = words }
    }
}

/// Asks one address whether a Web Presenter or Streaming Encoder is there.
public protocol EncoderProber: Sendable {
    /// Its model, or nil when it's something else or nothing.
    func encoder(host: String, timeoutMs: Int) async -> String?
}

public struct NWEncoderProber: EncoderProber {
    let port: UInt16
    public init(port: UInt16 = EncoderClient.defaultPort) { self.port = port }

    public func encoder(host: String, timeoutMs: Int) async -> String? {
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let queue = DispatchQueue(label: "spotter.encoderprobe")
        return await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            let once = OnceFlag()
            @Sendable func finish(_ model: String?) {
                guard once.take() else { return }
                c.cancel()
                cont.resume(returning: model)
            }
            @Sendable func read(_ soFar: EncoderReader) {
                c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, done, error in
                    var reader = soFar
                    for b in data.map({ reader.take($0) }) ?? [] where b.name == "identity" { finish(b.values["model"] ?? "Streaming Encoder"); return }
                    if done || error != nil { finish(nil) } else { read(reader) }
                }
            }
            c.stateUpdateHandler = { state in
                switch state {
                case .failed, .waiting, .cancelled: finish(nil)
                default: break
                }
            }
            read(EncoderReader())
            c.start(queue: queue)
            queue.asyncAfter(deadline: .now() + .milliseconds(timeoutMs)) { finish(nil) }
        }
    }
}
