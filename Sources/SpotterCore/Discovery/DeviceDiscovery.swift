import Foundation
#if canImport(Network)
import Network
#endif

/// A camera, switcher or recorder Spotter found by looking around the local network.
public struct FoundDevice: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case camera, switcher, recorder, encoder }
    public var kind: Kind
    public var host: String
    /// A friendly label, e.g. "Camera at 192.168.1.42".
    public var name: String
    /// Plain words about how it answered, e.g. "answers video on port 8557".
    public var detail: String
    /// For a camera: the control port to try (VISCA over IP).
    public var viscaPort: Int?
    /// For anything but a camera: the control port.
    public var controlPort: Int?
    /// For a switcher: who made it.
    public var switcherMake: SwitcherMake?
    /// For a camera: who made it, when it could be told.
    public var make: CameraMake?

    public var id: String { "\(kind.rawValue)@\(host)" }

    public init(kind: Kind, host: String, name: String, detail: String,
                viscaPort: Int? = nil, controlPort: Int? = nil, make: CameraMake? = nil,
                switcherMake: SwitcherMake? = nil) {
        self.kind = kind; self.host = host; self.name = name; self.detail = detail
        self.viscaPort = viscaPort; self.controlPort = controlPort; self.make = make; self.switcherMake = switcherMake
    }
}

/// Factory logins that ship on devices and that many churches never change. These come straight
/// from the makers' manuals, so they are public knowledge, not secrets. Spotter tries them so it
/// can connect on its own when nothing has been changed.
public enum DefaultCredentials {
    /// Every make's camera logins.
    public static let cameraLogins = CameraMake.allCases.flatMap(\.factoryLogins)

    /// Is this the login a camera ships with (so it should be flagged as still on the factory password)?
    public static func isFactoryCameraLogin(user: String?, password: String?) -> Bool {
        guard let user, let password else { return false }
        return cameraLogins.contains { $0.user == user && $0.password == password }
    }
}

/// Can something answer on this TCP port? Kept behind a protocol so `DeviceScanner` can be tested
/// with a fake network instead of real sockets.
public protocol PortProber: Sendable {
    func answers(host: String, port: UInt16, timeoutMs: Int) async -> Bool
}

/// Looks for cameras and switchers by knocking on the ports they answer on. Pure logic over a
/// `PortProber`, so the network stays out of it and it can be unit-tested.
public struct DeviceScanner: Sendable {
    /// Ports cameras serve RTSP video on: Marshall's own first, then the usual one, which AViPAS
    /// and Canon use too.
    public static let cameraPorts: [UInt16] = [8557, 554, 8554, 8556]
    /// Ross RossTalk control port.
    public static let switcherPort: UInt16 = 7788
    /// VISCA-over-IP control port a found camera will use.
    public static let cameraControlPort = Int(ViscaIP.defaultPort)

    let prober: PortProber
    /// Asks the cameras found what make they are (nil: don't ask).
    let detector: CameraDetector?
    /// Asks each address whether it's an ATEM (nil: don't ask). They don't answer on any TCP port.
    let atem: AtemProber?
    /// Asks each address whether it's a HyperDeck (nil: don't ask).
    let hyperDeck: HyperDeckProber?
    /// Asks each address whether it's a Web Presenter or Streaming Encoder (nil: don't ask).
    let encoder: EncoderProber?
    /// Asks each address whether it's a Blackmagic camera (nil: don't ask). They serve no video to knock on.
    let blackmagicCamera: BlackmagicCameraProber?
    public init(prober: PortProber, detector: CameraDetector? = nil, atem: AtemProber? = nil, hyperDeck: HyperDeckProber? = nil, encoder: EncoderProber? = nil,
                blackmagicCamera: BlackmagicCameraProber? = nil) {
        self.prober = prober; self.detector = detector; self.atem = atem; self.hyperDeck = hyperDeck; self.encoder = encoder
        self.blackmagicCamera = blackmagicCamera
    }

