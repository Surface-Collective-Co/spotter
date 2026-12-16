import Foundation

/// Anything Spotter can steer: a real VISCA camera or the practice (digital) camera.
/// Speeds are normalised: -1...1, where the sign is the direction
/// (pan: negative = left, tilt: negative = down, zoom: negative = wider).
public protocol PTZControl: AnyObject, Sendable {
    func drive(pan: Double, tilt: Double) async
    func zoom(speed: Double) async
    func stopAll() async
    /// Glide to a saved position. `speed` is 0...1.
    func move(to position: PTZPosition, speed: Double) async
    func currentPosition() async -> PTZPosition?
    /// The same, saying what went wrong when the camera can't be read.
    func readPosition() async throws -> PTZPosition
    /// Why the last command didn't get through, in plain words.
    var lastError: String? { get }
    /// Drive at exact speed steps (signed; 0 = stop, ±1 = slowest). Used by Moves, which pick
    /// steps from the camera's measured `profile`.
    func driveLevels(pan: Int, tilt: Int, zoom: Int) async
    /// How fast this head moves at each speed step.
    var profile: CameraProfile { get }
    /// Field of view at this zoom, as a fraction of the widest field of view (1 = fully wide).
    func fieldOfViewFraction(zoom: Int) -> Double
    /// Where the camera is aimed across the stage, in widths of its widest picture.
    /// Used to tell how much a speaker roams, so it only needs to be roughly right.
    func stageX(pan: Int) -> Double
}

public extension PTZControl {
    var profile: CameraProfile { .marshallCV630 }
    var lastError: String? { nil }

    func readPosition() async throws -> PTZPosition {
        guard let p = await currentPosition() else { throw ViscaClientError.timeout }
        return p
    }

    /// Rough optical model for a 25x lens: magnification grows exponentially across
    /// the zoom range. Good enough to scale follow speeds, which close the loop anyway.
    func fieldOfViewFraction(zoom: Int) -> Double {
        let t = Double(max(0, min(Visca.zoomMax, zoom))) / Double(Visca.zoomMax)
        return 1.0 / exp(log(25.0) * t)
    }

    /// A Marshall head turns 160 units per degree; its widest picture is roughly 60° across.
    func stageX(pan: Int) -> Double {
        Double(pan) / Visca.unitsPerDegree / 60.0
    }
}

/// Maps a normalised speed (0...1) onto a VISCA speed step. The curve is squared so
/// that small corrections stay gentle, the way a human operator eases a move.
public func viscaSpeed(_ v: Double, max maxStep: UInt8) -> UInt8 {
    let m = Double(max(1, maxStep))
    let x = max(0, min(1, abs(v)))
    return UInt8(max(1, min(m, (1 + (m - 1) * x * x).rounded())))
}

public func viscaZoomSpeed(_ v: Double) -> UInt8 {
    UInt8(max(0, min(7, (abs(v) * 7).rounded(.down))))
}

/// A real camera, steered over VISCA. Drive requests are coalesced: the newest wish
/// is sent once the previous message has been answered, so a busy control loop never
/// queues up a backlog of stale moves.
public final class ViscaPTZ: PTZControl, @unchecked Sendable {
    public let client: ViscaClient
    public var maxPanSpeed: UInt8
    public var maxTiltSpeed: UInt8
    public var invertPan: Bool
    public var invertTilt: Bool
    public let make: CameraMake

    let pictureMemory = ViscaPictureMemory()
    private let lock = NSLock()
    private var wantedDrive: [UInt8] = Visca.panTiltStop()
    private var wantedZoom: [UInt8] = Visca.zoomStop()
    private var sentDrive: [UInt8]? = nil
    private var sentZoom: [UInt8]? = nil
    private var pumping = false
    private var generation: UInt64 = 0
    public private(set) var lastError: String?
    /// Last time any command reached the camera (used for "commanded motion" checks).
    public private(set) var lastCommandAt = Date.distantPast

