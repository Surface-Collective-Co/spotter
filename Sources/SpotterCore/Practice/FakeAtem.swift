import Foundation
import Network

/// A pretend ATEM (about what an ATEM Mini Extreme reports) for the simulator and tests: it
/// answers on UDP, keeps track of its own buses and keys, and takes time to mix and fade.
public final class FakeAtem: @unchecked Sendable {
    public struct Setup: Sendable {
        public var inputs = 4
        public var keys = 4
        public var downstreamKeys = 2
        /// 2.28 and older only know "fade the other way" for downstream keys.
        public var protocolVersion = (major: 2, minor: 30)
        /// Loses every nth packet in each direction (0 = none).
        public var loseEvery = 0
        /// Turns everyone away, as a switcher with too many connections does.
        public var isFull = false
        /// Whether it can record and stream by itself, as a Mini Pro can.
        public var canRecord = true
        /// How long its disk can record for; nil is no disk.
        public var secondsLeft: Int? = 7200
        /// How much faster than real time the disk fills up.
        public var speed = 1.0
        /// Whether it tells its sound levels, as every ATEM since the Mini does.
        public var tellsSound = true
        public init() {}
    }

    private struct Client {
        var connection: NWConnection
        var session: UInt16
        var nextID = 1
        var lastReceived = 0
        var waiting: [AtemPacket] = []
        var heard = Date()
        var greeted = false
        var wantsSound = false
    }

    private let setup: Setup
    private let queue = DispatchQueue(label: "spotter.fakeatem")
    private var listener: NWListener?
    private var timer: DispatchSourceTimer?
    private var clients: [ObjectIdentifier: Client] = [:]
    private var state = AtemState()
    private var mixLeft = 0.0
    private var fades: [Int: (left: Double, on: Bool)] = [:]
    private var rates: [Int: Int] = [:]
    private var isBlack = false
    private var packetCount = 0
    private var silent = false
    private var log: [String] = []
    private var ticks = 0
    private var diskLeft: Double?
    private var goesLiveIn = 0.0
    private var hasSound = true
    private static let streamsTo = "Pretend Tube"
    private static let secretKey = "not-a-real-stream-key"
    /// Called with each command received and how things stand after it.
    public var onCommand: (@Sendable (String) -> Void)?

    public init(_ setup: Setup = Setup()) {
        self.setup = setup
        state.model = "Pretend ATEM"
        state.version = setup.protocolVersion
        var mix = AtemState.MixEffect(program: 1, preview: 2)
        let usual = AtemKeyLook.Mask(enabled: false, top: 9000, bottom: -9000, left: -16000, right: 16000)
        for k in 0..<setup.keys {
            mix.keys[k] = .init(type: 0, fill: setup.inputs, cut: setup.inputs, mask: usual,
                                luma: .init(premultiplied: false, clip: 100, gain: 800, invert: false),
                                chroma: [1000, 1000, 500, 500, 500, 0, 0, 1000, 0, 0, 0])
        }
        state.mes = [0: mix]
        for k in 0..<setup.downstreamKeys {
            state.downstream[k] = .init(fill: 3010, cut: 3011, mask: usual, luma: .init(premultiplied: true, clip: 500, gain: 700, invert: false))
        }
        state.outputs = 2
        state.macros = [0: "Walk-in", 4: ""]
        for i in 1...setup.inputs { state.sources[i] = .init(name: "Camera \(i)", kind: 0, canTake: true) }
        state.sources[0] = .init(name: "Black", kind: 1, canTake: true)
        state.sources[1000] = .init(name: "Color Bars", kind: 2, canTake: true)
        state.sources[2001] = .init(name: "Color 1", kind: 3, canTake: true)
        state.sources[3010] = .init(name: "Media Player 1", kind: 4, canTake: true)
        state.sources[3011] = .init(name: "Media Player 1 Key", kind: 5, canTake: true)
        state.sources[10010] = .init(name: "Program", kind: 128, canTake: false)
        if setup.canRecord {
            state.recorder = .init(isRecording: false, fault: setup.secondsLeft == nil ? .noDisk : nil)
            state.stream = StreamReport()
            diskLeft = setup.secondsLeft.map(Double.init)
        }
    }

