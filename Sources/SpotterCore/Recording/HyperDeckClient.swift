import Foundation
import Network

public enum RecorderError: Error, Equatable, LocalizedError {
    case unreachable, full, notADeck, notAnEncoder, remoteOff, playing, didNotStart, didNotStop
    case fault(RecorderReport.Fault)
    case said(String)
    case cantStream, didNotGoLive, didNotEnd

    public var errorDescription: String? {
        switch self {
        case .unreachable: return "isn't answering."
        case .full: return "has no room for Spotter. Close another program that's connected to it."
        case .notADeck: return "doesn't answer the way a HyperDeck does."
        case .notAnEncoder: return "doesn't answer the way a Web Presenter or Streaming Encoder does."
        case .remoteOff: return "has remote control turned off. Turn it on at the recorder (the REM button, or its setup menu)."
        case .playing: return "is playing a video. Stop it at the recorder first."
        case .didNotStart: return "didn't start recording. Check the recorder."
        case .didNotStop: return "didn't stop recording. Stop it at the recorder."
        case .fault(let f): return f.words + "."
        case .said(let text): return "said no: \(text)."
        case .cantStream: return "can't stream by itself."
        case .didNotGoLive: return "didn't go live. Check its stream settings and internet connection."
        case .didNotEnd: return "didn't end the stream. End it there by hand."
        }
    }
}

/// How a recorder is doing, safe to read from anywhere.
public final class RecorderLive: @unchecked Sendable {
    private let lock = NSLock()
    private var value = RecorderReport()
    public var now: RecorderReport { lock.withLock { value } }
    func update(_ change: (inout RecorderReport) -> Void) { lock.withLock { change(&value) } }
}

