import CoreGraphics
import Foundation

public enum OperatorAction: Equatable, Sendable {
    case none
    case drive(MoveCommand)
    case glide(PTZPosition, speed: Double)
    /// Drive at exact speed steps (Moves).
    case driveLevels(pan: Int, tilt: Int, zoom: Int)
    case stop
}

public struct OperatorStatus: Equatable, Sendable {
    public enum Tone: Sendable { case working, waiting, idle, problem }
    public var text: String
    public var tone: Tone
    public var targetID: Int?
    public init(_ text: String, _ tone: Tone, targetID: Int? = nil) { self.text = text; self.tone = tone; self.targetID = targetID }
}

/// The decisions one camera operator makes every moment, with no networking in it,
/// so the behaviour can be tested on its own.
public struct OperatorBrain: Sendable {
    public var framing = FramingController(size: .medium)
    /// The person the volunteer tapped, if any. Wins over automatic choice, and may be followed
    /// off the stage.
    public var lockedTargetID: Int?
    public private(set) var currentTargetID: Int?
    /// What the person being followed looks like, so nobody else takes their place.
    public private(set) var look = AppearanceMemory()
    /// The latest looks of everyone in the picture, from the detector, and when they were taken.
    private var looks: (byTrack: [Int: AppearanceSignature], at: Double)?
    private var looksUsedAt: Double?
    /// The person being followed has started to look like someone else while another person
    /// looks like them: don't follow this one until it's settled.
    private var doubtedID: Int?
    /// When each person who could be picked was first seen on the stage.
    private var onStageSince: [Int: Double] = [:]
    /// When the automatically followed person stepped off the stage.
    private var offStageSince: Double?
    private var lostSince: Double?
    private var searchStarted: Double?
    private var rotationIndex = -1
    private var lastRotationMove: Double?
    private var arrivedShot: SavedShot?
    private var lastJob: CameraJob?
    private var moving = false
    private var shotMove: (shot: SavedShot, startedAt: Double)?
    private var failedShot: UUID?
    private var moveRun: MoveRun?
    /// How fast this camera's head moves at each step (set from the camera).
    public var profile: CameraProfile = .marshallCV630
    /// Rest at each end of a back-and-forth move, and before starting over.
    public var moveRest = 2.0
    public var confirmedShotID: UUID? { arrivedShot?.id }
    /// A move is playing or the camera is heading to its start: read the position often.
    public var isRunningMove: Bool {
        switch moveRun?.phase {
        case .playing?, .toStart?: return true
        default: return false
        }
    }
    /// Heading to a saved shot or to the start of a move: not ready to be taken live yet.
    public var isMovingToShot: Bool {
        if shotMove != nil { return true }
        if case .toStart? = moveRun?.phase { return true }
        return false
    }
    /// How much the person being followed roams, and how much wider that calls for.
    public private(set) var activity = SpeakerActivity()
    public private(set) var widening = AdaptiveWidening()
    private var lastAimAt: Double?
    private var activityTargetID: Int?

    /// How long to wait for a lost person to come back before giving up on them.
    public var waitForReturn = 20.0
    /// How long someone new must stand on the stage before the camera picks them.
    public var earnSeconds = 2.0
    /// The same while still waiting for the person who was lost.
    public var earnWhileWaiting = 6.0
    /// How long the automatically followed person may be off the stage before being let go.
    public var offStageGrace = 1.5
    /// Seconds without anyone before the camera widens out to look.
    public var searchAfter = 4.0
    /// How long it may widen out for.
    public var searchFor = 5.0
    public var glideSpeed = 0.3
    public var rotateSpeed = 0.2

    public init() {}