    public init(client: ViscaClient, maxPanSpeed: UInt8 = 0x18, maxTiltSpeed: UInt8 = 0x14,
                invertPan: Bool = false, invertTilt: Bool = false, make: CameraMake = .marshall) {
        self.client = client
        self.maxPanSpeed = maxPanSpeed
        self.maxTiltSpeed = maxTiltSpeed
        self.invertPan = invertPan
        self.invertTilt = invertTilt
        self.make = make
    }

    public var profile: CameraProfile { make == .avipas2000 ? .avipas2000 : .marshallCV630 }

    public func drive(pan: Double, tilt: Double) async {
        lock.withLock {
            wantedDrive = Self.driveMessage((invertPan ? -pan : pan, invertTilt ? -tilt : tilt),
                                            maxPan: maxPanSpeed, maxTilt: maxTiltSpeed, make: make)
        }
        await pump()
    }

    public func driveLevels(pan: Int, tilt: Int, zoom: Int) async {
        lock.withLock {
            wantedDrive = Self.levelMessage(pan: invertPan ? -pan : pan, tilt: invertTilt ? -tilt : tilt,
                                            maxPan: maxPanSpeed, maxTilt: maxTiltSpeed)
            wantedZoom = Self.zoomLevelMessage(zoom)
        }
        await pump()
    }

    /// An upside-down camera turns the other way, so its stage position flips too.
    public func stageX(pan: Int) -> Double {
        let x = Double(pan) / Visca.unitsPerDegree / 60.0
        return invertPan ? -x : x
    }

    public func zoom(speed: Double) async {
        lock.withLock { wantedZoom = Self.zoomMessage(speed) }
        await pump()
    }

    public func stopAll() async {
        lock.withLock {
            generation &+= 1
            // The stop / absolute move sent below is now the camera's last command. Record it
            // as sent, so a later "hold still" doesn't send a stop that cuts a glide short.
            wantedDrive = Visca.panTiltStop(); wantedZoom = Visca.zoomStop()
            sentDrive = Visca.panTiltStop(); sentZoom = Visca.zoomStop()
        }
        await sendNoting(Visca.panTiltStop())
        await sendNoting(Visca.zoomStop())
    }

    public func move(to p: PTZPosition, speed: Double) async {
        lock.withLock {
            generation &+= 1
            // The stop / absolute move sent below is now the camera's last command. Record it
            // as sent, so a later "hold still" doesn't send a stop that cuts a glide short.
            wantedDrive = Visca.panTiltStop(); wantedZoom = Visca.zoomStop()
            sentDrive = Visca.panTiltStop(); sentZoom = Visca.zoomStop()
        }
        let ps = Self.step(.pan, speed, max: maxPanSpeed, make: make), ts = Self.step(.tilt, speed, max: maxTiltSpeed, make: make)
        await sendNoting(Visca.absolutePosition(panSpeed: ps, tiltSpeed: ts, pan: p.pan, tilt: p.tilt,
                                                cameraUnitsPerDegree: make.viscaUnitsPerDegree))
        await sendNoting(Visca.zoomDirect(p.zoom))
    }

    public func currentPosition() async -> PTZPosition? {
        try? await readPosition()
    }

    public func readPosition() async throws -> PTZPosition {
        var p = try await client.position()
        let scale = Visca.unitsPerDegree / make.viscaUnitsPerDegree
        if scale != 1 {
            p.pan = Int((Double(p.pan) * scale).rounded())
            p.tilt = Int((Double(p.tilt) * scale).rounded())
        }
        return p
    }