/// Stays connected to a HyperDeck (Blackmagic's HyperDeck Ethernet Protocol, TCP 9993), asks it once
/// a second what it's doing, and starts and stops it when someone asks. Letting go of it, or losing
/// it, never stops a recording.
public actor HyperDeckClient {
    public static let defaultPort: UInt16 = 9993
    public nonisolated let host: String
    public nonisolated let port: UInt16
    public nonisolated let live = RecorderLive()

    private let patience: Double
    private let pace: Double
    private var connection: NWConnection?
    private var runner: Task<Void, Never>?
    private var closed = false
    private var greeted = false
    /// Goes on to the next disk when one is full. Older ones don't say, and do.
    private var carriesOn = true
    private var slotCount = 2
    private var status = ""
    private var lastProblem = RecorderError.unreachable

    private var waiting: CheckedContinuation<HyperDeckReply, Error>?
    private var question = 0
    private var busy = false
    private var queue: [CheckedContinuation<Void, Never>] = []

    public init(host: String, port: UInt16 = HyperDeckClient.defaultPort, patience: Double = 5, pace: Double = 1) {
        self.host = host; self.port = port; self.patience = patience; self.pace = pace
    }

    deinit { runner?.cancel(); connection?.cancel() }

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

    // MARK: - What a person asks for

    /// Starts or stops, and returns once the recorder says it has.
    public func record(_ on: Bool) async throws {
        guard greeted else { throw lastProblem }
        try await look(atDisks: on)
        guard live.now.isRecording != on else { return }
        // Recording would cut off whatever it's showing.
        if on, ["play", "forward", "rewind", "jog", "shuttle"].contains(status) { throw RecorderError.playing }
        let command = on ? "record" : "stop"
        var r = try await ask(command)
        if r.code == 111 {
            // Only for this connection: the recorder's own setting stays as it is.
            guard try await ask("remote: override: true").worked else { throw RecorderError.remoteOff }
            r = try await ask(command)
        }
        if on, r.code == 150 {
            _ = try await ask("preview: enable: true")
            r = try await ask(command)
        }
        guard r.worked else { throw Self.why(r) }
        for _ in 0..<25 {
            try await look(atDisks: false)
            if live.now.isRecording == on { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        if on, let fault = live.now.fault { throw RecorderError.fault(fault) }
        throw on ? RecorderError.didNotStart : .didNotStop
    }

    private static func why(_ r: HyperDeckReply) -> RecorderError {
        switch r.code {
        case 104: return .fault(.diskFull)
        case 105: return .fault(.noDisk)
        case 106: return .fault(.diskError)
        case 110: return .fault(.noPicture)
        case 111: return .remoteOff
        default: return .said(r.text)
        }
    }

    // MARK: - Watching

    /// One connection, from hello until it's lost. True if it got as far as answering.
    private func session() async -> Bool {
        guard !closed, let p = NWEndpoint.Port(rawValue: port), !host.isEmpty else { return false }
        var answered = false
        do {
            try await connect(to: p)
            let info = try await ask("device info")
            slotCount = max(1, min(8, info.values["slot count"].flatMap { Int($0) } ?? 2))
            if let model = info.values["model"], !model.isEmpty { live.update { $0.model = model } }
            carriesOn = try await ask("configuration").values["usb spill"]?.lowercased() != "false"
            try await look(atDisks: true)
            live.update { $0.connected = true; $0.problem = nil }
            answered = true
            var n = 0
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(pace))
                n += 1
                try await look(atDisks: n % 5 == 0)
            }
        } catch {
            drop(error as? RecorderError ?? .unreachable)
        }
        return answered
    }

    private func connect(to p: NWEndpoint.Port) async throws {
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
        connection = c
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .waiting: Task { await self?.lost(c) }
            default: break
            }
        }
        c.start(queue: .global(qos: .utility))
        Task { [weak self] in
            var reader = HyperDeckReader()
            while true {
                let (data, done) = await withCheckedContinuation { (cont: CheckedContinuation<(Data?, Bool), Never>) in
                    c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { d, _, finished, error in
                        cont.resume(returning: (d, finished || error != nil))
                    }
                }
                for r in data.map({ reader.take($0) }) ?? [] { await self?.heard(r, from: c) }
                if done { await self?.lost(c); return }
            }
        }
        let hello = try await answer(to: nil)
        guard hello.code == 500 else { throw RecorderError.notADeck }
        live.update { $0.model = hello.values["model"] ?? "HyperDeck" }
        greeted = true
    }

    private func look(atDisks: Bool) async throws {
        let t = try await ask("transport info")
        guard t.code == 208, let now = t.values["status"]?.lowercased() else { throw RecorderError.notADeck }
        status = now
        var report = live.now
        let changed = report.isRecording != (now == "record")
        report.isRecording = now == "record"
        if atDisks || changed {
            var slots: [HyperDeckSlot] = []
            for n in 1...slotCount { if let s = HyperDeckSlot(try await ask("slot info: slot id: \(n)")) { slots.append(s) } }
            // The disk in use. A network or USB disk may not have a number of its own.
            report.set(slots, active: HyperDeckSlot(try await ask("slot info")), carriesOn: carriesOn)
        }
        // Older ones don't say whether a picture is coming in, and one that's showing clips isn't looking.
        let noPicture = ["record", "preview"].contains(now) && t.values["input video format"]?.lowercased() == "none"
        if noPicture, report.fault == nil { report.fault = .noPicture }
        if !noPicture, report.fault == .noPicture { report.fault = nil }
        live.update { $0.isRecording = report.isRecording; $0.secondsLeft = report.secondsLeft; $0.fault = report.fault }
    }

    // MARK: - One question at a time

    private func ask(_ line: String) async throws -> HyperDeckReply {
        if busy { await withCheckedContinuation { queue.append($0) } } else { busy = true }
        defer { if queue.isEmpty { busy = false } else { queue.removeFirst().resume() } }
        guard greeted, connection != nil else { throw lastProblem }
        return try await answer(to: line)
    }

    private func answer(to line: String?) async throws -> HyperDeckReply {
        question += 1
        let mine = question
        let patience = patience
        let timer = Task { [weak self] in
            try await Task.sleep(for: .seconds(patience))
            await self?.giveUp(on: mine)
        }
        defer { timer.cancel() }
        return try await withCheckedThrowingContinuation { cont in
            waiting = cont
            if let line { connection?.send(content: Data("\(line)\r\n".utf8), completion: .contentProcessed { _ in }) }
        }
    }

    private func heard(_ r: HyperDeckReply, from c: NWConnection) {
        guard c === connection, !(r.isNews && greeted), let cont = waiting else { return }
        // It hangs up straight after saying this.
        if !greeted, r.code == 120 { drop(.full); return }
        waiting = nil
        cont.resume(returning: r)
    }

    /// A late answer would be taken for the next question's, so start over.
    private func giveUp(on n: Int) {
        if waiting != nil, question == n { drop(.unreachable) }
    }

    private func lost(_ c: NWConnection) {
        if c === connection { drop(.unreachable) }
    }

    private func drop(_ problem: RecorderError) {
        // The first reason is the real one; what follows is only the line closing.
        if connection != nil || greeted { lastProblem = problem }
        // A plain cancel still delivers what's waiting to go out, so something a person was told
        // failed could happen minutes later, when the cable is back.
        connection?.forceCancel()
        connection = nil
        greeted = false
        let words = lastProblem.errorDescription
        live.update { $0.connected = false; $0.problem = words }
        let cont = waiting
        waiting = nil
        cont?.resume(throwing: problem)
    }
}

/// Asks one address whether a HyperDeck is there.
public protocol HyperDeckProber: Sendable {
    /// Its model, or nil if there's no HyperDeck.
    func hyperDeck(host: String, timeoutMs: Int) async -> String?
}

/// Listens for the hello a HyperDeck says to anyone who connects.
public struct NWHyperDeckProber: HyperDeckProber {
    let port: UInt16
    public init(port: UInt16 = HyperDeckClient.defaultPort) { self.port = port }

    public func hyperDeck(host: String, timeoutMs: Int) async -> String? {
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let queue = DispatchQueue(label: "spotter.deckprobe")
        return await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            let once = OnceFlag()
            @Sendable func finish(_ model: String?) {
                guard once.take() else { return }
                c.cancel()
                cont.resume(returning: model)
            }
            c.stateUpdateHandler = { state in
                switch state {
                case .failed, .waiting, .cancelled: finish(nil)
                default: break
                }
            }
            c.receive(minimumIncompleteLength: 50, maximumLength: 4096) { data, _, _, _ in
                var reader = HyperDeckReader()
                let hello = data.map { reader.take($0 + Data("\r\n\r\n".utf8)) }?.first
                finish(hello?.code == 500 ? hello?.values["model"] ?? "HyperDeck" : nil)
            }
            c.start(queue: queue)
            queue.asyncAfter(deadline: .now() + .milliseconds(timeoutMs)) { finish(nil) }
        }
    }
}