    public struct Inputs: Sendable {
        public var now: Double
        public var dt: Double
        public var job: CameraJob
        public var onAir: Bool
        public var tracks: [Track]
        /// Field of view relative to fully wide (1 = wide).
        public var fieldOfView: Double
        public var shots: [UUID: SavedShot]
        public var moves: [UUID: SavedMove]
        /// Someone is using a joystick on this camera right now.
        public var manualHold: Bool
        /// The volunteer paused this camera.
        public var paused: Bool
        public var safetyHold: Bool
        public var videoIsFresh: Bool
        public var position: (value: PTZPosition, at: Double)?
        /// Where the camera was last aimed across the stage (widest-picture widths), and when
        /// that was read. Used to measure how much the speaker roams.
        public var aim: (stageX: Double, at: Double)?
        /// Optional stage region; automatic target picking ignores people outside it.
        public var stageZone: StageZone?
        /// How much this camera sees at each zoom (for a stage pinned to the room).
        public var lens: LensCalibration
        /// The saved shot to go to when nobody has been on the stage for a while.
        public var idleShotID: UUID?
        /// Headroom and placement for follow shots.
        public var followFraming: FollowFraming
        public var framingVerticalOffset: Double
        public var framingSizeOffset: Double
        /// Safe pan/tilt/zoom bounds learned from operators (nil = unbounded).
        public var operatingBounds: CameraBoundsConfig?
        /// Speeds, smoothness, speed zones, and main action spot learned from operators.
        public var learnedMotion: LearnedMotionConfig?
        /// Current service moment (used for learned per-mode speed tuning).
        public var serviceMode: ServiceMode?

        public init(now: Double, dt: Double, job: CameraJob, onAir: Bool, tracks: [Track], fieldOfView: Double,
                    shots: [UUID: SavedShot] = [:], moves: [UUID: SavedMove] = [:], manualHold: Bool = false, paused: Bool = false,
                    safetyHold: Bool = false,
                    aim: (stageX: Double, at: Double)? = nil, videoIsFresh: Bool = true,
                    position: (value: PTZPosition, at: Double)? = nil, stageZone: StageZone? = nil,
                    lens: LensCalibration = .marshallGuess, idleShotID: UUID? = nil, followFraming: FollowFraming = FollowFraming(),
                    framingVerticalOffset: Double = 0, framingSizeOffset: Double = 0,
                    operatingBounds: CameraBoundsConfig? = nil, learnedMotion: LearnedMotionConfig? = nil,
                    serviceMode: ServiceMode? = nil) {
            self.now = now; self.dt = dt; self.job = job; self.onAir = onAir; self.tracks = tracks
            self.fieldOfView = fieldOfView; self.shots = shots; self.moves = moves; self.manualHold = manualHold; self.paused = paused
            self.aim = aim
            self.videoIsFresh = videoIsFresh
            self.safetyHold = safetyHold
            self.position = position
            self.stageZone = stageZone
            self.lens = lens
            self.idleShotID = idleShotID
            self.followFraming = followFraming
            self.framingVerticalOffset = framingVerticalOffset
            self.framingSizeOffset = framingSizeOffset
            self.operatingBounds = operatingBounds
            self.learnedMotion = learnedMotion
            self.serviceMode = serviceMode
        }
    }

    public mutating func step(_ i: Inputs) -> (OperatorAction, OperatorStatus) {
        if i.job != lastJob {
            let wasMoving = moving || shotMove != nil || isRunningMove
            resetForNewJob()
            lastJob = i.job
            if wasMoving && !i.manualHold { return (.stop, OperatorStatus("Changing jobs", .working)) }
        }
        if i.paused {
            let action = stopIfMoving()
            resetShotMove()
            return (action, OperatorStatus("Paused. Spotter won't move this camera.", .idle))
        }
        if i.manualHold {
            framing.reset()
            moving = false
            resetShotMove()
            return (.none, OperatorStatus("Someone is using the joystick. Spotter is waiting.", .waiting))
        }
        if i.safetyHold {
            return (stopIfMoving(), OperatorStatus("Holding for recovery", .waiting))
        }
        if let move = shotMove {
            if let position = i.position, position.at > move.startedAt, position.value.isNear(move.shot.position) {
                arrivedShot = move.shot
                shotMove = nil
                lastRotationMove = i.now
            } else if i.onAir || i.shots[move.shot.id]?.position != move.shot.position {
                if rotationIndex >= 0 { rotationIndex -= 1 }
                lastRotationMove = nil
                return (stopIfMoving(), OperatorStatus("Saved-shot move interrupted", .waiting))
            } else if i.now - move.startedAt >= 20 {
                let action = stopIfMoving()
                failedShot = move.shot.id
                lastRotationMove = i.now
                return (action, OperatorStatus("Couldn't reach “\(move.shot.name)”", .problem))
            } else {
                return (.none, OperatorStatus("Moving to “\(move.shot.name)”", .working))
            }
        }
        switch i.job {
        case .stayPut, .holdShot(nil):
            return (stopIfMoving(), OperatorStatus("Holding still", .idle))
        case .follow(let size):
            return follow(size, i)
        case .holdShot(let id?):
            return hold(id, i)
        case .rotate(let ids, let seconds):
            return rotate(ids, seconds: seconds, i)
        case .move(let id, let start):
            return playMove(id, start: start, i)
        }
    }