    /// Knocks on every host's camera and switcher ports (bounded so it never floods the network)
    /// and returns what answered, in address order.
    public func scan(hosts: [String], timeoutMs: Int = 500, concurrency: Int = 48) async -> [FoundDevice] {
        struct Probe: Sendable { let host: String; let port: UInt16; let isCamera: Bool }
        var probes: [Probe] = []
        for h in hosts {
            probes.append(Probe(host: h, port: Self.switcherPort, isCamera: false))
            for p in Self.cameraPorts { probes.append(Probe(host: h, port: p, isCamera: true)) }
        }

        var cameraHits: [String: Set<UInt16>] = [:]
        var switcherHits: Set<String> = []
        let prober = self.prober
        let window = max(1, concurrency)
        var i = 0
        while i < probes.count {
            let slice = Array(probes[i ..< min(i + window, probes.count)])
            let answers = await withTaskGroup(of: (Probe, Bool).self) { group -> [(Probe, Bool)] in
                for pr in slice {
                    group.addTask { (pr, await prober.answers(host: pr.host, port: pr.port, timeoutMs: timeoutMs)) }
                }
                var out: [(Probe, Bool)] = []
                for await a in group where a.1 { out.append(a) }
                return out
            }
            for (pr, _) in answers {
                if pr.isCamera { cameraHits[pr.host, default: []].insert(pr.port) }
                else { switcherHits.insert(pr.host) }
            }
            i += window
        }

        var atems: Set<String> = []
        if let atem {
            for start in stride(from: 0, to: hosts.count, by: window) {
                let slice = hosts[start..<min(start + window, hosts.count)]
                atems.formUnion(await withTaskGroup(of: String?.self) { group in
                    for h in slice { group.addTask { await atem.isAtem(host: h, timeoutMs: timeoutMs) ? h : nil } }
                    var out: [String] = []
                    for await h in group { if let h { out.append(h) } }
                    return out
                })
            }
        }

        /// The model at each address that has one.
        func models(_ ask: @escaping @Sendable (String) async -> String?) async -> [String: String] {
            var found: [String: String] = [:]
            for start in stride(from: 0, to: hosts.count, by: window) {
                let slice = hosts[start..<min(start + window, hosts.count)]
                await withTaskGroup(of: (String, String?).self) { group in
                    for h in slice { group.addTask { (h, await ask(h)) } }
                    for await (h, model) in group { found[h] = model }
                }
            }
            return found
        }
        var decks: [String: String] = [:], encoders: [String: String] = [:], blackmagics: [String: String] = [:]
        // Most addresses have nothing at them, so ask alongside the recorders instead of after them.
        async let cameras = models { [blackmagicCamera] host in
            await blackmagicCamera?.isBlackmagicCamera(host: host, timeoutMs: timeoutMs) == true ? "Blackmagic camera" : nil
        }
        if let hyperDeck { decks = await models { await hyperDeck.hyperDeck(host: $0, timeoutMs: timeoutMs) } }
        if let encoder { encoders = await models { await encoder.encoder(host: $0, timeoutMs: timeoutMs) } }
        blackmagics = await cameras

        // Only Marshalls use their own video port; the usual one could be any make.
        var makes: [String: CameraMake] = [:]
        if let detector {
            let unsure = cameraHits.filter { !$0.value.contains(Self.cameraPorts[0]) }.map(\.key)
            makes = await withTaskGroup(of: (String, CameraMake?).self) { group in
                for h in unsure { group.addTask { (h, await detector.make(of: h)) } }
                var out: [String: CameraMake] = [:]
                for await (h, make) in group { out[h] = make }
                return out
            }
        }

        var devices: [FoundDevice] = []
        for h in hosts.sorted(by: Self.byAddress) {
            if let name = blackmagics[h] {
                devices.append(FoundDevice(kind: .camera, host: h, name: "\(name) at \(h)",
                                           detail: "color, brightness and focus; it doesn't turn",
                                           viscaPort: CameraMake.blackmagic.controlPort, make: .blackmagic))
            } else if let ports = cameraHits[h], let best = Self.cameraPorts.first(where: { ports.contains($0) }) {
                let make = makes[h]
                let brand = make.flatMap { $0 == .marshall ? nil : $0.shortName + " camera" }
                devices.append(FoundDevice(kind: .camera, host: h, name: "\(brand ?? "Camera") at \(h)",
                                           detail: "answers video on port \(best)",
                                           viscaPort: make?.controlPort ?? Self.cameraControlPort, make: make))
            }
            if switcherHits.contains(h) {
                devices.append(FoundDevice(kind: .switcher, host: h, name: "Switcher at \(h)",
                                           detail: "answers RossTalk on port \(Self.switcherPort)",
                                           controlPort: Int(Self.switcherPort), switcherMake: .ross))
            } else if atems.contains(h) {
                devices.append(FoundDevice(kind: .switcher, host: h, name: "ATEM switcher at \(h)",
                                           detail: "answers the way a Blackmagic ATEM does",
                                           controlPort: SwitcherMake.atem.defaultPort, switcherMake: .atem))
            }
            if let model = decks[h] {
                devices.append(FoundDevice(kind: .recorder, host: h, name: "\(model) at \(h)",
                                           detail: "answers the way a Blackmagic HyperDeck does",
                                           controlPort: Int(HyperDeckClient.defaultPort)))
            }
            if let model = encoders[h] {
                devices.append(FoundDevice(kind: .encoder, host: h, name: "\(model) at \(h)",
                                           detail: "streams by itself",
                                           controlPort: Int(EncoderClient.defaultPort)))
            }
        }
        return devices
    }

