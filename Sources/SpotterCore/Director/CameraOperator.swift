import CoreVideo
import Foundation

/// What the screen shows for one camera.
public struct OperatorSnapshot: @unchecked Sendable {
    public var frame: CVPixelBuffer?
    public var tracks: [Track]
    public var status: OperatorStatus
    public var onAir: Bool
    public var videoStatus: String
    public var controlProblem: String?
    public var position: PTZPosition?
    public var paused: Bool
    public var lockedTargetID: Int?
    public var isMovingToShot: Bool
    public var recentPosition: PTZPosition?
    public var confirmedShotID: UUID?
    public var manualControl: Bool
}

/// Runs one camera: watches its video, finds people, and steers it according to its job.
public final class CameraOperator: @unchecked Sendable {
    public private(set) var config: CameraConfig
    public let ptz: PTZControl
    public let video: VideoSource?
    private let detector = PersonDetector()
    private let tracker = PersonTracker()
    private var brain = OperatorBrain()
    private let lock = NSLock()
    private let detectQueue = DispatchQueue(label: "spotter.detect", qos: .userInitiated)

    private var job: CameraJob = .stayPut
    private var serviceMode: ServiceMode = .manual
    private var followFraming = FollowFraming()
    private var paused = false
    private var latestFrame: CVPixelBuffer?
    private var lastFrameAt: Double?
    private static let frameTimeout = 0.75
    private var detecting = false
    private var lastDetectAt = 0.0
    private var status = OperatorStatus("Starting", .idle)
    private var position: PTZPosition?
    private var positionReading: (value: PTZPosition, at: Double)?
    private var lastPolledPosition: PTZPosition?
    private var aim: (stageX: Double, at: Double)?
    private var lastActiveAt = 0.0
    private var glideActive = false
    private var glideStartedAt = 0.0
    private var manualUntil = 0.0
    private var tickTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?

    /// Asks whether this camera is on the program output right now.
    public var isOnAir: @Sendable () -> Bool = { false }
    /// Protects both sides of a Spotter-triggered transition while tally catches up.
    public var shouldHoldForRecovery: @Sendable () -> Bool = { false }
    public var isInTransition: @Sendable () -> Bool = { false }
    /// Detections per second; plenty for steering and light on the Mac.
    public var detectionRate = 12.0
    /// A joystick move pauses Spotter on this camera for this long.
    public var manualHoldSeconds = 8.0

    public init(config: CameraConfig, ptz: PTZControl, video: VideoSource?) {
        self.config = config
        self.ptz = ptz
        brain.profile = ptz.profile
        self.video = video
        video?.onFrame = { [weak self] frame in self?.received(frame) }
    }