    /// Clears the tapped person and the current choice (e.g. "find someone else").
    public mutating func releaseTarget() {
        lockedTargetID = nil
        currentTargetID = nil
        forgetLook()
    }

    /// The volunteer tapped a person: follow them, wherever they go.
    public mutating func tap(_ id: Int) {
        lockedTargetID = id
        forgetLook()
    }

    /// What everyone in the latest picture looks like, by track number (from the detector).
    public mutating func noteLooks(_ byTrack: [Int: AppearanceSignature], at t: Double) {
        looks = (byTrack, t)
    }

    private mutating func forgetLook() {
        look.reset()
        doubtedID = nil
    }

    // MARK: Follow

    private func effectiveStyle(_ i: Inputs) -> FramingStyle {
        var style: FramingStyle = i.onAir ? .onAir : .relaxed
        guard let m = i.learnedMotion else { return style }
        let scale = i.position.map { m.speedScale(atPan: $0.value.pan, mode: i.serviceMode) }
            ?? (i.serviceMode.flatMap { m.modeSpeedScales[$0.rawValue] } ?? 1.0)
        if i.onAir {
            style.maxSpeed = max(0.15, min(0.52, m.onAirMaxSpeed * scale))
            style.acceleration = m.onAirAcceleration
            style.smoothness = m.onAirSmoothness
            style.zoomSpeed = m.onAirZoomSpeed
        } else {
            style.maxSpeed = max(0.30, min(0.95, m.relaxedMaxSpeed * scale))
            style.acceleration = m.relaxedAcceleration
            style.smoothness = m.relaxedSmoothness
        }
        if let panStart = m.panStart {
            style.panStart = i.onAir ? max(style.panStart, panStart) : panStart
        }
        return style
    }

    private func effectiveGlideSpeed(_ i: Inputs) -> Double {
        i.learnedMotion?.glideSpeed ?? glideSpeed
    }

    /// Prevents automatic follow/search from driving past the camera's learned operating bounds.
    /// Manual target taps (`lockedTargetID != nil`) still follow the chosen person anywhere.
    private func clampedToBounds(_ cmd: MoveCommand, _ i: Inputs) -> MoveCommand {
        guard lockedTargetID == nil, let b = i.operatingBounds, let pos = i.position?.value else { return cmd }
        var out = cmd
        let panDir = out.pan * Double(i.lens.panSign)
        if panDir < 0 {
            if pos.pan <= b.panMin { out.pan = 0 }
            else if pos.pan - b.panMin < 240 { out.pan *= Double(pos.pan - b.panMin) / 240.0 }
        } else if panDir > 0 {
            if pos.pan >= b.panMax { out.pan = 0 }
            else if b.panMax - pos.pan < 240 { out.pan *= Double(b.panMax - pos.pan) / 240.0 }
        }
        let tiltDir = out.tilt * Double(i.lens.tiltSign)
        if tiltDir < 0 {
            if pos.tilt <= b.tiltMin { out.tilt = 0 }
            else if pos.tilt - b.tiltMin < 160 { out.tilt *= Double(pos.tilt - b.tiltMin) / 160.0 }
        } else if tiltDir > 0 {
            if pos.tilt >= b.tiltMax { out.tilt = 0 }
            else if b.tiltMax - pos.tilt < 160 { out.tilt *= Double(b.tiltMax - pos.tilt) / 160.0 }
        }
        if out.zoom < 0 && pos.zoom <= b.zoomMin { out.zoom = 0 }
        if out.zoom > 0 && pos.zoom >= b.zoomMax { out.zoom = 0 }
        return out
    }