    public func start(port: UInt16 = 0, ready: (@Sendable () -> Void)? = nil) throws {
        let l = try NWListener(using: .udp, on: NWEndpoint.Port(rawValue: port) ?? .any)
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.stateUpdateHandler = { if case .ready = $0 { ready?() } }
        l.start(queue: queue)
        listener = l
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(20))
        t.setEventHandler { [weak self] in self?.tick(0.02) }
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

    // MARK: What a test or a person "at the panel" can see and do

    public var program: Int { queue.sync { state.mes[0]!.program } }
    public var preview: Int { queue.sync { state.mes[0]!.preview } }
    public var nextSelection: Int { queue.sync { state.mes[0]!.nextSelection } }
    public var nextStyle: Int { queue.sync { state.mes[0]!.nextStyle } }
    public var mixRate: Int { queue.sync { state.mes[0]!.mixRate } }
    public var black: Bool { queue.sync { isBlack } }
    public func isKeyOn(_ n: Int) -> Bool { queue.sync { state.isKeyOn(n, me: 1) } }
    public func look(_ n: Int) -> AtemKeyLook? { queue.sync { state.look(n, me: 1) } }
    /// Names of the commands received, oldest first.
    public var received: [String] { queue.sync { log } }
    public func forgetReceived() { queue.sync { log.removeAll() } }

    /// Someone at the panel turns a key on or off at once.
    public func panelKey(_ n: Int, on: Bool) {
        queue.sync {
            if n > 4 { state.downstream[n - 5]?.onAir = on } else { state.mes[0]?.keys[n - 1]?.onAir = on }
            report(keyReports(n) + [tally()])
        }
    }

    /// Someone at the panel spoils how a key looks: the wrong clip, and see-through.
    public func panelSpoilsKey(_ n: Int) {
        queue.sync {
            let wrong = AtemKeyLook.Luma(premultiplied: false, clip: 900, gain: 100, invert: true)
            if n > 4 { state.downstream[n - 5]?.luma = wrong } else { state.mes[0]?.keys[n - 1]?.luma = wrong }
            report(keyReports(n))
        }
    }

    /// Someone at the panel sets up the next transition (bit 0 the picture, bits 1-4 the keys).
    public func panelNextTransition(style: Int, selection: Int) {
        queue.sync {
            state.mes[0]!.nextStyle = style
            state.mes[0]!.nextSelection = selection
            report([transitionSettings()])
        }
    }

    public var isRecording: Bool { queue.sync { state.recorder?.isRecording == true } }
    public var streamPhase: StreamReport.Phase? { queue.sync { state.stream?.phase } }

    /// Someone mutes the sound at the desk, or brings it back.
    public func panel(hasSound on: Bool) { queue.sync { hasSound = on } }

    /// Someone presses REC or STOP on the ATEM itself.
    public func panel(recording: Bool) { queue.sync { setRecording(recording) } }
    /// The internet goes away: the stream drops, and the ATEM tries again until it's back.
    public func internet(isUp: Bool) {
        queue.sync {
            guard let phase = state.stream?.phase, phase != .off else { return }
            state.stream?.phase = isUp ? .live : .connecting
            goesLiveIn = isUp ? 0 : .infinity
            report([streamStatus()])
        }
    }
    /// The stream ends for good, without anyone asking.
    public func streamGivesUp() { queue.sync { state.stream?.phase = .off; report([streamStatus()]) } }
    public func panelTakesDiskOut() { queue.sync { diskLeft = nil; setRecording(false) } }
    public func panel(secondsLeft: Int) { queue.sync { diskLeft = Double(secondsLeft); report([recorderStatus()]) } }

