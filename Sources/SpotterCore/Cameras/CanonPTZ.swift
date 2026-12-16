import Foundation

/// A Canon camera, steered over its XC protocol. Canon takes real speeds (hundredths of a degree
/// per second), so it's asked for the speeds following was tuned on. Like `ViscaPTZ`, only the
/// newest wish is sent once the previous request has been answered.
public final class CanonPTZ: PTZControl, @unchecked Sendable {
    /// Signed speeds. Pan and tilt in units per second; zoom -1...1.
    struct Motion: Equatable, Sendable {
        var pan = 0.0, tilt = 0.0, zoom = 0.0
        static let still = Motion()
    }

    public let client: CanonClient
    public let maxPanSpeed: Int
    public let maxTiltSpeed: Int
    public let invertPan: Bool
    public let invertTilt: Bool

    private let lock = NSLock()
    private var wanted = Motion.still
    /// What the camera was last told, or nil when that isn't certain.
    private var sent: Motion?
    private var pumping = false
    private var generation: UInt64 = 0
    private var problem: String?

    public init(client: CanonClient, maxPanSpeed: Int = 0x18, maxTiltSpeed: Int = 0x14,
                invertPan: Bool = false, invertTilt: Bool = false) {
        self.client = client
        self.maxPanSpeed = maxPanSpeed
        self.maxTiltSpeed = maxTiltSpeed
        self.invertPan = invertPan
        self.invertTilt = invertTilt
    }

    public var lastError: String? { lock.withLock { problem } }

    // MARK: - Steering

    public func drive(pan: Double, tilt: Double) async {
        let p = steer(.pan, invertPan ? -pan : pan, maxStep: maxPanSpeed)
        let t = steer(.tilt, invertTilt ? -tilt : tilt, maxStep: maxTiltSpeed)
        lock.withLock { wanted.pan = p; wanted.tilt = t }
        await pump()
    }

    private func steer(_ axis: CameraProfile.Axis, _ v: Double, maxStep: Int) -> Double {
        guard abs(v) >= 0.02 else { return 0 }
        let s = CameraProfile.steeringSpeed(axis, v, maxStep: maxStep)
        return v < 0 ? -s : s
    }

    public func zoom(speed: Double) async {
        lock.withLock { wanted.zoom = abs(speed) < 0.02 ? 0 : max(-1, min(1, speed)) }
        await pump()
    }

    /// Pan and tilt steps are played at exactly the speed the profile promises. Canon doesn't
    /// publish how fast its zoom speeds are, so those start from the Marshall's and Moves correct
    /// them from the camera's position.
    public func driveLevels(pan: Int, tilt: Int, zoom: Int) async {
        let p = profile.speed(.pan, level: invertPan ? -pan : pan)
        let t = profile.speed(.tilt, level: invertTilt ? -tilt : tilt)
        // Step 1 is the slowest zoom speed, as on VISCA; kept above 0 because 0 means stop.
        let z = zoom == 0 ? 0 : max(0.001, Double(min(8, abs(zoom)) - 1) / 7) * (zoom < 0 ? -1 : 1)
        lock.withLock { wanted = Motion(pan: p, tilt: t, zoom: z) }
        await pump()
    }

    public func stopAll() async {
        let mine = replaceAll()
        // The answer to a stop can get lost; a camera left turning is worse than asking twice.
        for _ in 0..<3 {
            if await send([("c.1.pan", "stop"), ("c.1.tilt", "stop"), ("c.1.zoom", "stop")]) { return }
            guard lock.withLock({ generation == mine && wanted == .still }) else { return }  // something newer took over
        }
        lock.withLock { if generation == mine && wanted == .still { sent = nil } }
    }

    public func move(to p: PTZPosition, speed: Double) async {
        replaceAll()
        let limits: CanonStatus
        do { limits = try await client.limits() } catch { note(error); return }
        let pan = Self.clamp(CanonStatus.hundredths(Double(p.pan)), limits.panRange)
        let tilt = Self.clamp(CanonStatus.hundredths(Double(p.tilt)), limits.tiltRange)
        let ps = CameraProfile.steeringSpeed(.pan, speed, maxStep: maxPanSpeed)
        let ts = CameraProfile.steeringSpeed(.tilt, speed, maxStep: maxTiltSpeed)
        await send([
            ("c.1.pan.speed.mode.pos", "manual"), ("c.1.pan.speed.pos", "\(Self.clamp(CanonStatus.hundredths(ps), limits.panSpeeds))"),
            ("c.1.tilt.speed.mode.pos", "manual"), ("c.1.tilt.speed.pos", "\(Self.clamp(CanonStatus.hundredths(ts), limits.tiltSpeeds))"),
            ("c.1.zoom.speed.pos", "\(Self.zoomSpeed(max(0.5, speed), limits.zoomSpeeds))"),
            ("c.1.pan", "\(pan)"), ("c.1.tilt", "\(tilt)"), ("c.1.zoom", "\(limits.cameraZoom(p.zoom))"),
        ])
    }