    private mutating func follow(_ size: ShotSize, _ i: Inputs) -> (OperatorAction, OperatorStatus) {
        guard i.videoIsFresh else {
            lostSince = nil
            searchStarted = nil
            return (stopIfMoving(), OperatorStatus("Waiting for fresh video. Holding still.", .waiting))
        }
        let style = effectiveStyle(i)
        useLooks(i)
        if let target = chooseTarget(i) {
            lostSince = nil
            searchStarted = nil
            arrivedShot = nil
            measureActivity(target, i)
            let shot = size.wider(by: widening.sizes)
            framing.size = shot
            framing.choices = i.followFraming
            var cmd = framing.update(subject: FramingSubject(box: target.predicted(at: i.now), body: target.body),
                                     velocity: target.velocity,
                                     fieldOfView: i.fieldOfView, style: style, dt: i.dt,
                                     verticalOffset: i.framingVerticalOffset, sizeOffset: i.framingSizeOffset)
            cmd = clampedToBounds(cmd, i)
            moving = !cmd.isStill
            let how = i.onAir ? "Following gently (on air)" : "Following"
            let picked = lockedTargetID == target.id
            let who = picked ? "the person you picked" : i.stageZone != nil ? "the person on the stage" : "the person up front"
            let text = shot != size
                ? "\(how), wider: they're moving around" + (picked ? " (your pick)" : "")
                : "\(how) \(who)"
            return (.drive(cmd), OperatorStatus(text, .working, targetID: target.id))
        }
        framing.size = size.wider(by: widening.sizes)
        if lostSince == nil { lostSince = i.now }
        let lostFor = i.now - (lostSince ?? i.now)
        if lostFor >= waitForReturn {
            // Waited long enough: whoever it was isn't coming back.
            if lockedTargetID != nil || look.signature != nil {
                lockedTargetID = nil
                forgetLook()
            }
            if let id = i.idleShotID, i.shots[id] != nil {
                let (action, status) = hold(id, i)
                let nobody = i.stageZone != nil ? "Nobody on the stage. " : "Nobody to follow. "
                return (action, OperatorStatus(nobody + status.text, status.tone == .idle ? .waiting : status.tone))
            }
        }
        var cmd = framing.coast(style: style, dt: i.dt)
        var text = i.stageZone != nil ? "Looking for someone on the stage" : "Looking for someone to follow"
        if lockedTargetID != nil {
            text = "Lost the person you picked. Waiting for them to come back."
        } else if look.signature != nil {
            text = "Lost the person. Waiting for them to come back."
        }
        if !i.onAir && lostFor > searchAfter && i.fieldOfView < 0.6 {
            if searchStarted == nil { searchStarted = i.now }
            if i.now - (searchStarted ?? i.now) < searchFor {
                let atMinZoom = i.operatingBounds.map { (i.position?.value.zoom ?? Visca.zoomMax) <= $0.zoomMin + 100 } ?? false
                if !atMinZoom {
                    cmd.zoom = -0.25
                    text = "Widening out to find " + (look.signature != nil ? "them" : "someone")
                }
            }
        } else if !i.onAir && lostFor > searchAfter,
                  let m = i.learnedMotion, let ap = m.actionPan, let at = m.actionTilt,
                  let pos = i.position?.value,
                  abs(pos.pan - ap) > 800 || abs(pos.tilt - at) > 640 {
            let target = PTZPosition(pan: ap, tilt: at, zoom: m.actionZoom ?? pos.zoom)
            moving = false
            framing.reset()
            return (.glide(target, speed: effectiveGlideSpeed(i)),
                    OperatorStatus("Checking where the action usually happens", .waiting))
        } else if i.onAir && lostFor > searchAfter && lockedTargetID == nil && look.signature == nil {
            text = "Nobody to follow. Holding still while on air."
        }
        cmd = clampedToBounds(cmd, i)
        moving = !cmd.isStill
        return (.drive(cmd), OperatorStatus(text, .waiting))
    }

    private func onStage(_ t: Track, _ i: Inputs) -> Bool {
        i.stageZone?.contains(box: t.box, cameraAt: i.position?.value, lens: i.lens) ?? true
    }

