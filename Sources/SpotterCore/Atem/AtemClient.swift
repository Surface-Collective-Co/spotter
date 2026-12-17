import Foundation
import Network

public enum AtemError: Error, Equatable, LocalizedError {
    case unreachable(String)
    case full(String)
    case noSource(String)
    case notAButton(String)
    case noMixEffect(Int)
    case noKey(String)
    case noMacro(Int)
    case busy
    case stillMixing
    case nothingRemembered
    case lookDidNotStick

    public var errorDescription: String? {
        switch self {
        case .unreachable(let host): return "Couldn't reach the ATEM at \(host)."
        case .full(let host): return "The ATEM at \(host) has no room for Spotter. Close another program that's connected to it."
        case .noSource(let s): return "This ATEM has no \(s)."
        case .notAButton(let s): return "An ATEM doesn't know “\(s)”. Choose the button's source again in Setup → Switcher."
        case .noMixEffect(let n): return "This ATEM has no M/E \(n)."
        case .noKey(let name): return "This ATEM has no \(name.lowercased())."
        case .noMacro(let n): return "Macro \(n) is empty on this ATEM."
        case .busy: return "The ATEM is partway through a change. Finish it on the switcher, then try again."
        case .stillMixing: return "That change is still going. Press again once it's done."
        case .nothingRemembered: return "Get the lyrics looking right, then press “Remember how lyrics look now” (Setup → Switcher)."
        case .lookDidNotStick: return "The ATEM didn't keep the lyrics settings. Check the lyrics on the screen."
        }
    }
}

/// What Spotter knows about the ATEM right now, safe to read from anywhere.
public final class AtemLive: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public var connected = false
        /// Why it isn't connected, once that's known.
        public var problem: String?
        public var state = AtemState()
        /// Keys Spotter is fading now, and where they'll end up.
        var fading: [Int: Bool] = [:]
        /// Its main sound, once it has said something about it.
        public var sound: SoundReport?

        public func isBlack(me: Int) -> Bool { state.black.contains(me - 1) }
        public func isKeyOn(_ n: Int, me: Int) -> Bool { fading[n] ?? state.isKeyOn(n, me: me) }
        public func isFading(_ n: Int) -> Bool { fading[n] != nil }

        /// Its own recorder, said the way any recorder's is.
        public var recorder: RecorderReport {
            var r = RecorderReport()
            r.connected = connected
            r.problem = problem
            r.model = state.model
            r.isRecording = state.recorder?.isRecording ?? false
            r.secondsLeft = state.recorder?.secondsLeft
            r.fault = state.recorder == nil && connected ? .cantRecord : state.recorder?.fault
            return r
        }

        public var stream: StreamReport {
            var s = state.stream ?? StreamReport()
            s.connected = connected
            s.canStream = state.stream != nil || !connected
            return s
        }
    }
    private let lock = NSLock()
    private var value = Snapshot()
    public var now: Snapshot { lock.withLock { value } }
    func update(_ change: (inout Snapshot) -> Void) { lock.withLock { change(&value) } }
}