    public func start() {
        video?.start()
        tickTask = Task.detached(priority: .userInitiated) { [weak self] in
            var last = Self.now()
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 66_000_000) } catch { return }
                guard let self else { return }
                let t = Self.now()
                await self.tick(now: t, dt: min(0.25, t - last))
                last = t
            }
        }
        pollTask = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                // A playing move steers by the camera's position, so read it often then.
                let fast = self?.lock.withLock { self?.brain.isRunningMove ?? false } ?? false
                do { try await Task.sleep(nanoseconds: fast ? 150_000_000 : 700_000_000) } catch { return }
                guard let self else { return }
                await self.poll()
            }
        }
    }

    /// Stops steering. The returned task finishes once the camera has been told to stop,
    /// so a replacement operator can wait for it before sending its own moves.
    @discardableResult
    public func stop() -> Task<Void, Never> {
        tickTask?.cancel()
        pollTask?.cancel()
        video?.stop()
        let previousTick = tickTask
        return Task {
            await previousTick?.value
            await ptz.stopAll()
        }
    }

    public func setJob(_ j: CameraJob) {
        lock.withLock {
            job = j
        }
    }
    public func setServiceMode(_ m: ServiceMode) { lock.withLock { serviceMode = m } }
    public func setPaused(_ p: Bool) { lock.withLock { paused = p } }
    /// Headroom and placement for this camera's follow shots right now.
    public func setFollowFraming(_ f: FollowFraming) { lock.withLock { followFraming = f } }
    public func updateConfig(_ c: CameraConfig) { lock.withLock { config = c } }

    /// The volunteer tapped a person: follow them.
    public func follow(trackID: Int?) {
        lock.withLock {
            if let trackID { brain.tap(trackID) } else { brain.releaseTarget() }
        }
    }

    public func snapshot() -> OperatorSnapshot {
        let now = Self.now()
        let (frame, tracks, st, pos, p, locked, shotMove, frozen, confirmed, manual, recent) = lock.withLock {
            let fresh = hasFreshVideo(at: now)
            return (fresh ? latestFrame : nil, fresh ? tracker.tracks : [],
                    // Spotter has no say in where one of these points.
                    config.turns ? status : OperatorStatus("A person points this one", .idle), position, paused,
                    brain.lockedTargetID, brain.isMovingToShot, !fresh && lastFrameAt != nil, brain.confirmedShotID, now < manualUntil,
                    positionReading.flatMap { now - $0.at < 2.5 ? $0.value : nil })
        }
        let videoStatus = video?.status ?? "No video"
        return OperatorSnapshot(frame: frame, tracks: tracks, status: st, onAir: isOnAir(),
                                videoStatus: frozen && videoStatus == "Live" ? "Waiting for video to resume…" : videoStatus,
                                controlProblem: ptz.lastError,
                                position: pos, paused: p, lockedTargetID: locked, isMovingToShot: shotMove, recentPosition: recent, confirmedShotID: confirmed, manualControl: manual)
    }

    /// Current position, asked fresh from the camera (used when saving a shot).
    public func freshPosition() async -> PTZPosition? {
        let p = await ptz.currentPosition()
        lock.withLock { if let p { position = p } }
        return p
    }

    // MARK: - Video and detection

    private func received(_ frame: CVPixelBuffer) {
        let t = Self.now()
        let go: Bool = lock.withLock {
            latestFrame = frame
            lastFrameAt = t
            guard !detecting, t - lastDetectAt >= 1 / detectionRate else { return false }
            detecting = true
            lastDetectAt = t
            return true
        }
        guard go else { return }
        detectQueue.async { [weak self] in
            guard let self else { return }
            let found = self.detector.detect(in: frame)
            let tracks = self.lock.withLock {
                self.tracker.update(found, at: t)
                return self.tracker.tracks
            }
            // Everyone's look, so the brain can keep the followed person and nobody else.
            var looks: [Int: AppearanceSignature] = [:]
            for track in tracks where track.missing(at: t) == 0 {
                looks[track.id] = AppearanceSignature.extract(from: frame, box: track.box)
            }
            self.lock.withLock {
                self.brain.noteLooks(looks, at: t)
                self.detecting = false
            }
        }
    }

    // MARK: - Steering

    private func hasFreshVideo(at now: Double) -> Bool {
        lastFrameAt.map { now - $0 < Self.frameTimeout } ?? false
    }

    private func tick(now: Double, dt: Double) async {
        guard !Task.isCancelled else { return }
        let onAir = isOnAir() || isInTransition()
        let safetyHold = shouldHoldForRecovery()
        let (action, newStatus): (OperatorAction, OperatorStatus) = lock.withLock {
            let shots = Dictionary(config.shots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let moves = Dictionary(config.moves.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let zoom = position?.zoom ?? 0
            let fov = config.lens?.fieldOfViewFraction(zoom: zoom) ?? ptz.fieldOfViewFraction(zoom: zoom)
            let inputs = OperatorBrain.Inputs(now: now, dt: dt, job: job, onAir: onAir,
                                              tracks: tracker.tracks,
                                              fieldOfView: fov, shots: shots, moves: moves, manualHold: now < manualUntil, paused: paused, safetyHold: safetyHold,
                                              aim: aim, videoIsFresh: hasFreshVideo(at: now), position: positionReading,
                                              stageZone: config.stageZone, lens: config.lens ?? .marshallGuess,
                                              idleShotID: config.idleShotID, followFraming: followFraming,
                                              framingVerticalOffset: config.framingVerticalOffset,
                                              framingSizeOffset: config.framingSizeOffset,
                                              operatingBounds: config.operatingBounds,
                                              learnedMotion: config.learnedMotion,
                                              serviceMode: serviceMode)
            return brain.step(inputs)
        }
        lock.withLock { status = newStatus }
        switch action {
        case .none:
            break
        case .stop:
            lock.withLock { glideActive = false; lastActiveAt = now }
            await ptz.stopAll()
        case .drive(let m):
            if !m.isStill { lock.withLock { lastActiveAt = now } }
            await ptz.drive(pan: m.pan, tilt: m.tilt)
            await ptz.zoom(speed: m.zoom)
        case .glide(let p, let speed):
            lock.withLock { glideActive = true; glideStartedAt = now; lastActiveAt = now }
            await ptz.move(to: p, speed: speed)
        case let .driveLevels(pan, tilt, zoom):
            if pan != 0 || tilt != 0 || zoom != 0 { lock.withLock { lastActiveAt = now } }
            await ptz.driveLevels(pan: pan, tilt: tilt, zoom: zoom)
        }
    }

    /// Spotter itself is moving the camera from outside the brain (a saved shot, a nudge from the
    /// screen or a phone, Claude aiming it), so the motion isn't mistaken for someone on the joystick.
    public func noteDirectedMove() {
        let now = Self.now()
        lock.withLock { glideActive = true; glideStartedAt = now; lastActiveAt = now }
    }

    /// Reads the camera's position: keeps the zoom figure fresh and notices joystick moves.
    private func poll() async {
        let requestedAt = Self.now()
        guard let p = await ptz.currentPosition() else { return }
        let now = Self.now()
        lock.withLock {
            defer {
                lastPolledPosition = p
                position = p
                positionReading = (p, requestedAt)
                aim = (config.lens?.stageX(pan: p.pan) ?? ptz.stageX(pan: p.pan), now)
            }
            guard let prev = lastPolledPosition else { return }
            let moved = abs(p.pan - prev.pan) > 24 || abs(p.tilt - prev.tilt) > 24 || abs(p.zoom - prev.zoom) > 48
            if glideActive {
                if !moved && now - glideStartedAt > 2.0 { glideActive = false }
                else if moved { lastActiveAt = now }
                return
            }
            // We asked for nothing for a while, yet it moved: someone has the joystick.
            if moved && now - lastActiveAt > 1.5 && config.kind == .network && config.turns {
                manualUntil = now + manualHoldSeconds
            }
        }
    }

    static func now() -> Double { ProcessInfo.processInfo.systemUptime }
}