    /// Stops answering, as if the cable came out.
    public func unplug() { queue.sync { silent = true } }
    /// Comes back after a power cut: nobody is connected any more.
    public func plugBackIn() {
        queue.sync {
            silent = false
            clients.values.forEach { $0.connection.cancel() }
            clients.removeAll()
        }
    }

    // MARK: - Time

    private func tick(_ dt: Double) {
        ticks += 1
        if state.mes[0]!.inTransition {
            mixLeft -= dt
            if mixLeft <= 0 { finishTransition() }
        }
        for (k, f) in fades {
            let left = f.left - dt
            fades[k] = left > 0 ? (left, f.on) : nil
            if left <= 0 {
                state.downstream[k]?.inTransition = false
                state.downstream[k]?.onAir = f.on
                report([downstreamState(k), tally()])
            }
        }
        if ticks % 5 == 0, setup.tellsSound, clients.values.contains(where: \.wantsSound) { report([soundLevels()]) }
        if state.recorder?.isRecording == true, let left = diskLeft {
            diskLeft = max(0, left - dt * setup.speed)
            if diskLeft == 0 { setRecording(false) } else if ticks % 50 == 0 { report([recorderStatus()]) }
        }
        if state.stream?.phase == .connecting {
            goesLiveIn -= dt
            if goesLiveIn <= 0 { state.stream?.phase = .live; report([streamStatus()]) }
        }
        for (id, client) in clients where client.greeted {
            if Date().timeIntervalSince(client.heard) > 5 {
                client.connection.cancel()
                clients[id] = nil
                continue
            }
            if ticks % 5 == 0 {
                for var p in client.waiting {
                    p.flags.insert(.resent)
                    put(p, to: client.connection)
                }
            }
            // A quiet switcher still checks that everyone is there.
            if ticks % 25 == 0 { queueUp([], for: id) }
        }
    }

    private func setRecording(_ on: Bool) {
        guard state.recorder != nil else { return }
        state.recorder?.isRecording = on && (diskLeft ?? 0) > 0
        state.recorder?.fault = diskLeft == nil ? .noDisk : diskLeft == 0 ? .diskFull : nil
        report([recorderStatus()])
    }

    private func startTransition() {
        guard !state.mes[0]!.inTransition else { return }
        state.mes[0]!.inTransition = true
        mixLeft = Double(state.mes[0]!.mixRate) / 30
        // A key fading on counts as on from the start, one fading off until the end.
        for k in 0..<setup.keys where state.mes[0]!.nextSelection & (2 << k) != 0 && !state.mes[0]!.keys[k]!.onAir {
            state.mes[0]!.keys[k]!.onAir = true
            fadingOn.insert(k)
        }
        report([transitionPosition()] + fadingOn.map(keyOnAir) + [tally()])
    }
    private var fadingOn: Set<Int> = []

    private func finishTransition() {
        let wasMixing = state.mes[0]!.inTransition
        state.mes[0]!.inTransition = false
        let selection = state.mes[0]!.nextSelection
        if selection & 1 != 0 {
            let (p, n) = (state.mes[0]!.program, state.mes[0]!.preview)
            state.mes[0]!.program = n
            state.mes[0]!.preview = p
        }
        for k in 0..<setup.keys where selection & (2 << k) != 0 && !fadingOn.contains(k) {
            state.mes[0]!.keys[k]!.onAir.toggle()
        }
        fadingOn.removeAll()
        report((wasMixing ? [transitionPosition()] : []) + [programInput(), previewInput()] + (0..<setup.keys).map(keyOnAir) + [tally()])
    }

    // MARK: - Commands

