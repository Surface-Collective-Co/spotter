import Foundation
import Network

/// Answers VISCA over IP like a Marshall (or AViPAS) camera would, steering a `VirtualPTZ`.
/// Used by the camera simulator and by tests.
public final class FakeViscaCamera: @unchecked Sendable {
    public let head: VirtualPTZ
    public let make: CameraMake
    /// Send "done" for each command this long after accepting it, as real heads do.
    public var completionDelay = 0.0
    public private(set) var port: UInt16 = 0
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "spotter.fakevisca")
    private let lock = NSLock()
    private var log: [[UInt8]] = []
    private var connections: [NWConnection] = []

    public init(head: VirtualPTZ, make: CameraMake = .marshall) { self.head = head; self.make = make }

    /// Every VISCA payload received, oldest first.
    public var received: [[UInt8]] { lock.withLock { log } }

    /// Starts listening. Pass 0 to pick any free port; returns the port in use.
    @discardableResult
    public func start(port requested: UInt16 = ViscaIP.defaultPort) throws -> UInt16 {
        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params, on: requested == 0 ? .any : NWEndpoint.Port(rawValue: requested)!)
        let ready = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { state in
            switch state { case .ready, .failed, .cancelled: ready.signal(); default: break }
        }
        l.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            self.lock.withLock { self.connections.append(c) }
            c.start(queue: self.queue)
            self.receive(c)
        }
        l.start(queue: queue)
        _ = ready.wait(timeout: .now() + 2)
        listener = l
        port = l.port?.rawValue ?? requested
        return port
    }

    public func stop() {
        listener?.cancel()
        lock.withLock { connections.forEach { $0.cancel() }; connections.removeAll() }
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data { self.handle([UInt8](data), on: c) }
            if error == nil { self.receive(c) }
        }
    }

    private func handle(_ bytes: [UInt8], on c: NWConnection) {
        let bare = make.framing == .raw
        let decoded = bare ? ViscaIP.Message(type: Visca.isInquiry(bytes) ? .inquiry : .command, sequence: 0, payload: bytes)
                           : ViscaIP.decode(bytes)
        guard let m = decoded, m.payload.first == Visca.header || m.type == .control else { return }
        func reply(_ payload: [UInt8], type: ViscaIP.PayloadType = .reply) {
            c.send(content: Data(bare ? payload : ViscaIP.encode(.init(type: type, sequence: m.sequence, payload: payload))),
                   completion: .contentProcessed { _ in })
        }
        if m.type == .control { reply([0x01], type: .controlReply); return }
        let p = m.payload
        lock.withLock { log.append(p) }
        if m.type == .inquiry {
            let pos = head.position, scale = make.viscaUnitsPerDegree / Visca.unitsPerDegree
            func own(_ units: Int) -> UInt16 { UInt16(bitPattern: Int16(clamping: Int((Double(units) * scale).rounded()))) }
            switch Array(p.dropFirst(1).dropLast()) {
            case [0x09, 0x04, 0x00]: reply([0x90, 0x50, 0x02, 0xFF])
            case [0x09, 0x04, 0x47]: reply([0x90, 0x50] + Visca.nibbles(UInt16(clamping: pos.zoom)) + [0xFF])
            case [0x09, 0x06, 0x12]:
                reply([0x90, 0x50] + Visca.nibbles(own(pos.pan))
                      + Visca.nibbles(own(pos.tilt)) + [0xFF])
            default: reply([0x90, 0x60, 0x02, 0xFF])
            }
            return
        }
        guard apply(p) else { reply([0x90, 0x60, 0x02, 0xFF]); return }
        reply([0x90, 0x41, 0xFF])
        if completionDelay > 0 {
            queue.asyncAfter(deadline: .now() + completionDelay) { reply([0x90, 0x51, 0xFF]) }
        } else {
            reply([0x90, 0x51, 0xFF])
        }
    }

    /// Carries out a command on the pretend head. Returns false if not understood.
    private func apply(_ p: [UInt8]) -> Bool {
        guard p.count >= 5, p.first == 0x81, p.last == 0xFF else { return false }
        let body = Array(p[1..<(p.count - 1)])
        switch Array(body.prefix(3)) {
        case [0x01, 0x06, 0x01] where body.count == 7:  // pan/tilt drive
            // Undo the squared speed curve so the pretend head turns like a real one.
            let ps = (Double(body[3]) / 24).squareRoot(), ts = (Double(body[4]) / 24).squareRoot()
            let pan: Double = body[5] == 0x01 ? -ps : body[5] == 0x02 ? ps : 0
            let tilt: Double = body[6] == 0x01 ? ts : body[6] == 0x02 ? -ts : 0
            head.setDrive(pan: pan, tilt: tilt)
        case [0x01, 0x06, 0x02] where body.count == 13:  // absolute position
            let scale = Visca.unitsPerDegree / make.viscaUnitsPerDegree
            let pan = Int((Double(Int16(bitPattern: Visca.fromNibbles(body[5..<9]))) * scale).rounded())
            let tilt = Int((Double(Int16(bitPattern: Visca.fromNibbles(body[9..<13]))) * scale).rounded())
            head.glidePanTilt(pan: pan, tilt: tilt, speed: Double(body[3]) / 24)
        case [0x01, 0x06, 0x04]:
            head.glidePanTilt(pan: 0, tilt: 0, speed: 0.5)
        case [0x01, 0x04, 0x07] where body.count == 4:
            let v = body[3]
            if v == 0x00 { head.setZoom(speed: 0) }
            else if v & 0xF0 == 0x20 { head.setZoom(speed: Double((v & 0x0F) + 1) / 8) }
            else if v & 0xF0 == 0x30 { head.setZoom(speed: -Double((v & 0x0F) + 1) / 8) }
            else { return false }
        case [0x01, 0x04, 0x47] where body.count >= 7:
            head.glideZoom(Int(Visca.fromNibbles(body[3..<7])), speed: 0.4)
        case [0x01, 0x04, 0x3F], [0x01, 0x00, 0x01]:
            break  // presets and IF_Clear: accepted, nothing to simulate
        default:
            return false
        }
        return true
    }
}
