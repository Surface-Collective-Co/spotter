import Foundation
import Network

/// A pretend HyperDeck for the simulator and tests: two disks, a record button, and everything that
/// can go wrong with them.
public final class FakeHyperDeck: @unchecked Sendable {
    public struct Setup: Sendable {
        public var model = "Pretend HyperDeck"
        /// How long each disk can record for, in seconds; nil is an empty slot.
        public var disks: [Int?] = [7200, 3600]
        /// How much faster than real time the disks fill up.
        public var speed = 1.0
        /// Goes on to the next disk when one is full.
        public var carriesOn = true
        /// Turns everyone away, as a recorder with too many connections does.
        public var isFull = false
        /// The REM button is off: it answers questions but takes no orders.
        public var remoteOff = false
        /// Says yes to "record" and then doesn't, as with a disk that won't keep up.
        public var ignoresRecord = false
        public init() {}
    }

    private struct Client {
        var connection: NWConnection
        var pending: [UInt8] = []
        var override = false
    }

    private let setup: Setup
    private let queue = DispatchQueue(label: "spotter.fakehyperdeck")
    private var listener: NWListener?
    private var timer: DispatchSourceTimer?
    private var clients: [ObjectIdentifier: Client] = [:]
    private var disks: [Double?]
    private var slot = 1
    private var status = "preview"
    private var hasPicture = true
    private var silent = false
    private var log: [String] = []
    /// Called with each order received and how things stand after it.
    public var onCommand: (@Sendable (String) -> Void)?

    public init(_ setup: Setup = Setup()) {
        self.setup = setup
        disks = setup.disks.map { $0.map(Double.init) }
        slot = (disks.firstIndex { $0 != nil } ?? 0) + 1
    }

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
        queue.sync {
            clients.values.forEach { $0.connection.cancel() }
            clients.removeAll()
        }
    }

    // MARK: What a test or a person at the recorder can see and do

    public var isRecording: Bool { queue.sync { status == "record" } }
    /// The orders received (not the questions), oldest first.
    public var orders: [String] { queue.sync { log } }
    public func panel(recording: Bool) { queue.sync { status = recording ? "record" : "stopped" } }
    public func panelPlays() { queue.sync { status = "play" } }
    public func panelTakesDisksOut() { queue.sync { disks = disks.map { _ in nil }; if status == "record" { status = "stopped" } } }
    public func panel(hasPicture on: Bool) { queue.sync { hasPicture = on } }
    public func panel(secondsLeft: [Int?]) { queue.sync { disks = secondsLeft.map { $0.map(Double.init) } } }
    /// Stops answering, as if the cable came out. It keeps recording.
    public func unplug() { queue.sync { silent = true } }
    public func plugBackIn() {
        queue.sync {
            silent = false
            clients.values.forEach { $0.connection.cancel() }
            clients.removeAll()
        }
    }

    // MARK: -

    private func tick(_ dt: Double) {
        guard status == "record" else { return }
        let left = (disks[slot - 1] ?? 0) - dt * setup.speed
        disks[slot - 1] = disks[slot - 1] == nil ? nil : max(0, left)
        if left <= 0 {
            // Carries on to the next disk with room, or stops.
            if setup.carriesOn, let next = disks.firstIndex(where: { ($0 ?? 0) > 0 }) { slot = next + 1 } else { status = "stopped" }
        }
    }

    private func accept(_ c: NWConnection) {
        let id = ObjectIdentifier(c)
        c.start(queue: queue)
        guard !silent else { clients[id] = Client(connection: c); return }
        if setup.isFull {
            c.send(content: Data("120 connection failed\r\n".utf8), completion: .contentProcessed { _ in c.cancel() })
            return
        }
        clients[id] = Client(connection: c)
        put(HyperDeckReply(code: 500, text: "connection info", values: ["protocol version": "1.11", "model": setup.model]).lines(["protocol version", "model"]), to: c)
        read(c)
    }

    private func read(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, done, error in
            guard let self else { return }
            let id = ObjectIdentifier(c)
            if let data, var client = self.clients[id] {
                client.pending += data
                var lines: [String] = []
                while let end = client.pending.firstIndex(of: 10) {
                    lines.append(String(decoding: client.pending[..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                    client.pending.removeSubrange(...end)
                }
                self.clients[id] = client
                if !self.silent { for l in lines where !l.isEmpty { self.put(self.answer(l, id), to: c) } }
            }
            if done || error != nil { self.clients[id] = nil; c.cancel() } else { self.read(c) }
        }
    }

    private func put(_ text: String, to c: NWConnection) {
        c.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
    }

    private func slotInfo(_ n: Int) -> String {
        guard disks.indices.contains(n - 1) else { return "102 invalid value\r\n" }
        let left = disks[n - 1]
        return HyperDeckReply(code: 202, text: "slot info", values: [
            "slot id": "\(n)", "status": left == nil ? "empty" : "mounted", "volume name": left == nil ? "" : "Disk \(n)",
            "recording time": "\(Int(left ?? 0))", "video format": "1080p2997", "blocked": "false",
        ]).lines(["slot id", "status", "volume name", "recording time", "video format", "blocked"])
    }

    private func answer(_ line: String, _ id: ObjectIdentifier) -> String {
        let ok = "200 ok\r\n"
        switch line {
        case "ping": return ok
        case "device info":
            return HyperDeckReply(code: 204, text: "device info", values: ["protocol version": "1.11", "model": setup.model, "slot count": "\(disks.count)"])
                .lines(["protocol version", "model", "slot count"])
        case "transport info":
            return HyperDeckReply(code: 208, text: "transport info", values: [
                "status": status, "speed": status == "record" ? "100" : "0", "slot id": "\(slot)", "timecode": "00:00:00:00",
                "input video format": hasPicture ? "1080p2997" : "none",
            ]).lines(["status", "speed", "slot id", "timecode", "input video format"])
        case "slot info": return slotInfo(slot)
        case let l where l.hasPrefix("slot info: slot id: "): return slotInfo(Int(l.dropFirst(20)) ?? 0)
        case "configuration":
            return HyperDeckReply(code: 211, text: "configuration", values: ["video input": "SDI", "usb spill": "\(setup.carriesOn)"]).lines(["video input", "usb spill"])
        default: break
        }
        log.append(line)
        defer { onCommand?("\(line)   → \(status), \(disks.enumerated().map { "disk \($0.offset + 1): \($0.element.map { RecordingWords.timeLeft(Int($0)) } ?? "none")" }.joined(separator: ", "))") }
        if line == "remote: override: true" { clients[id]?.override = true; return ok }
        guard ["record", "stop", "preview: enable: true"].contains(line) else { return "100 syntax error\r\n" }
        guard !setup.remoteOff || clients[id]?.override == true else { return "111 remote control disabled\r\n" }
        switch line {
        case "record":
            guard disks.contains(where: { $0 != nil }) else { return "105 no disk\r\n" }
            guard let next = disks.firstIndex(where: { ($0 ?? 0) > 0 }) else { return "104 disk full\r\n" }
            guard hasPicture else { return "110 no input\r\n" }
            if !setup.ignoresRecord { slot = next + 1; status = "record" }
        case "stop": status = "stopped"
        default: status = "preview"
        }
        return ok
    }
}