    private func run(_ c: AtemCommand) {
        let d = c.data
        let k = d.u8(1), masked = d.u8(2)
        log.append(c.name)
        func mask(_ at: Int, _ enabled: Int) -> AtemKeyLook.Mask {
            .init(enabled: d.u8(enabled) == 1, top: d.i16(at), bottom: d.i16(at + 2), left: d.i16(at + 4), right: d.i16(at + 6))
        }
        switch c.name {
        case "CPvI" where state.sources[d.u16(2)] != nil && d.u16(2) != state.mes[0]!.preview:
            state.mes[0]!.preview = d.u16(2)
            report([previewInput(), tally()])
        case "CPgI" where state.sources[d.u16(2)] != nil:
            state.mes[0]!.program = d.u16(2)
            report([programInput(), tally()])
        case "DCut" where !state.mes[0]!.inTransition: finishTransition()
        case "DAut": startTransition()
        case "CTMx":
            state.mes[0]!.mixRate = d.u8(1)
            report([.init("TMxP", [0, UInt8(d.u8(1)), 0, 0])])
        case "CTTp":
            if d.u8(0) & 1 != 0 { state.mes[0]!.nextStyle = d.u8(2) }
            // Nothing chosen isn't allowed.
            if d.u8(0) & 2 != 0, d.u8(3) != 0 { state.mes[0]!.nextSelection = d.u8(3) }
            report([transitionSettings()])
        case "FtbA":
            isBlack.toggle()
            report([.init("FtbS", [0, isBlack ? 1 : 0, 0, 30])])
        case "CKOn" where state.mes[0]!.keys[k] != nil:
            state.mes[0]!.keys[k]!.onAir = d.u8(2) == 1
            report([keyOnAir(k), tally()])
        case "CKTp" where state.mes[0]!.keys[masked] != nil:
            state.mes[0]!.keys[masked]!.type = d.u8(3)
            report(keyReports(masked + 1))
        case "CKeF" where state.mes[0]!.keys[k] != nil:
            state.mes[0]!.keys[k]!.fill = d.u16(2)
            // A media player brings its own key along.
            if d.u16(2) == 3010 { state.mes[0]!.keys[k]!.cut = 3011 }
            report(keyReports(k + 1) + [tally()])
        case "CKeC" where state.mes[0]!.keys[k] != nil:
            state.mes[0]!.keys[k]!.cut = d.u16(2)
            report(keyReports(k + 1))
        case "CKLm" where state.mes[0]!.keys[masked] != nil:
            state.mes[0]!.keys[masked]!.luma = .init(premultiplied: d.u8(3) == 1, clip: d.u16(4), gain: d.u16(6), invert: d.u8(8) == 1)
            report(keyReports(masked + 1))
        case "CACK" where state.mes[0]!.keys[d.u8(3)] != nil:
            state.mes[0]!.keys[d.u8(3)]!.chroma = (0..<11).map { [5, 6, 8, 9, 10].contains($0) ? d.i16(4 + $0 * 2) : d.u16(4 + $0 * 2) }
            report(keyReports(d.u8(3) + 1))
        case "CKMs" where state.mes[0]!.keys[masked] != nil:
            state.mes[0]!.keys[masked]!.mask = mask(4, 3)
            report(keyReports(masked + 1))
        case "DDsA":
            let says = state.downstreamSaysWhichWay
            let key = says ? k : d.u8(0)
            guard let now = state.downstream[key], !now.inTransition else { break }
            let on = says && d.u8(0) & 1 != 0 ? d.u8(2) == 1 : !now.onAir
            guard on != now.onAir else { break }
            state.downstream[key]!.inTransition = true
            state.downstream[key]!.onAir = true
            fades[key] = (Double(rates[key] ?? 15) / 30, on)
            report([downstreamState(key), tally()])
        case "CDsF" where state.downstream[d.u8(0)] != nil:
            state.downstream[d.u8(0)]!.fill = d.u16(2)
            report(keyReports(d.u8(0) + 5) + [tally()])
        case "CDsC" where state.downstream[d.u8(0)] != nil:
            state.downstream[d.u8(0)]!.cut = d.u16(2)
            report(keyReports(d.u8(0) + 5))
        case "CDsG" where state.downstream[k] != nil:
            state.downstream[k]!.luma = .init(premultiplied: d.u8(2) == 1, clip: d.u16(4), gain: d.u16(6), invert: d.u8(8) == 1)
            report(keyReports(k + 5))
        case "CDsM" where state.downstream[k] != nil:
            state.downstream[k]!.mask = mask(4, 2)
            report(keyReports(k + 5))
        case "SFLN": clients.keys.forEach { clients[$0]?.wantsSound = d.u8(0) == 1 }
        case "RcTM": setRecording(d.u8(0) == 1)
        case "StrR" where state.stream != nil:
            goesLiveIn = 0.4
            state.stream?.phase = d.u8(0) == 1 ? .connecting : .off
            report([streamStatus()])
        default: break
        }
        let m = state.mes[0]!
        let on = (1...8).filter { state.isKeyOn($0, me: 1) }.map(SwitcherMake.atem.keyName)
        onCommand?("\(c.name)   → program \(m.program), preview \(m.preview), on: \(on.isEmpty ? "no keys" : on.joined(separator: ", "))"
            + (state.recorder?.isRecording == true ? ", recording" : "") + (state.stream.map { $0.phase == .off ? "" : ", stream \($0.phase.rawValue)" } ?? ""))
    }

