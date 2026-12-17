import Foundation
import Network

/// A pretend Web Presenter for the simulator and tests: it streams nowhere, and can lose its internet.
public final class FakeEncoder: @unchecked Sendable {
    public struct Setup: Sendable {
        public var model = "Blackmagic Web Presenter HD"
        public var platform = "Pretend Tube"
        /// Says yes to "start" and then doesn't, as with no picture coming in.
        public var ignoresStart = false
        /// Can't make sense of "start".
        public var refusesStart = false
        /// Says hello the same way but has no stream, as a Blackmagic router does.
        public var isRouter = false
        public init() {}
    }
    public static let secretKey = "not-a-real-stream-key"

    private let setup: Setup
    private let queue = DispatchQueue(label: "spotter.fakeencoder")
    private var listener: NWListener?
    private var timer: DispatchSourceTimer?
    private var clients: [ObjectIdentifier: (connection: NWConnection, pending: [UInt8])] = [:]
    private var status = "Idle"
    private var liveFor = 0.0
    private var comingUp = 0.0
    private var hasInternet = true
    private var buffer = 0
    private var silent = false
    private var log: [String] = []
    /// Called with each order received and how things stand after it.
    public var onCommand: (@Sendable (String) -> Void)?

    public init(_ setup: Setup = Setup()) { self.setup = setup }

    public func start(port: UInt16 = 0, ready: (@Sendable () -> Void)? = nil) throws {
        let p = NWParameters.tcp
        p.allowLocalEndpointReuse = true
        let l = try NWListener(using: p, on: NWEndpoint.Port(rawValue: port) ?? .any)
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.stateUpdateHandler = { if case .ready = $0 { ready?() } }
        l.start(queue: queue)
        listener = l
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.tick(0.1) }
        t.resume()
        timer = t
    }

    public var port: UInt16 { listener?.port?.rawValue ?? 0 }

    public func stop() {
        timer?.cancel()
        listener?.cancel()
        queue.sync { hangUp() }
    }

    public var isLive: Bool { queue.sync { status == "Streaming" } }
    public var orders: [String] { queue.sync { log } }
    /// Someone presses On Air or Off on the encoder itself.
    public func panel(live: Bool) { queue.sync { order(live) } }
    public func internet(isUp: Bool) {
        queue.sync {
            hasInternet = isUp
            if !isUp, status == "Streaming" { set("Interrupted") }
            if isUp, status == "Interrupted" { set("Streaming") }
        }
    }
    /// The internet can't keep up, so what's waiting to go out piles up.
    public func internet(bufferPercent: Int) { queue.sync { buffer = bufferPercent } }
    public func unplug() { queue.sync { silent = true } }
    public func plugBackIn() { queue.sync { silent = false; hangUp() } }

    // MARK: -

    private func hangUp() {
        clients.values.forEach { $0.connection.cancel() }
        clients.removeAll()
    }

    private func tick(_ dt: Double) {
        if status == "Streaming" { liveFor += dt }
        guard status == "Connecting", hasInternet else { return }
        comingUp -= dt
        if comingUp <= 0 { liveFor = 0; set("Streaming") }
    }

    private func set(_ new: String) {
        status = new
        tellAll("STREAM STATE:\nStatus: \(new)\n\n")
    }

    private func order(_ on: Bool) {
        if on, status == "Idle", !setup.ignoresStart { comingUp = 0.4; set("Connecting") }
        if !on, status != "Idle" { buffer = 0; set("Idle") }
    }

    private func tellAll(_ text: String) {
        guard !silent else { return }
        clients.values.forEach { put(text, to: $0.connection) }
    }

    private func put(_ text: String, to c: NWConnection) {
        c.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
    }

    private var state: String {
        let s = Int(liveFor), live = status == "Streaming"
        let time = String(format: "%02d:%02d:%02d:%02d", s / 86_400, s / 3600 % 24, s / 60 % 60, s % 60)
        return "STREAM STATE:\nStatus: \(status)\nBitrate: \(live ? 5_900_000 : 0)\nDuration: \(live ? time : "00:00:00:00")\nCache Used: \(live ? buffer : 0)\n\n"
    }

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        clients[ObjectIdentifier(c)] = (c, [])
        guard !silent else { return }
        if setup.isRouter { put("PROTOCOL PREAMBLE:\nVersion: 2.8\n\nVIDEOHUB DEVICE:\nDevice present: true\n\n", to: c); return }
        put("""
        PROTOCOL PREAMBLE:
        Version: 1.2

        IDENTITY:
        Model: \(setup.model)
        Label: \(setup.model)
        Unique ID: 00112233445566778899AABBCCDDEEFF

        VERSION:
        Product ID: BE73
        Software Release: 3.5

        STREAM SETTINGS:
        Available Video Modes: Auto, 1080p29.97, 1080p59.94
        Video Mode: Auto
        Current Platform: \(setup.platform)
        Current Server: Primary
        Stream Key: \(Self.secretKey)
        Password: \(Self.secretKey)
        Current URL: rtmp://example.invalid/live


        """, to: c)
        put(state + "END PRELUDE:\n\n", to: c)
        read(c)
    }

    private func read(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, done, error in
            guard let self else { return }
            let id = ObjectIdentifier(c)
            if let data, self.clients[id] != nil {
                self.clients[id]?.pending += data
                while let pending = self.clients[id]?.pending, let end = pending.indices.dropLast().first(where: { pending[$0] == 10 && pending[$0 + 1] == 10 }) {
                    self.clients[id]?.pending.removeSubrange(...(end + 1))
                    if !self.silent { self.answer(String(decoding: pending[..<end], as: UTF8.self), c) }
                }
            }
            if done || error != nil { self.clients[id] = nil; c.cancel() } else { self.read(c) }
        }
    }

    private func answer(_ block: String, _ c: NWConnection) {
        switch block {
        case "STREAM STATE:": put("ACK\n\n" + state, to: c)
        case "STREAM STATE:\nAction: Start", "STREAM STATE:\nAction: Stop":
            let on = block.hasSuffix("Start")
            log.append(on ? "start" : "stop")
            defer { onCommand?("\(on ? "start" : "stop")   → \(status)") }
            if on, setup.refusesStart { put("NACK\n\n", to: c); return }
            put("ACK\n\n", to: c)
            order(on)
        default: put("NACK\n\n", to: c)
        }
    }
}