    /// Checks the latest looks: keeps learning the followed person's look, notices when someone
    /// else has taken their track number, and finds them again when they come back.
    private mutating func useLooks(_ i: Inputs) {
        guard let looks, looks.at != looksUsedAt else { return }
        looksUsedAt = looks.at
        let now = i.now
        let picked = lockedTargetID != nil
        let target = lockedTargetID ?? currentTargetID
        // Anyone else who could be them: a tapped person may be anywhere; otherwise only the stage counts.
        let others = i.tracks.compactMap { t -> (id: Int, signature: AppearanceSignature)? in
            guard t.id != target, t.hits >= 2, picked || onStage(t, i), let sig = looks.byTrack[t.id] else { return nil }
            return (t.id, sig)
        }
        if let target, let mine = looks.byTrack[target] {
            guard let known = look.signature else {
                look.observe(mine, at: now)
                return
            }
            if known.distance(to: mine) <= look.matchThreshold {
                look.observe(mine, at: now)
                if doubtedID == target { doubtedID = nil }
            } else if let other = look.confirmMatch(in: others, at: now) {
                // Someone else took their number (crossing paths): go back to the real one.
                switchTo(other)
            } else if look.bestMatch(in: others, at: now) != nil {
                doubtedID = target
            } else {
                // Nobody else looks like them, so it's the lighting or a jacket coming off.
                look.adapt(to: mine, at: now)
                doubtedID = nil
            }
            return
        }
        // They're not in this picture. Only look for them among others once they've really gone,
        // so someone walking in front for a moment can't take their place.
        if let target, let t = i.tracks.first(where: { $0.id == target }), t.missing(at: now) < 0.3 { return }
        guard look.signature != nil, let found = look.confirmMatch(in: others, at: now) else { return }
        switchTo(found)
    }

    private mutating func switchTo(_ id: Int) {
        if lockedTargetID != nil { lockedTargetID = id } else { currentTargetID = id }
        doubtedID = nil
        offStageSince = nil
    }

    /// Chooses who to follow: the tapped person (anywhere); else whoever we were already following,
    /// while they stay on the stage; else someone new who has stood on the stage for a moment,
    /// the most prominent first. Walking across never earns the shot.
    private mutating func chooseTarget(_ i: Inputs) -> Track? {
        let now = i.now
        var since: [Int: Double] = [:]
        for t in i.tracks where t.missing(at: now) < 0.5 && onStage(t, i) {
            since[t.id] = onStageSince[t.id] ?? now
        }
        onStageSince = since

        if let locked = lockedTargetID {
            return i.tracks.first { $0.id == locked && $0.id != doubtedID && $0.missing(at: now) < 0.75 }
        }
        if let current = currentTargetID,
           let t = i.tracks.first(where: { $0.id == current && $0.id != doubtedID }), t.missing(at: now) < 1.2 {
            if onStage(t, i) {
                offStageSince = nil
                return t
            }
            if offStageSince == nil { offStageSince = now }
            if now - (offStageSince ?? now) < offStageGrace { return t }
            // They walked off the stage: let them go (their look stays, in case they come back).
        }
        offStageSince = nil
        currentTargetID = nil
        let waiting = look.signature != nil && now - (lostSince ?? now) < waitForReturn
        let need = waiting ? earnWhileWaiting : earnSeconds
        let ready = i.tracks.filter { t in
            guard t.hits >= 2, t.id != doubtedID, t.missing(at: now) < 0.5, let s = since[t.id] else { return false }
            // Not while they're walking (more than a body height a second): someone crossing
            // never qualifies, and a pacing speaker is picked up as they turn.
            let body = max(0.01, t.box.height * 9 / 16)
            return now - s >= need && hypot(t.velocity.dx, t.velocity.dy) / body <= 0.8
        }
        guard let pick = ready.max(by: { Self.score($0) < Self.score($1) }) else { return nil }
        currentTargetID = pick.id
        forgetLook()
        return pick
    }

    /// Each time a fresh camera position arrives, notes where the person is on the stage.
    private mutating func measureActivity(_ target: Track, _ i: Inputs) {
        if activityTargetID != target.id {
            activityTargetID = target.id
            activity.reset()
            widening.reset()
        }
        guard let aim = i.aim, aim.at != lastAimAt else { return }
        lastAimAt = aim.at
        let fov = max(0.02, min(1, i.fieldOfView))
        // Picture is 16:9, so a height of h picture-heights is h * 9/16 picture-widths.
        let stageX = aim.stageX + (target.box.midX - 0.5) * fov
        let body = target.box.height * fov * 9 / 16
        activity.add(at: i.now, stageX: stageX, body: body)
        widening.update(activity, now: i.now)
    }

    static func score(_ t: Track) -> Double {
        let centrality = 1 - min(1, abs(t.center.x - 0.5) * 1.6)
        return Double(t.box.height) * (0.4 + centrality)
    }

    // MARK: Saved shots

