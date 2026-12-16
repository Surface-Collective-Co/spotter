import Foundation
import Network

/// RossTalk command text for Ross Carbonite switchers (TCP port 7788, CR/LF, case sensitive).
/// Source names use Ross's own spelling: `IN:3`, `MS:1`, `BK`, `BG`.
public enum RossTalk {
    public static let defaultPort: UInt16 = 7788

    /// Put a source on the preset (preview) bus.
    public static func preset(me: Int, source: String) -> String { "XPT ME:\(me):PST:\(source)" }
    /// Put a source straight onto program (a hard cut, no transition).
    public static func program(me: Int, source: String) -> String { "XPT ME:\(me):PGM:\(source)" }
    public static func cut(me: Int) -> String { "MECUT ME:\(me)" }
    public static func auto(me: Int) -> String { "MEAUTO ME:\(me)" }
    public static func transitionRate(me: Int, frames: Int) -> String { "TRANSRATE ME:\(me):\(max(0, frames))" }
    public static func transitionDissolve(me: Int) -> String { "TRANSTYPE ME:\(me):DISS" }
    public static func transitionWipe(me: Int) -> String { "TRANSTYPE ME:\(me):WIPE" }
    public static func keyAutoOn(me: Int, key: Int) -> String { "KEYAUTOON ME:\(me):\(key)" }
    public static func keyAutoOff(me: Int, key: Int) -> String { "KEYAUTOOFF ME:\(me):\(key)" }
    public static func keyAutoToggle(me: Int, key: Int) -> String { "KEYAUTO ME:\(me):\(key)" }
    public static func customControl(bank: Int, number: Int) -> String { "CC \(bank):\(String(format: "%02d", number))" }
    /// Memories are numbered bank then register, so memory 19 is bank 1, register 9.
    public static func memory(me: Int, number: Int) -> String { "MEM \(String(format: "%02d", number)):ME:\(me)" }
    public static func keySource(me: Int, key: Int, source: String) -> String { "XPT ME:\(me):KEY:\(key):\(source)" }
    /// NORMAL (the key's own setup), ADDITIVE or FULL.
    public static func keyMode(me: Int, key: Int, mode: String) -> String { "KEYMODE ME:\(me):\(key):\(mode)" }
    public static func aux(bus: Int, source: String) -> String { "XPT AUX:\(bus):\(source)" }
    public static let fadeToBlack = "FTB"

    /// The commands for "show this source": a smooth mix, or a straight cut.
    public static func take(me: Int, source: String, smooth: Bool) -> [String] {
        [preset(me: me, source: source), smooth ? auto(me: me) : cut(me: me)]
    }

    /// Parses special Spotter button sources (`CC:1:01`, `MEM:1:02`, `MEM:2`, `AUX:1:IN:4`).
    /// Returns nil for normal program/preview sources like `IN:1` or `MS:1`.
    public static func specialCommands(for source: String, defaultME: Int) -> [String]? {
        let parts = source.uppercased().split(separator: ":", maxSplits: 2).map(String.init)
        guard let head = parts.first else { return nil }
        switch head {
        case "CC" where parts.count == 3:
            guard let bank = Int(parts[1]), let num = Int(parts[2]) else { return nil }
            return [customControl(bank: bank, number: num)]
        case "MEM" where parts.count == 2:
            guard let num = Int(parts[1]), (0...99).contains(num) else { return nil }
            return [memory(me: defaultME, number: num)]
        case "MEM" where parts.count == 3:
            guard let me = Int(parts[1]), let num = Int(parts[2]), (0...99).contains(num) else { return nil }
            return [memory(me: me, number: num)]
        case "AUX" where parts.count == 3:
            guard let bus = Int(parts[1]), !parts[2].isEmpty else { return nil }
            return [aux(bus: bus, source: parts[2])]
        default:
            return nil
        }
    }

