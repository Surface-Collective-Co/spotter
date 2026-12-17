import Foundation
import Network

/// One source's tally as the switcher reports it.
public struct TallyEntry: Equatable, Sendable {
    public var address: Int
    public var program: Bool
    public var preview: Bool
    public var label: String

    public init(address: Int, program: Bool, preview: Bool, label: String) {
        self.address = address; self.program = program; self.preview = preview; self.label = label
    }
}

/// TSL UMD 3.1 messages: 18 bytes each.
/// Byte 0 = 0x80 + address, byte 1 = control (bit 0 tally 1, bit 1 tally 2, ...),
/// bytes 2...17 = 16 characters of label. Ross Carbonite uses tally 1 for preview and
/// tally 2 for program, and the address is the switcher's source ID (1-24 = inputs 1-24).
public enum TSL31 {
    public static let messageLength = 18
    public static let defaultPort: UInt16 = 5727

    public static func parse(_ m: [UInt8]) -> TallyEntry? {
        guard m.count >= messageLength, m[0] & 0x80 != 0, m[1] & 0x80 == 0 else { return nil }
        let control = m[1]
        let labelBytes = m[2..<18].map { $0 >= 0x20 && $0 < 0x7F ? $0 : 0x20 }
        let label = String(decoding: labelBytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return TallyEntry(address: Int(m[0] & 0x7F), program: control & 0x02 != 0, preview: control & 0x01 != 0, label: label)
    }

    public static func encode(_ e: TallyEntry) -> [UInt8] {
        var b: [UInt8] = [0x80 | UInt8(min(126, max(0, e.address))),
                          (e.program ? 0x02 : 0) | (e.preview ? 0x01 : 0) | 0x30]
        var label = Array(e.label.utf8.prefix(16))
        while label.count < 16 { label.append(0x20) }
        b += label
        return b
    }

    /// Pulls whole messages out of a TCP byte stream, resynchronising on the
    /// address byte (the only byte with its top bit set) if anything gets out of step.
    public static func split(_ buffer: inout [UInt8]) -> [TallyEntry] {
        var out: [TallyEntry] = []
        while true {
            if let start = buffer.firstIndex(where: { $0 & 0x80 != 0 }), start > 0 { buffer.removeFirst(start) }
            guard buffer.count >= messageLength else { break }
            if buffer[0] & 0x80 == 0 { buffer.removeAll(); break }
            if let e = parse(Array(buffer[0..<messageLength])) {
                out.append(e)
                buffer.removeFirst(messageLength)
            } else {
                buffer.removeFirst()
            }
        }
        return out
    }
}

/// Live tally from the switcher: which sources are on program and preview.
public final class TallyBoard: @unchecked Sendable {
    private var entries: [Int: TallyEntry] = [:]
    private var reportedAt: [Int: Double] = [:]
    private var lastHeard = Date.distantPast
    private let lock = NSLock()
    /// The numbers that are real inputs on this switcher; others are its own sources.
    private let inputs: ClosedRange<Int>

    public init(inputs: ClosedRange<Int> = SwitcherMake.ross.inputs) { self.inputs = inputs }

    /// Everything a switcher that reports itself (ATEM) says at once.
    public func replace(_ all: [TallyEntry]) {
        let now = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        lock.withLock {
            entries = Dictionary(all.map { ($0.address, $0) }, uniquingKeysWith: { $1 })
            reportedAt = entries.mapValues { _ in uptime }
            lastHeard = now
        }
    }

    /// The switcher is still there and nothing changed.
    func heard(if ready: Bool) { if ready { lock.withLock { lastHeard = Date() } } }
    /// The connection is gone: what it said last no longer counts.
    func lost() { lock.withLock { lastHeard = .distantPast } }

    public func apply(_ e: TallyEntry) {
        let now = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        lock.withLock {
            entries[e.address] = e
            reportedAt[e.address] = uptime
            lastHeard = now
        }
    }