    // MARK: - Reports

    private func programInput() -> AtemCommand { .init("PrgI", [0, 0] + AtemCommand.be(state.mes[0]!.program)) }
    private func previewInput() -> AtemCommand { .init("PrvI", [0, 0] + AtemCommand.be(state.mes[0]!.preview) + [0, 0, 0, 0]) }
    private func transitionPosition() -> AtemCommand {
        let on = state.mes[0]!.inTransition
        return .init("TrPs", [0, on ? 1 : 0, on ? 1 : UInt8(state.mes[0]!.mixRate), 0, 0, 0, 0, 0])
    }
    private func transitionSettings() -> AtemCommand {
        let m = state.mes[0]!
        return .init("TrSS", [0, UInt8(m.nextStyle), UInt8(m.nextSelection), UInt8(m.nextStyle), UInt8(m.nextSelection), 0, 0, 0])
    }
    private func soundLevels() -> AtemCommand {
        // Goes up and down like someone talking.
        let level = hasSound && !isBlack ? -1800 + Int(600 * sin(Double(ticks) / 7)) : -10_000
        return .init("FDLv", [UInt8](repeating: 0, count: 20) + [level, level, level, level].flatMap(AtemCommand.be))
    }
    private func recorderStatus() -> AtemCommand {
        let fault = switch state.recorder?.fault { case .noDisk: 0; case .diskFull: 4; default: 2 }
        let left = diskLeft.map { Int($0) } ?? 0xffff_ffff
        return .init("RTMS", AtemCommand.be(fault | (state.recorder?.isRecording == true ? 1 : 0)) + [0, 0] + AtemCommand.be(left >> 16) + AtemCommand.be(left))
    }
    private func streamStatus() -> AtemCommand {
        let bits = switch state.stream?.phase { case .connecting: 2; case .live: 4; case .stopping: 32; default: 1 }
        return .init("StRS", AtemCommand.be(bits) + [0, 0])
    }
    private func keyOnAir(_ k: Int) -> AtemCommand { .init("KeOn", [0, UInt8(k), state.mes[0]!.keys[k]!.onAir ? 1 : 0, 0]) }
    private func downstreamState(_ k: Int) -> AtemCommand {
        let d = state.downstream[k]!
        return .init("DskS", [UInt8(k), d.onAir ? 1 : 0, d.inTransition ? 1 : 0, d.inTransition ? 1 : 0, d.onAir ? 1 : 0, 15, 0, 0])
    }
    private func bytes(_ m: AtemKeyLook.Mask) -> [UInt8] { [m.top, m.bottom, m.left, m.right].flatMap(AtemCommand.be) }