    public static func transitionFrames(for mode: ServiceMode, defaultFrames: Int, modeBased: Bool) -> Int {
        guard modeBased else { return defaultFrames }
        switch mode {
        case .worship, .prayer, .invitation: return max(defaultFrames, 45)
        case .preaching: return min(defaultFrames, 24)
        case .announcements, .manual: return min(defaultFrames, 12)
        }
    }

    /// Ross source spelling for a switcher input number.
    public static func input(_ n: Int) -> String { "IN:\(n)" }

    /// The input number in a source name like `IN:3`, if it is one.
    public static func inputNumber(_ source: String) -> Int? {
        let parts = source.split(separator: ":")
        guard parts.count == 2, parts[0] == "IN" else { return nil }
        return Int(parts[1])
    }
}

/// Keeps a TCP connection to the switcher and sends RossTalk lines.
public actor RossTalkClient {
    public let host: String
    public let port: UInt16
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "spotter.rosstalk")
    public private(set) var isReady = false
    public private(set) var lastError: String?

    public init(host: String, port: UInt16 = RossTalk.defaultPort) {
        self.host = host
        self.port = port
    }

    public func close() {
        connection?.cancel()
        connection = nil
        isReady = false
    }

    public func send(_ lines: [String]) async throws {
        guard !lines.isEmpty else { return }
        guard lines.allSatisfy({ !$0.contains(where: \.isNewline) }) else {
            lastError = "A switcher command contains an invalid line break."
            throw CocoaError(.formatting)
        }
        let c = try await readyConnection()
        let data = Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                c.send(content: data, completion: .contentProcessed { error in
                    if let error { cont.resume(throwing: error) } else { cont.resume() }
                })
            }
        } catch {
            if connection === c { close(); lastError = "Couldn't send the command to the switcher at \(host)." }
            throw error
        }
    }

    public func send(_ line: String) async throws { try await send([line]) }

    private func readyConnection() async throws -> NWConnection {
        if let c = connection, isReady, c.state == .ready { return c }
        connection?.cancel()
        guard let p = NWEndpoint.Port(rawValue: port) else { throw ViscaClientError.notConnected }
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
        connection = c
        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let once = OnceFlag()
                let timeout = DispatchWorkItem {
                    if once.take() {
                        c.cancel()
                        cont.resume(throwing: ViscaClientError.timeout)
                    }
                }
                c.stateUpdateHandler = { state in
                    let result: Result<Void, Error>
                    switch state {
                    case .ready: result = .success(())
                    case .failed(let e), .waiting(let e): result = .failure(e)
                    case .cancelled: result = .failure(ViscaClientError.notConnected)
                    default: return
                    }
                    if once.take() {
                        timeout.cancel()
                        cont.resume(with: result)
                    }
                }
                queue.asyncAfter(deadline: .now() + 3, execute: timeout)
                c.start(queue: queue)
            }
        } catch {
            c.cancel()
            if connection === c {
                connection = nil
                isReady = false
                lastError = "Couldn't reach the switcher at \(host)."
            }
            throw error
        }
        guard connection === c else { throw ViscaClientError.notConnected }
        c.stateUpdateHandler = { [weak self, weak c] state in
            switch state {
            case .failed, .cancelled:
                if let c { Task { await self?.markDown(c) } }
            default: break
            }
        }
        isReady = true
        lastError = nil
        drain(c)
        return c
    }

    /// Ross may print text back (for example after HELP); read and ignore it.
    private nonisolated func drain(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] _, _, done, error in
            if !done, error == nil { self?.drain(c) }
        }
    }

    private func markDown(_ c: NWConnection) {
        if connection === c { close() }
    }
}

/// A thread-safe "only once" switch, for continuations resumed from callbacks.
final class OnceFlag: @unchecked Sendable {
    private var used = false
    private let lock = NSLock()
    func take() -> Bool { lock.withLock { if used { return false }; used = true; return true } }
}