/// Stays connected to an ATEM, keeps track of what it's doing, and asks it for changes.
/// Its tally goes to the same board a Ross's does, so the rest of Spotter can't tell them apart.
public actor AtemClient: SwitcherLink {
    public let host: String
    public let port: UInt16
    public nonisolated let live = AtemLive()
    private let me: Int
    private let board: TallyBoard

    private enum Phase { case idle, greeting, syncing, ready }
    private var phase = Phase.idle
    private var connection: NWConnection?
    private var session: UInt16 = 0
    private var lastHeard = 0.0
    private var greetedAt = 0.0
    private var attempts = 0
    private var ticker: Task<Void, Never>?
    private var closed = false
    private var state = AtemState()
    private var wantsSound = false
    public private(set) var lastError: String?

    private var lastReceived = 0
    /// Packets that came before the one ahead of them.
    private var early: [Int: [UInt8]] = [:]
    private struct Sent { var packet: AtemPacket; var at: Double; var tries = 1 }
    private var inFlight: [Sent] = []
    private var nextID = 1
    private var acks: [Int: CheckedContinuation<Void, Error>] = [:]

    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// An upstream key borrowed the main mix: what to put back once it's done.
    private struct Borrowed { var selection: Int; var style: Int; var rate: Int }
    private var borrowed: Borrowed?

    static let silence = 5.0, resendAfter = 0.1, mostTries = 20
    private let queue = DispatchQueue(label: "spotter.atem")

    public init(host: String, port: UInt16 = AtemPacket.defaultPort, me: Int = 1, board: TallyBoard = TallyBoard(inputs: SwitcherMake.atem.inputs)) {
        self.host = host
        self.port = port
        self.me = me - 1
        self.board = board
    }

    deinit { connection?.cancel(); ticker?.cancel() }

    /// Connects, and keeps reconnecting until `close`.
    public func start() {
        guard ticker == nil, !closed else { return }
        greet()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(25))
                guard let self else { return }
                await self.tick()
            }
        }
    }

    /// Lets a key's fade finish first: closing halfway would leave the panel's next transition
    /// set to the key instead of the picture.
    public func close() async {
        closed = true
        if phase == .ready, borrowed != nil {
            await acquire()
            _ = await wait(upTo: 3, until: { $0.mes[self.me]?.inTransition != true })
            await giveBackTheMix()
            release()
        }
        ticker?.cancel()
        ticker = nil
        drop()
        phase = .idle
    }

    // MARK: - What the app asks for

    public func send(_ actions: [SwitcherAction]) async throws {
        guard !actions.isEmpty else { return }
        await acquire()
        var handedOver = false
        defer { if !handedOver { release() } }
        do {
            try await waitUntilReady()
            for action in actions {
                // A fade of an upstream key goes on after this returns and keeps its turn until
                // it's done, so a camera change asked for meanwhile waits instead of getting lost.
                if handedOver { await acquire(); handedOver = false }
                handedOver = try await perform(action)
            }
            lastError = nil
        } catch {
            if error is CancellationError { throw error }
            lastError = (error as? AtemError)?.errorDescription ?? AtemError.unreachable(host).errorDescription
            throw error
        }
    }

    /// True when a fade is still going and will release the turn itself.
    private func perform(_ action: SwitcherAction) async throws -> Bool {
        switch action {
        case .take(let source, let mix):
            let id = try picture(source)
            try await settle()
            guard state.mes[me]?.program != id else { return false }
            // Only the picture changes: a key left chosen for the next transition on the panel
            // would otherwise come on or off with it.
            var commands = [AtemCommand.preview(me: me, source: id),
                            .nextTransition(me: me, style: mix == nil ? nil : 0, selection: 1)]
            if let mix { commands += [.mixRate(me: me, frames: mix.frames), .auto(me: me)] } else { commands.append(.cut(me: me)) }
            try await transmit(commands)
            await seen { $0.mes[self.me].map { $0.program == id || (mix != nil && $0.inTransition) } == true }
        case .preview(let source):
            let id = try picture(source)
            // During a mix this would change the picture that's on its way to the screen.
            try await settle()
            let already = state.mes[me]?.preview == id
            try await transmit([.preview(me: me, source: id)])
            // The ATEM only reports changes, so say again that it's there.
            if already { tellBoard() }
        case .transition(let frames):
            try checkMixEffect()
            // Never saved up for later: once the first change is done, what's next is the old picture.
            guard state.mes[me]?.inTransition != true else { throw AtemError.stillMixing }
            await giveBackTheMix()
            guard let before = state.mes[me] else { return false }
            if let frames {
                try await transmit([.mixRate(me: me, frames: frames), .auto(me: me)])
                await seen { $0.mes[self.me].map { $0.inTransition || $0.program != before.program } == true }
            } else {
                try await transmit([.cut(me: me)])
                if before.program != before.preview { await seen { $0.mes[self.me] != before } }
            }
        case .fadeToBlack:
            try checkMixEffect()
            try await transmit([.fadeToBlack(me: me)])
        case .key(let n, let on, let frames):
            return try await setKey(n, on: on, frames: frames)
        case .run(let source):
            switch AtemButton(source) {
            case .macro(let i):
                guard state.macros[i] != nil else { throw AtemError.noMacro(i + 1) }
                try await transmit([.runMacro(i)])
            case .output(let bus, let id):
                guard bus < state.outputs else { throw AtemError.noSource("output \(bus + 1)") }
                guard state.sources[id] != nil else { throw AtemError.noSource(Self.words(id)) }
                try await transmit([.output(bus, source: id)])
            default: throw AtemError.notAButton(source)
            }
        case .repairRecording: break
        case .repairKey(let repair): try await putBack(repair)
        }
        return false
    }

    // MARK: - Sound

    /// Whether to keep asking for the main sound's level.
    public func listen(_ on: Bool) {
        guard on != wantsSound else { return }
        wantsSound = on
        if phase == .ready { askForSound() }
        if !on { live.update { $0.sound = nil } }
    }

    private func askForSound() {
        guard state.tellsSound else { return }
        let on = wantsSound
        Task { try? await transmit([.soundLevels(on)]) }
    }

    // MARK: - Recording and streaming

    /// Starts or stops the ATEM's own recorder, and returns once it says it has. It doesn't wait
    /// its turn behind a camera change: the two have nothing to do with each other.
    public func record(_ on: Bool) async throws {
        do { try await waitUntilReady() } catch { throw RecorderError.unreachable }
        guard let now = state.recorder else { throw RecorderError.fault(.cantRecord) }
        guard now.isRecording != on else { return }
        do { try await transmit([.record(on)]) } catch { throw RecorderError.unreachable }
        if await wait(upTo: 5, until: { $0.recorder?.isRecording == on }) { return }
        try Task.checkCancellation()
        guard phase == .ready else { throw RecorderError.unreachable }
        if on, let fault = state.recorder?.fault { throw RecorderError.fault(fault) }
        throw on ? RecorderError.didNotStart : .didNotStop
    }

    /// Goes live with whatever the ATEM is set up to stream to, or ends it. Returns once it's on its way.
    public func stream(_ on: Bool) async throws {
        do { try await waitUntilReady() } catch { throw RecorderError.unreachable }
        guard state.stream != nil else { throw RecorderError.cantStream }
        let going: (AtemState) -> Bool = { $0.stream?.phase == .live || $0.stream?.phase == .connecting }
        guard going(state) != on else { return }
        do { try await transmit([.stream(on)]) } catch { throw RecorderError.unreachable }
        if await wait(upTo: 5, until: { going($0) == on }) { return }
        try Task.checkCancellation()
        guard phase == .ready else { throw RecorderError.unreachable }
        throw on ? RecorderError.didNotGoLive : .didNotEnd
    }

    private func checkMixEffect() throws {
        guard state.mes[me] != nil else { throw AtemError.noMixEffect(me + 1) }
    }

    private func picture(_ source: String) throws -> Int {
        try checkMixEffect()
        guard case .picture(let id)? = AtemButton(source) else { throw AtemError.notAButton(source) }
        guard state.sources[id]?.canTake == true else { throw AtemError.noSource(Self.words(id)) }
        return id
    }

    private static func words(_ id: Int) -> String {
        (1...40).contains(id) ? "input \(id)" : "source \(AtemButton.picture(id).source)"
    }

    /// Waits for a transition that's going on to finish.
    private func settle() async throws {
        let done = await wait(upTo: 5, until: { $0.mes[self.me]?.inTransition != true })
        try Task.checkCancellation()
        guard done else { throw AtemError.busy }
    }

    /// The ATEM says it has a command before it reports what changed. The next command has to know
    /// about the change, so the turn isn't given up until the report is in (or clearly isn't coming).
    private func seen(_ change: (AtemState) -> Bool) async {
        _ = await wait(upTo: 0.5, until: change)
    }

    private func setKey(_ n: Int, on: Bool, frames: Int) async throws -> Bool {
        guard state.hasKey(n, me: me + 1) else { throw AtemError.noKey(SwitcherMake.atem.keyName(n)) }
        if n > 4 {
            let key = n - 5
            // Let a fade that's going on finish, so "on" is never turned into "the other way".
            _ = await wait(upTo: 3, until: { $0.downstream[key]?.inTransition != true })
            try Task.checkCancellation()
            guard state.downstream[key]?.onAir != on else { return false }
            try await transmit([.downstreamAuto(key: key, on: on, saysWhichWay: state.downstreamSaysWhichWay)])
            await seen { $0.downstream[key].map { $0.inTransition || $0.onAir == on } == true }
            return false
        }
        let key = n - 1
        guard state.mes[me]?.keys[key]?.onAir != on, let mix = state.mes[me] else { return false }
        if mix.inTransition {
            try await transmit([.keyOnAir(me: me, key: key, on: on)])
            await seen { $0.mes[self.me]?.keys[key]?.onAir == on }
            return false
        }
        // An upstream key has no fade of its own: let the main mix change only the key.
        let length = max(1, min(30, frames))
        // Still holding it from an earlier fade: what that one found is what goes back.
        borrowed = borrowed ?? Borrowed(selection: mix.nextSelection, style: mix.nextStyle, rate: mix.mixRate)
        live.update { $0.fading[n] = on }
        do {
            try await transmit([.nextTransition(me: me, style: 0, selection: 2 << key), .mixRate(me: me, frames: length), .auto(me: me)])
        } catch {
            live.update { $0.fading[n] = nil }
            throw error
        }
        Task { await self.finishFade(n, on: on, frames: length) }
        return true
    }

    private func finishFade(_ n: Int, on: Bool, frames: Int) async {
        defer {
            live.update { $0.fading[n] = nil }
            release()
        }
        _ = await wait(upTo: 0.5, until: { $0.mes[self.me]?.inTransition == true })
        _ = await wait(upTo: Double(frames) / 24 + 1.5, until: { $0.mes[self.me]?.inTransition != true })
        await giveBackTheMix()
        if phase == .ready, state.isKeyOn(n, me: me + 1) != on {
            try? await transmit([.keyOnAir(me: me, key: n - 1, on: on)])
        }
    }

    /// Puts the next transition back the way it was before a key borrowed it. If the connection
    /// drops first, or someone is in the middle of a change, `tick` tries again later.
    private func giveBackTheMix() async {
        guard phase == .ready, let b = borrowed, state.mes[me]?.inTransition != true else { return }
        if (try? await transmit([.nextTransition(me: me, style: b.style, selection: b.selection), .mixRate(me: me, frames: b.rate)])) != nil {
            borrowed = nil
            await seen { $0.mes[self.me].map { $0.nextSelection == b.selection && $0.nextStyle == b.style && $0.mixRate == b.rate } == true }
        }
    }

    private func putBack(_ repair: KeyRepairConfig) async throws {
        guard let wanted = repair.atemLook else { throw AtemError.nothingRemembered }
        let n = repair.key
        guard let now = state.look(n, me: me + 1) else { throw AtemError.noKey(SwitcherMake.atem.keyName(n)) }
        let commands = wanted.commands(from: now, me: me, key: n)
        guard !commands.isEmpty else { return }
        try await transmit(commands)
        guard await wait(upTo: 1, until: { $0.look(n, me: self.me + 1).map { wanted.commands(from: $0, me: self.me, key: n).isEmpty } == true })
        else {
            try Task.checkCancellation()
            throw AtemError.lookDidNotStick
        }
    }

    // MARK: - Taking turns and waiting

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    private func wait(upTo seconds: Double, until done: (AtemState) -> Bool) async -> Bool {
        let giveUp = Self.clock + seconds
        while !done(state) {
            guard Self.clock < giveUp, phase == .ready, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return true
    }

    private func waitUntilReady() async throws {
        let giveUp = Self.clock + 3
        // Whatever was still waiting its turn was meant for the switcher that was just let go.
        guard !closed else { throw AtemError.unreachable(host) }
        while phase != .ready {
            try Task.checkCancellation()
            guard !closed, ticker != nil, Self.clock < giveUp else { throw live.now.problem == AtemError.full(host).errorDescription ? AtemError.full(host) : .unreachable(host) }
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    // MARK: - The connection

    private static var clock: Double { ProcessInfo.processInfo.systemUptime }

    private func greet() {
        drop()
        guard let p = NWEndpoint.Port(rawValue: port), !host.isEmpty else { return }
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .udp)
        connection = c
        phase = .greeting
        session = UInt16.random(in: 1...0x7fff)
        greetedAt = Self.clock
        attempts += 1
        c.start(queue: queue)
        receiveLoop(c)
        put(.hello(session: session))
    }

    /// Forgets the connection and everything that was waiting on it.
    private func drop() {
        connection?.cancel()
        connection = nil
        early.removeAll()
        inFlight.removeAll()
        nextID = 1
        lastReceived = 0
        let waiting = acks.values
        acks.removeAll()
        waiting.forEach { $0.resume(throwing: AtemError.unreachable(host)) }
        board.lost()
        live.update { $0.connected = false; $0.sound = nil }
    }

    private func lose(_ problem: AtemError) {
        drop()
        phase = .idle
        greetedAt = Self.clock
        live.update { $0.problem = problem.errorDescription }
    }

    private func tick() {
        let now = Self.clock
        switch phase {
        case .idle:
            // Quickly at first, then every few seconds.
            if now - greetedAt >= min(5, Double(max(1, attempts))) { greet() }
        case .greeting:
            if now - greetedAt >= 1.5 { lose(.unreachable(host)) }
        case .syncing, .ready:
            // Nothing after the hello: the switcher may not have heard that Spotter did.
            if now - lastHeard >= (phase == .syncing ? 1.5 : Self.silence) { lose(.unreachable(host)); return }
            if phase == .ready, borrowed != nil, !busy, state.mes[me]?.inTransition != true { Task { await self.giveBackLate() } }
            guard let oldest = inFlight.first, now - oldest.at >= Self.resendAfter else { return }
            if oldest.tries >= Self.mostTries { lose(.unreachable(host)) } else { resend(from: oldest.packet.id) }
        }
    }

    private nonisolated func receiveLoop(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            if let data, let packet = AtemPacket([UInt8](data)) { Task { await self?.handle(packet, from: c) } }
            if error == nil, c.state != .cancelled { self?.receiveLoop(c) }
        }
    }

    private func put(_ p: AtemPacket) {
        connection?.send(content: Data(p.bytes), completion: .contentProcessed { _ in })
    }

    private func handle(_ p: AtemPacket, from c: NWConnection) async {
        guard connection === c else { return }
        lastHeard = Self.clock
        if p.flags.contains(.hello) {
            guard phase == .greeting else { return }
            if AtemPacket.refuses(p.payload) { lose(.full(host)); return }
            phase = .syncing
            state = AtemState()
            lastReceived = p.id
            put(AtemPacket(flags: .ack, session: session, ackID: p.id))
            return
        }
        guard phase == .syncing || phase == .ready else { return }
        // The switcher gives out its own session number after the hello.
        session = p.session
        board.heard(if: phase == .ready)
        if p.flags.contains(.ack) { acknowledged(through: p.ackID) }
        if p.flags.contains(.resendRequest) { resend(from: p.resendFrom) }
        guard p.flags.contains(.wantsAck) else { return }
        let ahead = AtemPacket.distance(from: lastReceived, to: p.id)
        if ahead == 1 {
            take(p.id, p.payload)
            while let next = early.removeValue(forKey: (lastReceived + 1) % AtemPacket.idCount) {
                take((lastReceived + 1) % AtemPacket.idCount, next)
            }
        } else if ahead > 1, ahead <= 256 {
            early[p.id] = p.payload
        }
        // Says how far Spotter has got; the switcher sends the rest again.
        put(AtemPacket(flags: .ack, session: session, ackID: lastReceived))
    }

    private func take(_ id: Int, _ payload: [UInt8]) {
        lastReceived = id
        guard !payload.isEmpty else { return }
        let commands = AtemCommand.split(payload)
        if let last = commands.last(where: { $0.name == "FDLv" && $0.data.count >= 24 }) {
            // Hundredths of a decibel, left and right, after the main fader.
            let level = Double(max(last.data.i16(20), last.data.i16(22))) / 100
            let now = Self.clock
            live.update {
                var sound = $0.sound ?? SoundReport(level: level, heardAt: nil, at: now)
                sound.hear(level, now: now)
                $0.sound = sound
            }
        }
        // Levels come many times a second and change nothing else.
        if commands.allSatisfy({ ["FDLv", "FMLv"].contains($0.name) }) { return }
        commands.forEach { state.apply($0) }
        let current = state
        live.update { $0.state = current }
        if phase == .syncing, state.isComplete {
            phase = .ready
            attempts = 0
            lastError = nil
            live.update { $0.connected = true; $0.problem = nil }
            tellBoard()
            if wantsSound { askForSound() }
        } else if phase == .ready, commands.contains(where: { ["TlSr", "PrgI", "PrvI", "InPr"].contains($0.name) }) {
            tellBoard()
        }
    }

    private func giveBackLate() async {
        await acquire()
        defer { release() }
        await giveBackTheMix()
    }

    private func tellBoard() {
        guard phase == .ready else { return }
        // The chosen M/E's own program counts as live too, whatever the main output shows.
        let mix = state.mes[me]
        let program = state.onProgram.union(mix.map { [$0.program] } ?? [])
        board.replace(state.sources.map { id, s in
            TallyEntry(address: id, program: program.contains(id), preview: mix?.preview == id, label: s.name)
        })
    }

    // MARK: - Sending so that it arrives

    /// Sends commands together and waits until the switcher says it has them.
    private func transmit(_ commands: [AtemCommand]) async throws {
        guard phase == .ready, connection != nil else { throw AtemError.unreachable(host) }
        let id = nextID
        nextID = (nextID + 1) % AtemPacket.idCount
        let p = AtemPacket(flags: .wantsAck, session: session, id: id, payload: commands.flatMap(\.bytes))
        inFlight.append(Sent(packet: p, at: Self.clock))
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            acks[id] = cont
            put(p)
        }
    }

    private func acknowledged(through id: Int) {
        while let first = inFlight.first, AtemPacket.distance(from: first.packet.id, to: id) < AtemPacket.idCount / 2 {
            inFlight.removeFirst()
            acks.removeValue(forKey: first.packet.id)?.resume()
        }
    }

    /// Sends everything from this packet on again, in order.
    private func resend(from id: Int) {
        guard let start = inFlight.firstIndex(where: { $0.packet.id == id }) else { return }
        for i in start..<inFlight.count {
            inFlight[i].at = Self.clock
            inFlight[i].tries += 1
            var p = inFlight[i].packet
            p.flags.insert(.resent)
            p.session = session
            put(p)
        }
    }
}

/// Asks one address whether an ATEM is there.
public protocol AtemProber: Sendable {
    func isAtem(host: String, timeoutMs: Int) async -> Bool
}

/// Says hello the way a client does, and listens for an ATEM's answer.
public struct NWAtemProber: AtemProber {
    let port: UInt16
    public init(port: UInt16 = AtemPacket.defaultPort) { self.port = port }

    public func isAtem(host: String, timeoutMs: Int) async -> Bool {
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .udp)
        let queue = DispatchQueue(label: "spotter.atemprobe")
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let once = OnceFlag()
            @Sendable func finish(_ v: Bool) {
                guard once.take() else { return }
                c.cancel()
                cont.resume(returning: v)
            }
            c.receiveMessage { data, _, _, _ in
                finish(data.flatMap { AtemPacket([UInt8]($0)) }?.flags.contains(.hello) == true)
            }
            c.start(queue: queue)
            c.send(content: Data(AtemPacket.hello(session: .random(in: 1...0x7fff)).bytes), completion: .contentProcessed { _ in })
            queue.asyncAfter(deadline: .now() + .milliseconds(timeoutMs)) { finish(false) }
        }
    }
}