    private func keyReports(_ n: Int) -> [AtemCommand] {
        if n > 4 {
            guard let d = state.downstream[n - 5] else { return [] }
            let k = UInt8(n - 5)
            return [.init("DskB", [k, 0] + AtemCommand.be(d.fill) + AtemCommand.be(d.cut) + [0, 0]),
                    .init("DskP", [k, 0, 15, d.luma.premultiplied ? 1 : 0] + AtemCommand.be(d.luma.clip) + AtemCommand.be(d.luma.gain)
                          + [d.luma.invert ? 1 : 0, d.mask.enabled ? 1 : 0] + bytes(d.mask) + [0, 0]),
                    downstreamState(n - 5)]
        }
        guard let key = state.mes[0]!.keys[n - 1] else { return [] }
        let k = UInt8(n - 1)
        return [keyOnAir(n - 1),
                .init("KeBP", [0, k, UInt8(key.type), 0, 1, 0] + AtemCommand.be(key.fill) + AtemCommand.be(key.cut)
                      + [key.mask.enabled ? 1 : 0, 0] + bytes(key.mask)),
                .init("KeLm", [0, k, key.luma.premultiplied ? 1 : 0, 0] + AtemCommand.be(key.luma.clip) + AtemCommand.be(key.luma.gain)
                      + [key.luma.invert ? 1 : 0, 0, 0, 0]),
                .init("KACk", [0, k] + (key.chroma ?? []).flatMap(AtemCommand.be))]
    }

    private func tally() -> AtemCommand {
        let m = state.mes[0]!
        var on: Set<Int> = [m.program]
        if m.inTransition, m.nextSelection & 1 != 0 { on.insert(m.preview) }
        for k in m.keys.values where k.onAir { on.formUnion([k.fill, k.cut]) }
        for k in state.downstream.values where k.onAir { on.formUnion([k.fill, k.cut]) }
        let ids = state.sources.keys.sorted()
        return .init("TlSr", AtemCommand.be(ids.count) + ids.flatMap {
            AtemCommand.be($0) + [(on.contains($0) ? 1 : 0) | (m.preview == $0 ? 2 : 0)]
        })
    }

    private func everything() -> [AtemCommand] {
        func padded(_ s: String, _ n: Int) -> [UInt8] { Array((Array(s.utf8) + [UInt8](repeating: 0, count: n)).prefix(n)) }
        var out: [AtemCommand] = [
            .init("_ver", AtemCommand.be(state.version.major) + AtemCommand.be(state.version.minor)),
            .init("_pin", padded(state.model, 40) + [17, 0, 0, 0]),
            .init("_top", [1, UInt8(state.sources.count), UInt8(setup.downstreamKeys), UInt8(state.outputs)] + [UInt8](repeating: 0, count: 24)),
            .init("_MeC", [0, UInt8(setup.keys), 0, 0]),
        ]
        for (id, s) in state.sources.sorted(by: { $0.key < $1.key }) {
            out.append(.init("InPr", AtemCommand.be(id) + padded(s.name, 20) + padded("S\(id)", 4) + [1, 0, 0, 0, 0, 0, UInt8(s.kind), 0, 0x1f, s.canTake ? 1 : 0]))
        }
        out += [programInput(), previewInput(), transitionSettings(), transitionPosition(), .init("TMxP", [0, UInt8(state.mes[0]!.mixRate), 0, 0])]
        out += (0..<setup.keys).flatMap { keyReports($0 + 1) } + (0..<setup.downstreamKeys).flatMap { keyReports($0 + 5) }
        out += [.init("FtbS", [0, isBlack ? 1 : 0, 0, 30])]
        for i in 0..<6 {
            let name = state.macros[i]
            out.append(.init("MPrp", AtemCommand.be(i) + [name == nil ? 0 : 1, 0] + AtemCommand.be(name?.utf8.count ?? 0) + [0, 0] + Array((name ?? "").utf8)))
        }
        if setup.tellsSound { out.append(.init("_FAC", [UInt8(setup.inputs), 1, 0, 0])) }
        if state.recorder != nil {
            out += [.init("SRSU", padded(Self.streamsTo, 64) + padded("rtmp://example.invalid/live", 512) + padded(Self.secretKey, 512) + [UInt8](repeating: 0, count: 8)),
                    streamStatus(), .init("RMSu", padded("Service", 128) + [UInt8](repeating: 0, count: 12)), recorderStatus()]
        }
        return out + [tally(), .init("InCm", [1, 0, 0, 0])]
    }