    public func isOnProgram(input: Int) -> Bool { lock.withLock { entries[input]?.program ?? false } }
    /// Whether this input is on program, or nil if the switcher hasn't said anything about it.
    public func programState(input: Int) -> Bool? { lock.withLock { entries[input]?.program } }
    public func isOnPreview(input: Int) -> Bool { lock.withLock { entries[input]?.preview ?? false } }
    public func label(input: Int) -> String? { lock.withLock { entries[input]?.label } }

    /// True when tally arrived recently. Carbonite resends every source at least once a minute.
    public func isReceiving(within seconds: TimeInterval = 75) -> Bool {
        lock.withLock { Date().timeIntervalSince(lastHeard) < seconds }
    }

    public var programInputs: [Int] {
        lock.withLock { entries.values.filter { $0.program && inputs.contains($0.address) }.map(\.address).sorted() }
    }

    public func hasReportedPreview(input: Int, since started: Double) -> Bool {
        lock.withLock { entries[input]?.preview == true && (reportedAt[input] ?? 0) >= started }
    }

    public var previewInputs: [Int] {
        lock.withLock { entries.values.filter { $0.preview && inputs.contains($0.address) }.map(\.address).sorted() }
    }

    /// All switcher inputs that have sent a non-empty name.
    public var discoveredInputs: [(input: Int, label: String)] {
        lock.withLock {
            entries.values
                .filter { inputs.contains($0.address) && !$0.label.isEmpty }
                .sorted { $0.address < $1.address }
                .map { ($0.address, $0.label) }
        }
    }
}

/// Listens for TSL 3.1 tally from the switcher on both UDP and TCP.
public final class TSLListener: @unchecked Sendable {
    public let port: UInt16
    public let board: TallyBoard
    private var udp: NWListener?
    private var tcp: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "spotter.tsl")
    public var onUpdate: (@Sendable (TallyEntry) -> Void)?
    public private(set) var problem: String?

    public init(port: UInt16 = TSL31.defaultPort, board: TallyBoard) {
        self.port = port
        self.board = board
    }

    public func start() {
        guard let p = NWEndpoint.Port(rawValue: port) else { return }
        do {
            let u = try NWListener(using: .udp, on: p)
            u.newConnectionHandler = { [weak self] c in self?.accept(c, stream: false) }
            u.start(queue: queue)
            udp = u
            let t = try NWListener(using: .tcp, on: p)
            t.newConnectionHandler = { [weak self] c in self?.accept(c, stream: true) }
            t.start(queue: queue)
            tcp = t
            problem = nil
        } catch {
            problem = "Couldn't listen for tally on port \(port): \(error.localizedDescription)"
        }
    }

    public func stop() {
        udp?.cancel(); tcp?.cancel()
        udp = nil; tcp = nil
        lock.withLock { connections.values.forEach { $0.cancel() }; connections.removeAll() }
    }

    private func accept(_ c: NWConnection, stream: Bool) {
        let id = ObjectIdentifier(c)
        lock.withLock { connections[id] = c }
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.lock.withLock { _ = self?.connections.removeValue(forKey: id) }
            default: break
            }
        }
        c.start(queue: queue)
        if stream { readStream(c, buffer: []) } else { readDatagrams(c) }
    }

    private func readDatagrams(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            if let data {
                var buf = [UInt8](data)
                for e in TSL31.split(&buf) { self?.deliver(e) }
            }
            if error == nil { self?.readDatagrams(c) }
        }
    }

    private func readStream(_ c: NWConnection, buffer: [UInt8]) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, done, error in
            var buf = buffer
            if let data { buf += [UInt8](data) }
            for e in TSL31.split(&buf) { self?.deliver(e) }
            if !done, error == nil { self?.readStream(c, buffer: buf) } else { c.cancel() }
        }
    }

    private func deliver(_ e: TallyEntry) {
        board.apply(e)
        onUpdate?(e)
    }
}