    private mutating func hold(_ id: UUID, _ i: Inputs) -> (OperatorAction, OperatorStatus) {
        guard let shot = i.shots[id] else {
            return (stopIfMoving(), OperatorStatus("That saved shot was deleted. Holding still.", .problem))
        }
        if arrivedShot?.id == id && arrivedShot?.position == shot.position {
            return (.none, OperatorStatus("Holding “\(shot.name)”", .idle))
        }
        if failedShot == id { return (.none, OperatorStatus("Couldn't reach “\(shot.name)”. Pause and resume to retry.", .problem)) }
        if i.onAir { return (.none, OperatorStatus("Will move to “\(shot.name)” once off air", .waiting)) }
        shotMove = (shot, i.now)
        return (.glide(shot.position, speed: effectiveGlideSpeed(i)), OperatorStatus("Moving to “\(shot.name)”", .working))
    }

    private mutating func rotate(_ ids: [UUID], seconds: Double, _ i: Inputs) -> (OperatorAction, OperatorStatus) {
        let shots = ids.compactMap { i.shots[$0] }
        guard !shots.isEmpty else {
            return (stopIfMoving(), OperatorStatus("No saved shots to rotate through yet. Holding still.", .problem))
        }
        let current = rotationIndex >= 0 ? shots[rotationIndex % shots.count] : nil
        if i.onAir {
            let holding = current.flatMap { $0.id == arrivedShot?.id ? $0.name : nil }
            return (.none, OperatorStatus(holding.map { "On air: holding “\($0)”" } ?? "On air: holding still", .waiting))
        }
        let due = lastRotationMove.map { i.now - $0 >= max(3, seconds) } ?? true
        guard due else {
            let left = Int((max(3, seconds) - (i.now - (lastRotationMove ?? i.now))).rounded(.up))
            if let current, current.id == failedShot {
                return (.none, OperatorStatus("Couldn't reach “\(current.name)”. Next move in \(left)s", .problem))
            }
            return (.none, OperatorStatus("Showing “\(current?.name ?? "")”, next move in \(left)s", .idle))
        }
        rotationIndex = (rotationIndex + 1) % shots.count
        let next = shots[rotationIndex]
        shotMove = (next, i.now)
        failedShot = nil
        return (.glide(next.position, speed: rotateSpeed), OperatorStatus("Drifting to “\(next.name)”", .working))
    }

    // MARK: Moves

    struct MoveRun: Sendable {
        enum Phase: Sendable {
            /// Not started (or needs to start again): decide what to do next.
            case idle
            case toStart(startedAt: Double)
            /// At the start framing, waiting to play.
            case ready
            case playing(MovePlayer, forward: Bool)
            /// Pausing at one end; then play toward the end (forward) or back to the start.
            case resting(until: Double, forward: Bool)
            /// Reached the end and stays there.
            case holding
            case failed(String, at: Double)
        }
        var move: SavedMove
        var phase: Phase
    }

    private mutating func playMove(_ id: UUID?, start: MoveStart, _ i: Inputs) -> (OperatorAction, OperatorStatus) {
        guard let id else {
            return (stopIfMoving(), OperatorStatus("No move chosen yet. Holding still.", .idle))
        }
        guard let move = i.moves[id] else {
            return (stopIfMoving(), OperatorStatus("That move was deleted. Holding still.", .problem))
        }
        // A new move, or the move was edited: start again (stopping anything under way).
        if moveRun?.move != move {
            let wasRunning = isRunningMove
            moveRun = MoveRun(move: move, phase: .idle)
            if wasRunning { return (.stop, OperatorStatus("Changing moves", .working)) }
        }
        return advanceMove(move, start: start, i, depth: 0)
    }