    /// Sorts dotted IPv4 addresses the way a person expects (…2 before …10).
    static func byAddress(_ a: String, _ b: String) -> Bool {
        func parts(_ s: String) -> [Int] { s.split(separator: ".").map { Int($0) ?? 0 } }
        return parts(a).lexicographicallyPrecedes(parts(b))
    }
}

/// Works out which hosts to probe: the Mac's own IPv4 network.
public enum LocalNetwork {
    /// The addresses on the Mac's network to probe (its own left out), a plain-words range, and the
    /// Mac's own address. Capped so a big network can't make the scan huge.
    public static func subnetHosts(max: Int = 512) -> (hosts: [String], range: String, selfIP: String?) {
        guard let (ip, mask) = primaryIPv4() else { return ([], "", nil) }
        let ipN = toUInt32(ip), maskN = toUInt32(mask)
        let prefix = maskN.nonzeroBitCount
        let hostBits = 32 - prefix
        guard hostBits >= 1, hostBits <= 20 else { return ([], "", ip) }   // /12 and smaller only
        let total = UInt32(1) << hostBits
        guard total > 2 else { return ([], "", ip) }
        let network = ipN & maskN
        let usable = min(Int(total) - 2, max)
        var hosts: [String] = []
        hosts.reserveCapacity(usable)
        for k in 1 ... usable {
            let a = network + UInt32(k)
            if a == ipN { continue }
            hosts.append(fromUInt32(a))
        }
        let range = "\(fromUInt32(network + 1)) – \(fromUInt32(network + UInt32(usable)))"
        return (hosts, range, ip)
    }

    static func toUInt32(_ ip: String) -> UInt32 {
        var out: UInt32 = 0
        for part in ip.split(separator: ".") { out = (out << 8) | (UInt32(part) ?? 0) }
        return out
    }
    static func fromUInt32(_ n: UInt32) -> String {
        "\((n >> 24) & 0xff).\((n >> 16) & 0xff).\((n >> 8) & 0xff).\(n & 0xff)"
    }

    /// The Mac's main IPv4 address and netmask (prefers Ethernet/Wi-Fi), or nil if it can't tell.
    static func primaryIPv4() -> (ip: String, mask: String)? {
        #if canImport(Darwin)
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var best: (name: String, ip: String, mask: String)?
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let p = ptr {
            let f = p.pointee
            ptr = f.ifa_next
            guard let addr = f.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let flags = Int32(f.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0, (flags & IFF_RUNNING) != 0 else { continue }
            guard let maskAddr = f.ifa_netmask else { continue }
            let name = String(cString: f.ifa_name)
            let ip = string(from: addr), mask = string(from: maskAddr)
            guard !ip.isEmpty, !mask.isEmpty, ip != "0.0.0.0" else { continue }
            if best == nil || name == "en0" || (name.hasPrefix("en") && best?.name != "en0") {
                best = (name, ip, mask)
            }
        }
        return best.map { ($0.ip, $0.mask) }
        #else
        return nil
        #endif
    }

    #if canImport(Darwin)
    private static func string(from sa: UnsafeMutablePointer<sockaddr>) -> String {
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var a = sockaddr_in()
        memcpy(&a, sa, MemoryLayout<sockaddr_in>.size)
        var addr = a.sin_addr
        guard inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else { return "" }
        return String(cString: buf)
    }
    #endif
}

#if canImport(Network)
/// Real port prober: opens a quick TCP connection and sees if it comes up.
public struct NWPortProber: PortProber {
    public init() {}

    public func answers(host: String, port: UInt16, timeoutMs: Int) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "spotter.probe")
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let settled = OneShot()
            func finish(_ value: Bool) {
                guard settled.fire() else { return }
                conn.cancel()
                cont.resume(returning: value)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled, .waiting: finish(false)
                default: break
                }
            }
            queue.asyncAfter(deadline: .now() + .milliseconds(timeoutMs)) { finish(false) }
            conn.start(queue: queue)
        }
    }
}

/// Lets exactly one caller win a race.
private final class OneShot: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func fire() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
}
#endif
