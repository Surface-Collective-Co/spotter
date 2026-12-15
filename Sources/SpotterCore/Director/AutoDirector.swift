import Foundation

/// Evaluates all switcher-connected cameras and suggests which camera is ready to go on air next.
/// Pure and deterministic so it can be unit-tested on its own.
public struct AutoDirector: Sendable {
    public struct Candidate: Equatable, Sendable {
        public var input: Int
        public var onAir: Bool
        public var hasFreshVideo: Bool
        public var isMovingToShot: Bool
        public var isReady: Bool
        public var hasTarget: Bool
        public var job: CameraJob
        /// False when the camera may show the congregation during the invitation (`InvitationPrivacy`).
        public var privacySafe: Bool

        public init(input: Int, onAir: Bool, hasFreshVideo: Bool, isMovingToShot: Bool,
                    isReady: Bool, hasTarget: Bool, job: CameraJob, privacySafe: Bool = true) {
            self.input = input
            self.onAir = onAir
            self.hasFreshVideo = hasFreshVideo
            self.isMovingToShot = isMovingToShot
            self.isReady = isReady
            self.hasTarget = hasTarget
            self.job = job
            self.privacySafe = privacySafe
        }
    }

    public struct Decision: Equatable, Sendable {
        public var suggestedInput: Int?
        public var shouldAutoTake: Bool
        public var secondsUntilAutoTake: Int?
        public var reason: String?
        public var stableSeconds = 0

        public init(suggestedInput: Int? = nil, shouldAutoTake: Bool = false, secondsUntilAutoTake: Int? = nil) {
            self.suggestedInput = suggestedInput
            self.shouldAutoTake = shouldAutoTake
            self.secondsUntilAutoTake = secondsUntilAutoTake
        }
    }

    /// How long a camera stays on air before an automatic switch.
    public var holdSeconds: Double = 16.0
    private var stableInput: Int?
    private var stableSince = 0.0
    private var currentLiveInput: Int?
    private var previousLiveInput: Int?
    private var liveSince: Double?
    private var lastAutoTakeAt = -Double.infinity

    public init(holdSeconds: Double = 16.0) {
        self.holdSeconds = holdSeconds
    }

    public mutating func reset() {
        stableInput = nil
        currentLiveInput = nil
        previousLiveInput = nil
        liveSince = nil
        lastAutoTakeAt = -Double.infinity
    }

    /// `autoTakeModes`: the parts of the service where an armed auto-switch may take a camera.
    public mutating func step(now: Double, mode: ServiceMode, autoTakeEnabled: Bool,
                              autoTakeModes: Set<ServiceMode> = [.worship], candidates: [Candidate]) -> Decision {
        let live = candidates.first(where: { $0.onAir })?.input
        if live != currentLiveInput {
            if let currentLiveInput { previousLiveInput = currentLiveInput }
            currentLiveInput = live
            liveSince = live == nil ? nil : now
        }

        let ready = candidates.filter {
            !$0.onAir && $0.hasFreshVideo && !$0.isMovingToShot && $0.isReady && $0.privacySafe
        }
        let best = ready.max { score($0) < score($1) }
        let suggested = best?.input
        if suggested != stableInput {
            stableInput = suggested
            stableSince = now
        }
        let stable = max(0, now - stableSince)
        var decision = Decision(suggestedInput: suggested)
        decision.stableSeconds = Int(stable)
        if let best {
            switch best.job {
            case .follow: decision.reason = best.hasTarget ? "Speaker in frame" : "Camera has fresh video"
            case .holdShot(nil): decision.reason = "Fixed framing"
            case .holdShot, .rotate: decision.reason = "Saved shot ready"
            case .move(nil, _): decision.reason = "Steady camera"
            case .move: decision.reason = "Move ready to play"
            case .stayPut: decision.reason = "Steady camera"
            }
        }

        guard autoTakeEnabled, autoTakeModes.contains(mode), suggested != nil, live != nil, let since = liveSince else {
            return decision
        }
        let elapsed = now - since
        let sinceLastTake = now - lastAutoTakeAt
        if elapsed >= holdSeconds && sinceLastTake >= holdSeconds && stable >= 2 {
            lastAutoTakeAt = now
            decision.shouldAutoTake = true
            decision.secondsUntilAutoTake = 0
            return decision
        }
        decision.secondsUntilAutoTake = max(1, Int(max(2 - stable, holdSeconds - min(elapsed, sinceLastTake)).rounded(.up)))
        return decision
    }

    private func score(_ c: Candidate) -> Int {
        var s = 0
        switch c.job {
        case .follow: s += c.hasTarget ? 30 : 5
        case .rotate: s += 25
        case .move(nil, _): s += 10
        case .move: s += 28
        case .holdShot: s += 20
        case .stayPut: s += 10
        }
        if c.input != previousLiveInput { s += 5 }
        return s
    }
}