    /// The stop or glide about to go out is the camera's last word: recorded as sent, so a later
    /// "hold still" doesn't send a stop that cuts a glide short.
    @discardableResult
    private func replaceAll() -> UInt64 {
        lock.withLock { generation &+= 1; wanted = .still; sent = .still; return generation }
    }

    public func currentPosition() async -> PTZPosition? { try? await readPosition() }

    public func readPosition() async throws -> PTZPosition { try await client.status().position }

    /// An upside-down camera turns the other way, so its stage position flips too.
    public func stageX(pan: Int) -> Double {
        let x = Double(pan) / Visca.unitsPerDegree / 60.0
        return invertPan ? -x : x
    }

    // MARK: - Sending

    /// Sends whatever changed, until the camera has been told the newest wish.
    private func pump() async {
        let start: Bool = lock.withLock {
            if pumping { return false }
            pumping = true
            return true
        }
        guard start else { return }
        var failures = 0
        while true {
            let (want, had, gen): (Motion, Motion?, UInt64) = lock.withLock { (wanted, sent, generation) }
            if want == had {
                // Checked and let go together, so a wish arriving now starts its own round.
                let finished: Bool = lock.withLock {
                    guard wanted == sent else { return false }
                    pumping = false
                    return true
                }
                if finished { return }
                continue
            }
            let ok: Bool
            if want == .still {
                ok = await send(Self.items(want, since: had))
            } else {
                do { ok = await send(Self.items(want, since: had, limits: try await client.limits())) }
                catch { note(error); ok = false }
            }
            failures = ok ? 0 : failures + 1
            let giveUp: Bool = lock.withLock {
                if generation != gen {
                    // A stop or glide went out meanwhile. If this was a moving drive it may have
                    // reached the camera after the stop, so make sure a fresh stop goes out.
                    if want != .still { sent = nil }
                } else {
                    sent = ok ? want : nil
                }
                // Keep trying to stop. A move is asked for again soon enough if it's still wanted.
                guard failures >= (wanted == .still ? 3 : 1) else { return false }
                pumping = false
                return true
            }
            if giveUp { return }
        }
    }

    /// The request for a change of motion: pan and tilt together, and zoom, only when they changed,
    /// each speed before its direction. "manual" keeps the speed as asked; Canon's own default slows the head down as it
    /// zooms in, which Spotter already does.
    static func items(_ m: Motion, since had: Motion?, limits: CanonStatus = .usual) -> [(String, String)] {
        var out: [(String, String)] = []
        func axis(_ name: String, _ speed: Double, _ range: ClosedRange<Int>, _ down: String, _ up: String) {
            guard speed != 0 else { out.append(("c.1.\(name)", "stop")); return }
            out.append(("c.1.\(name).speed.mode.dir", "manual"))
            out.append(("c.1.\(name).speed.dir", "\(clamp(CanonStatus.hundredths(abs(speed)), range))"))
            out.append(("c.1.\(name)", speed < 0 ? down : up))
        }
        if had?.pan != m.pan || had?.tilt != m.tilt {
            axis("pan", m.pan, limits.panSpeeds, "left", "right")
            axis("tilt", m.tilt, limits.tiltSpeeds, "down", "up")
        }
        if had?.zoom != m.zoom {
            if m.zoom == 0 {
                out.append(("c.1.zoom", "stop"))
            } else {
                out.append(("c.1.zoom.speed.dir", "\(zoomSpeed(m.zoom, limits.zoomSpeeds))"))
                out.append(("c.1.zoom", m.zoom < 0 ? "wide" : "tele"))
            }
        }
        return out
    }

    /// 0...1 onto the camera's zoom speeds, rounding down so a slow zoom stays slow.
    static func zoomSpeed(_ v: Double, _ range: ClosedRange<Int>) -> Int {
        clamp(range.lowerBound + Int(min(1, abs(v)) * Double(range.upperBound - range.lowerBound)), range)
    }

    private static func clamp(_ v: Int, _ range: ClosedRange<Int>) -> Int { max(range.lowerBound, min(range.upperBound, v)) }

    @discardableResult
    private func send(_ items: [(String, String)]) async -> Bool {
        do {
            try await client.control(items)
            lock.withLock { problem = nil }
            return true
        } catch {
            note(error)
            return false
        }
    }

    private func note(_ error: Error) {
        lock.withLock { problem = error.localizedDescription }
    }
}