    private mutating func advanceMove(_ move: SavedMove, start: MoveStart, _ i: Inputs, depth: Int) -> (OperatorAction, OperatorStatus) {
        let name = "“\(move.name)”"
        let fresh = i.position.flatMap { i.now - $0.at < 2 ? $0.value : nil }
        func set(_ p: MoveRun.Phase) { moveRun?.phase = p }
        func again(_ p: MoveRun.Phase) -> (OperatorAction, OperatorStatus) {
            set(p)
            guard depth < 4 else { return (.none, OperatorStatus("Getting \(name) ready", .working)) }
            return advanceMove(move, start: start, i, depth: depth + 1)
        }
        func play(from: PTZPosition, to: PTZPosition, forward: Bool) -> (OperatorAction, OperatorStatus) {
            let plan = MovePlan(from: from, to: to, seconds: move.seconds, profile: profile)
            return again(.playing(MovePlayer(plan: plan, profile: profile, startedAt: i.now), forward: forward))
        }

        switch moveRun?.phase ?? .idle {
        case .idle:
            if let fresh, fresh.isNear(move.start) { return again(.ready) }
            if !i.onAir {
                set(.toStart(startedAt: i.now))
                return (.glide(move.start, speed: effectiveGlideSpeed(i)), OperatorStatus("Going to the start of \(name)", .working))
            }
            // Live and not at the start: never jump. Play smoothly from here to the end.
            guard let fresh else { return (.none, OperatorStatus("Waiting for the camera's position", .waiting)) }
            return play(from: fresh, to: move.end, forward: true)

        case .toStart(let startedAt):
            if i.onAir { return again(.idle) }
            if let p = i.position, p.at > startedAt, p.value.isNear(move.start) { return again(.ready) }
            if i.now - startedAt > 20 {
                set(.failed("Couldn't reach the start of \(name)", at: i.now))
                return (.stop, OperatorStatus("Couldn't reach the start of \(name)", .problem))
            }
            return (.none, OperatorStatus("Going to the start of \(name)", .working))

        case .ready:
            if start == .rightAway || i.onAir { return play(from: fresh ?? move.start, to: move.end, forward: true) }
            return (.none, OperatorStatus("Ready at the start of \(name). Plays when this camera goes live.", .idle))

        case .playing(var player, let forward):
            // Waiting for the live shot: once off air, head back to the start for next time.
            if start == .whenLive && !i.onAir { set(.idle); return (.stop, OperatorStatus("Off air: going back to the start of \(name)", .working)) }
            switch player.step(now: i.now, reading: i.position) {
            case let .drive(pan, tilt, zoom):
                set(.playing(player, forward: forward))
                return (.driveLevels(pan: pan, tilt: tilt, zoom: zoom), OperatorStatus("Playing \(name)", .working))
            case .failed:
                set(.failed("Couldn't finish \(name)", at: i.now))
                return (.stop, OperatorStatus("Couldn't finish \(name)", .problem))
            case .finished:
                switch move.ending {
                case .hold: set(.holding)
                case .backAndForth: set(.resting(until: i.now + moveRest, forward: !forward))
                case .startOver: set(.resting(until: i.now + moveRest, forward: true))
                }
                return (.stop, OperatorStatus("Finished \(name)", .idle))
            }

        case .resting(let until, let forward):
            if start == .whenLive && !i.onAir { return again(.idle) }
            if i.now < until { return (.none, OperatorStatus("Pausing before playing \(name) again", .idle)) }
            if move.ending == .startOver {
                // Jumping back is only done off air; live, it holds at the end.
                if i.onAir { return (.none, OperatorStatus("Holding the end of \(name) while live", .idle)) }
                return again(.idle)
            }
            guard let fresh else { return (.none, OperatorStatus("Waiting for the camera's position", .waiting)) }
            return play(from: fresh, to: forward ? move.end : move.start, forward: forward)

        case .holding:
            if start == .whenLive && !i.onAir { return again(.idle) }
            return (.none, OperatorStatus("Holding the end of \(name)", .idle))

        case .failed(let text, let at):
            // Waiting for the live shot: try again from the start a little later, off air.
            if start == .whenLive && !i.onAir && i.now - at > 10 { return again(.idle) }
            return (.none, OperatorStatus("\(text). Pause and resume to retry.", .problem))
        }
    }

    // MARK: Helpers

    private mutating func stopIfMoving() -> OperatorAction {
        let shouldStop = moving || !framing.output.isStill || shotMove != nil || isRunningMove
        shotMove = nil
        moveRun = nil
        guard shouldStop else { return .none }
        moving = false
        framing.reset()
        return .stop
    }

    private mutating func resetShotMove() {
        shotMove = nil
        moveRun = nil
        failedShot = nil
        rotationIndex = -1
        lastRotationMove = nil
        arrivedShot = nil
    }

    private mutating func resetForNewJob() {
        framing.reset()
        currentTargetID = nil
        lockedTargetID = nil
        forgetLook()
        onStageSince = [:]
        offStageSince = nil
        lostSince = nil
        searchStarted = nil
        resetShotMove()
        moving = false
        activity.reset()
        widening.reset()
        activityTargetID = nil
        lastAimAt = nil
    }
}