    // MARK: - The network

    private func accept(_ c: NWConnection) {
        clients[ObjectIdentifier(c)] = Client(connection: c, session: UInt16(0x8000 + clients.count + 1))
        c.start(queue: queue)
        read(c)
    }

    private func read(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            if let data, let p = AtemPacket([UInt8](data)) { self?.handle(p, from: c) }
            if error == nil { self?.read(c) }
        }
    }

    private func isLost() -> Bool {
        packetCount += 1
        return silent || (setup.loseEvery > 0 && packetCount % setup.loseEvery == 0)
    }

    private func put(_ p: AtemPacket, to c: NWConnection) {
        guard !isLost() else { return }
        c.send(content: Data(p.bytes), completion: .contentProcessed { _ in })
    }

    private func report(_ commands: [AtemCommand]) {
        for (id, client) in clients where client.greeted { queueUp(commands, for: id) }
    }

    private func queueUp(_ commands: [AtemCommand], for id: ObjectIdentifier) {
        var chunks: [[UInt8]] = [[]]
        for c in commands {
            if chunks[chunks.count - 1].count + c.bytes.count > AtemPacket.mostPayload { chunks.append([]) }
            chunks[chunks.count - 1] += c.bytes
        }
        for chunk in chunks {
            guard var client = clients[id] else { return }
            let p = AtemPacket(flags: .wantsAck, session: client.session, id: client.nextID, payload: chunk)
            client.nextID = (client.nextID + 1) % AtemPacket.idCount
            client.waiting.append(p)
            clients[id] = client
            put(p, to: client.connection)
        }
    }

    private func handle(_ p: AtemPacket, from c: NWConnection) {
        let id = ObjectIdentifier(c)
        guard !silent, clients[id] != nil, !isLost() else { return }
        clients[id]!.heard = Date()
        if p.flags.contains(.hello) {
            put(AtemPacket(flags: .hello, session: p.session, payload: [setup.isFull ? 3 : 2, 0, 0, 0, 0, 0, 0, 0]), to: c)
            return
        }
        if p.flags.contains(.ack) {
            if !clients[id]!.greeted {
                clients[id]!.greeted = true
                queueUp(everything(), for: id)
                return
            }
            clients[id]!.waiting.removeAll { AtemPacket.distance(from: $0.id, to: p.ackID) < AtemPacket.idCount / 2 }
        }
        guard p.flags.contains(.wantsAck), p.session == clients[id]!.session else { return }
        let expected = (clients[id]!.lastReceived + 1) % AtemPacket.idCount
        if p.id == expected {
            clients[id]!.lastReceived = p.id
            put(AtemPacket(flags: .ack, session: p.session, ackID: p.id), to: c)
            AtemCommand.split(p.payload).forEach(run)
        } else if AtemPacket.distance(from: expected, to: p.id) < AtemPacket.idCount / 2 {
            put(AtemPacket(flags: .resendRequest, session: p.session, resendFrom: expected), to: c)
        } else {
            put(AtemPacket(flags: .ack, session: p.session, ackID: clients[id]!.lastReceived), to: c)
        }
    }
}
