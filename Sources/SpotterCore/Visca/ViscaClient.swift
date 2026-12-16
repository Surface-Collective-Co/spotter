import Foundation
import Network

public enum ViscaClientError: Error, Equatable, LocalizedError {
    case timeout
    case notConnected
    case camera(String)

    public var errorDescription: String? {
        switch self {
        case .timeout: return "The camera didn't answer."
        case .notConnected: return "Not connected to the camera."
        case .camera(let s): return "The camera said: \(s)."
        }
    }
}

/// Sends VISCA messages to one camera over UDP and matches up the replies.
/// Messages go one at a time, as the VISCA over IP spec asks.
public actor ViscaClient {
    public let host: String
    public let port: UInt16
    public let framing: ViscaFraming

    private var connection: NWConnection?
    private var sequence: UInt32 = 0
    private var pending: [UInt32: (cont: CheckedContinuation<ViscaReply, Error>, timer: Task<Void, Never>)] = [:]
    private var rawPending: (token: UInt32, asked: [UInt8], cont: CheckedContinuation<ViscaReply, Error>, timer: Task<Void, Never>)?
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var didResetSequence = false
    private var lastResetAttempt = -Double.infinity
    private let queue = DispatchQueue(label: "spotter.visca")

    public init(host: String, port: UInt16 = ViscaIP.defaultPort, framing: ViscaFraming = .sonyHeader) {
        self.host = host
        self.port = port
        self.framing = framing
    }

    deinit { connection?.cancel() }

    public func close() {
        connection?.cancel()
        connection = nil
        failAll(ViscaClientError.notConnected)
    }

    /// Sends a VISCA command or inquiry and returns the camera's first reply
    /// (acknowledge, completion, inquiry data or error).
    @discardableResult
    public func send(_ visca: [UInt8], timeout: TimeInterval = 0.4, tries: Int = 2) async throws -> ViscaReply {
        await acquire()
        defer { release() }
        try ensureConnection()
        let now = ProcessInfo.processInfo.systemUptime
        // Retry a missed reset now and then, not before every command: a camera that never
        // answers it would otherwise add 0.3 s to each follow step.
        if framing == .sonyHeader && !didResetSequence && now - lastResetAttempt >= 5 {
            lastResetAttempt = now
            if (try? await exchange(type: .control, payload: ViscaIP.resetSequencePayload, timeout: 0.3)) != nil {
                didResetSequence = true
                sequence = 0
            }
        }
        let type: ViscaIP.PayloadType = Visca.isInquiry(visca) ? .inquiry : .command
        var lastError: Error = ViscaClientError.timeout
        for _ in 0..<max(1, tries) {  // one retry as a rule: UDP can drop a packet
            do {
                let reply = try await exchange(type: type, payload: visca, timeout: timeout)
                if case .error = reply, let text = reply.errorDescription { throw ViscaClientError.camera(text) }
                return reply
            } catch ViscaClientError.timeout {
                lastError = ViscaClientError.timeout
            }
        }
        throw lastError
    }

    public func panTiltPosition() async throws -> (pan: Int, tilt: Int) {
        guard case .inquiryData(let d) = try await send(Visca.panTiltPositionInquiry()),
              let pt = PTZPosition.parsePanTilt(d) else { throw ViscaClientError.camera("unexpected position answer") }
        return pt
    }

    public func zoomPosition() async throws -> Int {
        guard case .inquiryData(let d) = try await send(Visca.zoomPositionInquiry()),
              let z = PTZPosition.parseZoom(d) else { throw ViscaClientError.camera("unexpected zoom answer") }
        return z
    }

    public func position() async throws -> PTZPosition {
        let pt = try await panTiltPosition()
        let z = try await zoomPosition()
        return PTZPosition(pan: pt.pan, tilt: pt.tilt, zoom: z)
    }

    // MARK: - Internals

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    private func ensureConnection() throws {
        if let c = connection, c.state != .cancelled { return }
        guard let p = NWEndpoint.Port(rawValue: port) else { throw ViscaClientError.notConnected }
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .udp)
        connection = c
        c.stateUpdateHandler = { [weak self] state in
            if case .failed = state { Task { await self?.connectionFailed() } }
        }
        c.start(queue: queue)
        receiveLoop(c)
    }

    private func connectionFailed() {
        connection?.cancel()
        connection = nil
        didResetSequence = false
        failAll(ViscaClientError.notConnected)
    }

    private nonisolated func receiveLoop(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            if let data, !data.isEmpty { Task { await self?.handle([UInt8](data)) } }
            if error == nil, c.state != .cancelled { self?.receiveLoop(c) }
        }
    }

    private func exchange(type: ViscaIP.PayloadType, payload: [UInt8], timeout: TimeInterval) async throws -> ViscaReply {
        guard let c = connection else { throw ViscaClientError.notConnected }
        sequence &+= 1
        let seq = sequence
        let bytes: [UInt8]
        switch framing {
        case .sonyHeader: bytes = ViscaIP.encode(.init(type: type, sequence: seq, payload: payload))
        case .raw: bytes = payload
        }
        return try await withCheckedThrowingContinuation { cont in
            let timer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await self?.expire(seq)
            }
            if framing == .raw { rawPending = (seq, payload, cont, timer) } else { pending[seq] = (cont, timer) }
            c.send(content: Data(bytes), completion: .contentProcessed { _ in })
        }
    }

    private func expire(_ seq: UInt32) {
        if framing == .raw {
            if let p = rawPending, p.token == seq {
                rawPending = nil
                p.cont.resume(throwing: ViscaClientError.timeout)
            }
        } else if let entry = pending.removeValue(forKey: seq) {
            entry.cont.resume(throwing: ViscaClientError.timeout)
        }
    }

    private func handle(_ bytes: [UInt8]) {
        switch framing {
        case .raw:
            // Bare messages carry no number to match answers by, and a camera says "done" seconds
            // after a move was accepted. Only take an answer of the kind that was asked for.
            for message in Visca.split(bytes) {
                guard let p = rawPending else { return }
                let reply = ViscaReply(message)
                guard Visca.answers(reply, to: p.asked) else { continue }
                rawPending = nil
                p.timer.cancel()
                p.cont.resume(returning: reply)
            }
        case .sonyHeader:
            guard let m = ViscaIP.decode(bytes), let entry = pending.removeValue(forKey: m.sequence) else { return }
            entry.timer.cancel()
            if m.type == .controlReply {
                entry.cont.resume(returning: .completion(socket: 0))
            } else {
                entry.cont.resume(returning: ViscaReply(m.payload))
            }
        }
    }

    private func failAll(_ error: Error) {
        for (_, entry) in pending {
            entry.timer.cancel()
            entry.cont.resume(throwing: error)
        }
        pending.removeAll()
        rawPending?.timer.cancel()
        rawPending?.cont.resume(throwing: error)
        rawPending = nil
    }
}