    /// Turns the wanted speeds into VISCA messages and sends only what changed.
    private func pump() async {
        let start: Bool = lock.withLock {
            if pumping { return false }
            pumping = true
            return true
        }
        guard start else { return }
        while true {
            let (drive, zoomMsg, gen): ([UInt8]?, [UInt8]?, UInt64) = lock.withLock {
                let d = wantedDrive, z = wantedZoom
                return (d == sentDrive ? nil : d, z == sentZoom ? nil : z, generation)
            }
            if drive == nil && zoomMsg == nil {
                lock.withLock { pumping = false }
                return
            }
            if let drive {
                await sendNoting(drive)
                // A stop or glide arrived meanwhile: don't record this drive as current, and go
                // round again so whatever was asked for since (e.g. a release) still goes out.
                let stale: Bool = lock.withLock {
                    guard generation == gen else {
                        // If that was a moving drive, it may have reached the camera after the
                        // stop: forget the stop so a fresh one goes out. Safety over a glide.
                        if drive != Visca.panTiltStop() { sentDrive = nil }
                        return true
                    }
                    sentDrive = drive
                    return false
                }
                if stale { continue }
            }
            if let zoomMsg {
                await sendNoting(zoomMsg)
                let stale: Bool = lock.withLock {
                    guard generation == gen else {
                        if zoomMsg != Visca.zoomStop() { sentZoom = nil }
                        return true
                    }
                    sentZoom = zoomMsg
                    return false
                }
                if stale { continue }
            }
        }
    }

    private func sendNoting(_ m: [UInt8]) async {
        do {
            try await client.send(m)
            lock.withLock { lastError = nil; lastCommandAt = Date() }
        } catch {
            lock.withLock { lastError = error.localizedDescription }
        }
    }

    /// The speed step for a normalised speed. AV-2000 steps are spaced very differently from a
    /// Marshall's, so there it's the step that turns at the same real speed.
    static func step(_ axis: CameraProfile.Axis, _ v: Double, max maxStep: UInt8, make: CameraMake) -> UInt8 {
        guard make == .avipas2000 else { return viscaSpeed(v, max: maxStep) }
        let wanted = CameraProfile.steeringSpeed(axis, v, maxStep: Int(maxStep))
        return UInt8(clamping: max(1, CameraProfile.avipas2000Steps.level(axis, for: max(wanted, CameraProfile.avipas2000Steps.slowest(axis)))))
    }

    static func driveMessage(_ d: (pan: Double, tilt: Double), maxPan: UInt8, maxTilt: UInt8, make: CameraMake = .marshall) -> [UInt8] {
        let deadzone = 0.02
        let panDir: Visca.PanDirection = abs(d.pan) < deadzone ? .stop : (d.pan < 0 ? .left : .right)
        let tiltDir: Visca.TiltDirection = abs(d.tilt) < deadzone ? .stop : (d.tilt < 0 ? .down : .up)
        if panDir == .stop && tiltDir == .stop { return Visca.panTiltStop() }
        return Visca.panTiltDrive(panSpeed: step(.pan, d.pan, max: maxPan, make: make), tiltSpeed: step(.tilt, d.tilt, max: maxTilt, make: make),
                                  pan: panDir, tilt: tiltDir)
    }

    /// Exact steps, clamped to the camera's top steps. 0 on an axis holds that axis still.
    static func levelMessage(pan: Int, tilt: Int, maxPan: UInt8, maxTilt: UInt8) -> [UInt8] {
        if pan == 0 && tilt == 0 { return Visca.panTiltStop() }
        let panDir: Visca.PanDirection = pan == 0 ? .stop : (pan < 0 ? .left : .right)
        let tiltDir: Visca.TiltDirection = tilt == 0 ? .stop : (tilt < 0 ? .down : .up)
        let ps = UInt8(max(1, min(Int(maxPan), abs(pan)))), ts = UInt8(max(1, min(Int(maxTilt), abs(tilt))))
        return Visca.panTiltDrive(panSpeed: ps, tiltSpeed: ts, pan: panDir, tilt: tiltDir)
    }

    /// Zoom level: 0 = stop, ±1 = zoom speed 0 (slowest), ±8 = speed 7. Positive zooms in.
    static func zoomLevelMessage(_ level: Int) -> [UInt8] {
        if level == 0 { return Visca.zoomStop() }
        let speed = UInt8(max(0, min(7, abs(level) - 1)))
        return level > 0 ? Visca.zoomTele(speed: speed) : Visca.zoomWide(speed: speed)
    }

    static func zoomMessage(_ z: Double) -> [UInt8] {
        if abs(z) < 0.02 { return Visca.zoomStop() }
        return z > 0 ? Visca.zoomTele(speed: viscaZoomSpeed(z)) : Visca.zoomWide(speed: viscaZoomSpeed(z))
    }
}
