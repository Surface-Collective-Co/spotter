import CoreVideo
import Foundation
import Observation
import SpotterCore

/// Thread-safe facts the camera operators ask about many times a second.
final class OnAirState: @unchecked Sendable {
    private let lock = NSLock()
    /// Which switcher input Spotter last put on program (used when tally isn't set up).
    private var takenInput: Int?
    private var tallyBoard = TallyBoard()
    private var transitioningInputs: Set<Int> = []
    private var protectionExpiresAt = 0.0
    private var recoveryInputs: Set<Int> = []
    private var holdInput: Int?
    /// Practice cameras can pretend to be on air, to see the gentler behaviour.
    private var pretend: Set<UUID> = []

    func setTaken(_ input: Int?) { lock.withLock { takenInput = input } }
    var taken: Int? { lock.withLock { takenInput } }
    func setHoldInput(_ input: Int?) { lock.withLock { holdInput = input } }
    var holdCamerasOnInput: Int? { lock.withLock { holdInput } }
    func setRecoveryInputs(_ inputs: Set<Int>) { lock.withLock { recoveryInputs = inputs } }
    func holdsForRecovery(_ input: Int) -> Bool { lock.withLock { recoveryInputs.contains(input) } }
    var tally: TallyBoard { lock.withLock { tallyBoard } }
    func resetSwitcher(inputs: ClosedRange<Int>) {
        lock.withLock {
            takenInput = nil
            tallyBoard = TallyBoard(inputs: inputs)
            transitioningInputs.removeAll()
            protectionExpiresAt = 0
        }
    }
    func protectTransition(_ inputs: Set<Int>, for seconds: Double) {
        lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            if now >= protectionExpiresAt { transitioningInputs.removeAll() }
            transitioningInputs.formUnion(inputs)
            protectionExpiresAt = now + seconds
        }
    }
    func protects(_ input: Int) -> Bool {
        lock.withLock { transitioningInputs.contains(input) && ProcessInfo.processInfo.systemUptime < protectionExpiresAt }
    }
    /// What the program feed shows: known = it can tell (a camera, or something else); input =
    /// the switcher input of the camera on it. Counts for a couple of seconds after each reading.
    private var feed: (known: Bool, input: Int?, at: Double)?
    func setFeed(known: Bool, input: Int?) {
        lock.withLock { feed = (known, input, ProcessInfo.processInfo.systemUptime) }
    }
    func clearFeed() { lock.withLock { feed = nil } }

    /// Whether this switcher input is on program: from tally when the switcher sends it, then
    /// from the program feed, then from what Spotter itself last took.
    func isOnProgram(_ input: Int) -> Bool {
        let tally = self.tally
        if tally.isReceiving() { return tally.isOnProgram(input: input) }
        let f = lock.withLock { feed }
        if let f, f.known, ProcessInfo.processInfo.systemUptime - f.at < 2 { return f.input == input }
        return taken == input
    }

    func setPretend(_ id: UUID, _ on: Bool) { lock.withLock { if on { pretend.insert(id) } else { pretend.remove(id) } } }
    func isPretending(_ id: UUID) -> Bool { lock.withLock { pretend.contains(id) } }
}

/// How someone is pushing a camera right now.
struct DriveWish: Equatable {
    var pan: Double, tilt: Double, zoom: Double
    var isStill: Bool { pan == 0 && tilt == 0 && zoom == 0 }
}

@MainActor
@Observable
final class AppModel {
    private(set) var settings: SpotterSettings
    private(set) var snapshots: [UUID: OperatorSnapshot] = [:]
    var switcherMessage: String?
    private(set) var isSendingSwitcherCommand = false
    private(set) var findingStream: Set<UUID> = []
    private(set) var findResults: [UUID: String] = [:]
    /// Network auto-find.
    private(set) var discoveredDevices: [FoundDevice] = []
    private(set) var scanningNetwork = false
    private(set) var lastScanRange: String?
    private(set) var lastScanNote: String?
    /// Refreshed with the pictures, so the screen notices tally starting or stopping.
    private(set) var tallyIsReceiving = false
    private(set) var workspaceProgram: Set<Int> = []
    private(set) var workspaceOutput = WorkspaceOutput()
    var deskProgram: Set<Int> {
        workspaceOutput.displayed(real: workspaceProgram, rehearsal: rehearsal)
    }

    func acknowledgeTakeProblem() { workspaceOutput.acknowledge() }
    private(set) var suggestedInput: Int?
    private(set) var autoSwitchCountdown: Int?
    private(set) var lowerThirdOn = false
    private(set) var activeKeys: Set<Int> = []
    /// How the connection to an ATEM is going; nil with any other switcher.
    var atem: AtemStatus?
    /// Someone changed the lyrics key while lyrics were on the screen.
    var lyricsWarning: String?
    @ObservationIgnored var lyricsWrongSince: Double?
    private(set) var timeline: [ServiceEvent] = []
    private(set) var rehearsal = false
    private(set) var autoArmed = false
    private(set) var cueFollowing = false
    private(set) var activeSlide: CueSources.ActiveSlide?
    private(set) var cueConnection: String?
    private(set) var cueProblem: String?
    private(set) var directorReason: String?
    private(set) var recoveryNeeded = false
    private(set) var recoveryReady = false
    private(set) var recoveryPreparing = false
    private(set) var cueProgress = CueProgress()
    private(set) var cueStartedAt: Date?
    @ObservationIgnored private var recoveryPrep: ShotReference?
    @ObservationIgnored private var cuePrep: ShotReference?
    /// A move a run-of-show cue got ready: that camera waits at its start and plays when live.
    @ObservationIgnored private var cueMove: MoveReference?
    /// Moves someone pressed Play on (camera → move), until "Let Spotter drive" or a mode change.
    private(set) var playingMoves: [UUID: UUID] = [:]
    @ObservationIgnored private var lastProgramInputs: Set<Int> = []
    @ObservationIgnored private var lastReceivedTally = false
    @ObservationIgnored private var lastProposal: Int?
    @ObservationIgnored private var cuePoll: Task<Void, Never>?
    @ObservationIgnored private var cueChanges = ProPresenterSlideChanges()
    /// A lyrics key repair on its way to the switcher, and the key it will turn on at the end.
    @ObservationIgnored var keyTask: Task<Void, Never>?
    @ObservationIgnored var keyComingOn: Int?
    @ObservationIgnored var lyricsWatch = LyricsWatch()
    @ObservationIgnored private var pendingLyricsKey: (key: Int, show: Bool, expiresAt: Double)?
    @ObservationIgnored private lazy var journal = ServiceJournal(settingsURL: store.url)
    var proPresenterStatus: String? {
        activeSlide.map { "ProPresenter · \($0.presentation)" } ?? cueConnection
    }
    private(set) var remoteControlProblem: String?

    // Recording and going live (AppModel+Recording.swift).
    var recorders: [RecordingWatch.Recorder] = []
    var stream: StreamReport?
    var recordingWarnings: [RecordingWarning] = []
    /// What the last press couldn't do.
    var recordingMessage: String?
    var recordingBusy = false
    var streamBusy = false
    /// How long it's been going, if Spotter saw it start.
    var recordingSeconds: Int?
    var streamSeconds: Int?
    var soundStatus: SoundStatus?
    @ObservationIgnored var recordingWatch = RecordingWatch()
    @ObservationIgnored var soundWatch = SoundWatch()
    /// Which ATEM was asked for its sound levels, and whether they're wanted.
    @ObservationIgnored var soundAsked: (of: AtemClient, on: Bool)?
    /// The Web Presenter or Streaming Encoder that Go live starts.
    @ObservationIgnored var encoder: EncoderClient?
    @ObservationIgnored var decks: [UUID: HyperDeckClient] = [:]
    @ObservationIgnored var firstPress: (what: String, at: Double)?

    // Learning the room (AppModel+Room.swift).
    var roomLearningSince: Date?
    var roomReadings = 0
    var roomPictureCount = 0
    var placeProposals: [PlaceProposal] = []
    var roomStatus: String?
    var namingPlaces = false
    var claudeReady = ClaudeKey.credential() != nil
    @ObservationIgnored var roomTask: Task<Void, Never>?
    @ObservationIgnored lazy var roomLog = RoomLog(settingsURL: store.url)
    @ObservationIgnored lazy var learnedStore = LearnedStore(settingsURL: store.url)
    @ObservationIgnored lazy var programLog = ProgramLog(settingsURL: store.url)
    @ObservationIgnored let roomPictures: FramePictures = {
        let p = FramePictures()
        p.maxWidth = 640
        p.minInterval = 0
        p.quality = 0.6
        return p
    }()

    // Learn mode (AppModel+Learn.swift).
    var learnSession: LearnSessionState?
    var learnSessions: [LearnSessionSummary] = []
    var learnAnalysing: Set<URL> = []
    var learnStatus: String?
    @ObservationIgnored var learnTask: Task<Void, Never>?
    @ObservationIgnored var learnWatch = LearnWatch()
    @ObservationIgnored let learnPictures: FramePictures = {
        let p = FramePictures()
        p.maxWidth = 640
        p.minInterval = 0
        p.quality = 0.6
        return p
    }()

    // The room survey (AppModel+Survey.swift).
    var survey: SurveyProgress?
    var surveyStatus: String?
    @ObservationIgnored var surveyTask: Task<Void, Never>?
    @ObservationIgnored var surveyJobs: [UUID: CameraJob] = [:]
    @ObservationIgnored var surveyStopRequested = false
    @ObservationIgnored let surveyPictures: FramePictures = {
        let p = FramePictures()
        p.maxWidth = 1280
        p.minInterval = 0
        p.quality = 0.7
        return p
    }()

    // Color, brightness, focus and matching (AppModel+Picture.swift).
    var pictures: [UUID: PictureDesk] = [:]
    /// What the graphs on an open camera page show.
    var colorReadings: [UUID: ColorReading] = [:]
    /// Cameras that aren't focusing by themselves.
    var focusByHand: Set<UUID> = []
    /// Goes up when a saved shot gets a new picture, so its button redraws.
    var shotPictureCount = 0
    @ObservationIgnored lazy var shotPictures = ShotPictures(settingsURL: store.url)
    @ObservationIgnored var shotRest: [UUID: PTZPosition] = [:]
    @ObservationIgnored var pictureQueue: [UUID: [PictureChange]] = [:]
    @ObservationIgnored var pictureSending: Set<UUID> = []
    @ObservationIgnored var focusChain: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var matchTasks: [UUID: Task<PictureMatcher.Result, Never>] = [:]
    /// While every other camera is matched to one: which one, and which is being changed.
    @ObservationIgnored var matchingOthers: (to: UUID, now: UUID)?
    @ObservationIgnored let pictureMeter = PictureMeter()
    @ObservationIgnored private var driveWishes: [UUID: DriveWish] = [:]
    @ObservationIgnored private var drivesBeingSent: Set<UUID> = []

    @ObservationIgnored let store = SettingsStore()
    @ObservationIgnored var operators: [UUID: CameraOperator] = [:]
    @ObservationIgnored private var tslListener: TSLListener?
    // The program feed (AppModel+ProgramFeed.swift).
    var programReading: ProgramReading = .unsure
    var programFrozen = false
    var programFeedStatus: String?
    /// What the program feed's input answered at each try (shown in Setup, also in the log).
    var programFeedDetails: [String] = []
    var programFrame: CVPixelBuffer?
    @ObservationIgnored var programSource: ProgramFeedSource?
    var programWatcher: ProgramWatcher?
    @ObservationIgnored var programLogAt = 0.0
    @ObservationIgnored var programStartedAt = Date.distantPast
    @ObservationIgnored var programLoggedPosition: PTZPosition?
    @ObservationIgnored var programTicks = 0
    @ObservationIgnored private(set) var link: (any SwitcherLink)?
    @ObservationIgnored let onAir = OnAirState()
    @ObservationIgnored private var refreshTimer: Timer?
    @ObservationIgnored private var autoDirector = AutoDirector()
    @ObservationIgnored private var remoteServer: RemoteControlServer?
    @ObservationIgnored var companionServer: HTTPServer?
    @ObservationIgnored var pairingDesk = PairingDesk()
    @ObservationIgnored var nudgeWatch = NudgeWatch()
    @ObservationIgnored let framePictures = FramePictures()
    @ObservationIgnored let lookPictures: FramePictures = {
        let p = FramePictures()
        p.maxWidth = 1024
        p.minInterval = 0
        p.quality = 0.7
        return p
    }()
    @ObservationIgnored var relayTunnel: RelayTunnel?
    @ObservationIgnored var connectorAuth = ConnectorAuth()
    /// How the connection to the relay is doing, when "Use from anywhere" is on.
    private(set) var relayStatus: String?
    private(set) var relayConnected = false
    /// The open Claude connect code, shown on the Phone setup page.
    private(set) var connectCode: PairingDesk.Code?
    private(set) var companionProblem: String?
    /// The open pairing code, shown on the Phone setup page until it's used or runs out.
    private(set) var pairingCode: PairingDesk.Code?
    /// The name of the phone that paired most recently, for a moment of confirmation.
    private(set) var justPaired: String?
    // Listening to the director (AppModel+Voice.swift).
    @ObservationIgnored var voiceInput: VoiceInput?
    @ObservationIgnored var voiceListeners: [Int: CallListener] = [:]
    @ObservationIgnored var voiceVocab = CallVocabulary(sources: [])
    @ObservationIgnored var voiceLoudAt = 0.0
    @ObservationIgnored var voiceStartedAt = 0.0
    @ObservationIgnored var voiceLevelShownAt = 0.0
    /// The last few things heard, live, never saved.
    var voiceHeard: [String] = []
    /// What Spotter last did (or would have done) about a call.
    var voiceLastAction: String?
    var voiceLevel: Double = -160
    var voiceProblem: String?
    var voiceListening = false
    var voiceReadied: ReadiedSource?
    /// The Director desk shows what was readied by voice; the count changes with each one.
    var voiceStagedID: UUID?
    var voiceStageCount = 0
    @ObservationIgnored var voiceHeardStretches: [Int] = []
    /// Events from an input that's since been stopped are ignored.
    @ObservationIgnored var voiceGeneration = 0
    /// Called switcher work, one after another in the order called.
    @ObservationIgnored var voiceWork: Task<Void, Never>?
    /// Sources a spoken take is on its way to.
    @ObservationIgnored var voiceQueuedTakes: [UUID] = []
    @ObservationIgnored var voiceFadedAt: Double?
    /// No sound from the input for a while.
    var voiceQuiet = false
    private var tally: TallyBoard { onAir.tally }

    init() {
        settings = store.load()
        timeline = journal.load()
    }

    // MARK: - Life cycle

    func start() {
        guard refreshTimer == nil else { return }
        for c in settings.cameras { startOperator(c) }
        applyMode()
        restartSwitcher()
        restartRecorders()
        restartProPresenter()
        restartRemoteControl()
        restartCompanion()
        restartProgramFeed()
        startLearning()
        restartVoice()
        refreshTimer = Timer.steady(every: 1.0 / 12) { [weak self] in self?.refresh() }
        for c in settings.cameras where c.kind == .network && !c.host.isEmpty && c.streamURL.isEmpty {
            findStream(for: c.id)
        }
        if settings.discovery.scanOnLaunch {
            Task { await findDevices() }
        }
    }

    func shutdown() {
        endLearnSessionForQuit()
        cuePoll?.cancel()
        refreshTimer?.invalidate()
        operators.values.forEach { $0.stop() }
        tslListener?.stop()
        remoteServer?.stop()
        companionServer?.stop()
        relayTunnel?.stop()
        programSource?.stop()
        voiceInput?.stop()
        // An ATEM key that's still fading gives the panel its next transition back first.
        if let atem = link as? AtemClient {
            let done = DispatchSemaphore(value: 0)
            Task.detached { await atem.close(); done.signal() }
            _ = done.wait(timeout: .now() + 4)
        }
    }

    private func refresh() {
        var s: [UUID: OperatorSnapshot] = [:]
        for (id, op) in operators { s[id] = op.snapshot() }
        recordChanges(from: snapshots, to: s)
        snapshots = s
        // A third of the refreshes: four comparisons a second.
        programTicks += 1
        if programTicks % 3 == 0 { tickProgramFeed(); updateRecording(); tickVoice() }
        let receiving = tally.isReceiving()
        let inputs = receiving ? Set(tally.programInputs) : []
        if inputs != workspaceProgram { workspaceProgram = inputs }
        if let pending = workspaceOutput.pending {
            workspaceOutput.observe(program: inputs, receiving: receiving, now: ProcessInfo.processInfo.systemUptime)
            if let problem = workspaceOutput.problem { record(problem) }
            else if workspaceOutput.pending == nil { record("Tally confirmed " + pending.choice.button.name) }
        }
        if receiving != tallyIsReceiving {
            tallyIsReceiving = receiving
            if !receiving { autoArmed = false }
            record(receiving ? "Switcher tally connected" : "Switcher tally lost")
        }
        if receiving {
            lastReceivedTally = true
            lastProgramInputs = inputs
        }
        updateAtem()
        updateRecovery(s)
        stopQuietNudges()
        applyPendingLyricsKey()
        watchForLyrics()
        updateAutoDirector(snapshots: s)
        if programTicks % 24 == 0 { pictureShots() }
        if programTicks % 240 == 60 { checkFocus() }
    }

    private func updateAutoDirector(snapshots s: [UUID: OperatorSnapshot]) {
        guard settings.switcher.enabled else {
            suggestedInput = nil
            autoSwitchCountdown = nil
            return
        }
        let candidates: [AutoDirector.Candidate] = settings.cameras.compactMap { c in
            guard let input = c.switcherInput, let snap = s[c.id] else { return nil }
            let job = settings.job(for: settings.mode, camera: c)
            let eligible: Bool
            if rehearsal { eligible = true }
            else if case .follow = job { eligible = snap.status.targetID != nil }
            else { eligible = true }
            // Nobody told Spotter what a hand-pointed one shows, so it never picks it. It still has to know it's live.
            let ready = eligible && c.turns && !snap.paused && snap.controlProblem == nil
                && snap.status.tone != .problem && snap.status.tone != .waiting
            let privacy = InvitationPrivacy.concern(mode: settings.mode, job: job, shots: c.shots, moves: c.moves,
                                                    position: snap.recentPosition ?? snap.position)
            return AutoDirector.Candidate(input: input, onAir: snap.onAir, hasFreshVideo: snap.frame != nil,
                                          isMovingToShot: snap.isMovingToShot, isReady: ready,
                                          hasTarget: snap.status.targetID != nil, job: job, privacySafe: privacy == nil)
        }
        autoDirector.holdSeconds = Double(min(90, max(5, settings.worshipHoldSeconds)))
        var inputWeights: [Int: Double] = [:]
        var transWeights: [Int: [Int: Double]] = [:]
        var modeHolds: [ServiceMode: Int] = [:]
        if let prefs = settings.directorPreferences {
            let inputByID = Dictionary(uniqueKeysWithValues: settings.cameras.compactMap { c in
                c.switcherInput.map { (c.id.uuidString, $0) }
            })
            for (camID, w) in prefs.cameraWeights {
                if let input = inputByID[camID] { inputWeights[input] = w }
            }
            for (fromID, tos) in prefs.transitionWeights {
                guard let fromIn = inputByID[fromID] else { continue }
                var row: [Int: Double] = [:]
                for (toID, w) in tos {
                    if let toIn = inputByID[toID] { row[toIn] = w }
                }
                if !row.isEmpty { transWeights[fromIn] = row }
            }
            for (raw, secs) in prefs.modeHoldSeconds {
                if let m = ServiceMode(rawValue: raw) { modeHolds[m] = secs }
            }
        }
        autoDirector.learnedWeights = inputWeights
        autoDirector.transitionWeights = transWeights
        autoDirector.modeHoldSeconds = modeHolds
        let canAutoTake = autoArmed && settings.switcher.autoSwitchModes.contains(settings.mode) && !rehearsal && !recoveryNeeded && tallyIsReceiving
            && !isLearningService && programCameraCount == 1 && !isSendingSwitcherCommand && link != nil
        let decision = autoDirector.step(now: ProcessInfo.processInfo.systemUptime, mode: settings.mode,
                                         autoTakeEnabled: canAutoTake,
                                         autoTakeModes: settings.switcher.autoSwitchModes, candidates: candidates)
        suggestedInput = decision.suggestedInput
        directorReason = decision.reason.map { "\($0) · stable \(decision.stableSeconds)s" }
        if decision.suggestedInput == nil { lastProposal = nil }
        if rehearsal, decision.stableSeconds >= 2, let input = decision.suggestedInput, lastProposal != input {
            lastProposal = input
            let source = switcherButtons.first { RossTalk.inputNumber($0.source) == input }?.name ?? "Input \(input)"
            record("Rehearsal proposed \(source)")
        }
        autoSwitchCountdown = decision.secondsUntilAutoTake
        if decision.shouldAutoTake, let input = decision.suggestedInput {
            take(RossTalk.input(input))
        }
    }

    // MARK: - Modes

    var mode: ServiceMode { settings.mode }

    func setMode(_ m: ServiceMode) {
        let previous = settings.mode
        settings.mode = m
        if m == .manual && cueFollowing { setCueFollowing(false) }
        autoArmed = false
        recoveryPrep = nil
        cuePrep = nil
        cueMove = nil
        playingMoves = [:]
        autoDirector.reset()
        save()
        applyMode()
        if previous != m { record("Service moment: \(m.title)") }
        noteLearnMoment(m)
        if m == .manual || learnSession?.kind == .service {
            pendingLyricsKey = nil
        } else if previous != m, (previous == .worship || m == .worship),
                  let key = cueSync.worshipKeyer, switcher.make.keys.contains(key) {
            pendingLyricsKey = (key, m == .worship, ProcessInfo.processInfo.systemUptime + 3)
            applyPendingLyricsKey()
        }
        // Songs are about to start: have the key right before anyone turns lyrics on at the panel.
        if previous != m, m == .worship, canRepairByItself, pendingLyricsKey?.key != settings.switcher.keyRepair.key {
            fixLyrics()
        }
    }

    private func applyPendingLyricsKey() {
        guard let pending = pendingLyricsKey else { return }
        if ProcessInfo.processInfo.systemUptime >= pending.expiresAt {
            pendingLyricsKey = nil
            record("Skipped the worship lyrics key because the switcher was busy or unavailable")
            return
        }
        guard rehearsal || (link != nil && !isSendingSwitcherCommand) else { return }
        pendingLyricsKey = nil
        setKey(pending.key, show: pending.show)
    }

    func applyMode() {
        for camera in settings.cameras {
            let prep = [recoveryPrep, cuePrep].compactMap { $0 }.first { $0.cameraID == camera.id }
            var job = settings.job(for: mode, camera: camera)
            if let prep { job = .holdShot(prep.shotID) }
            if let move = cueMove, move.cameraID == camera.id { job = .move(move.moveID, start: .whenLive) }
            if let played = playingMoves[camera.id] { job = .move(played, start: .rightAway) }
            if !camera.turns { job = .stayPut }
            // The room survey steers the cameras it is surveying itself.
            if let surveying = surveyJobs[camera.id] { job = surveying }
            if rehearsal && camera.kind == .network { job = .stayPut }
            // Learn mode: the operators run every camera; Spotter only watches.
            if learnSession?.kind == .service { job = .stayPut }
            operators[camera.id]?.setServiceMode(mode)
            operators[camera.id]?.setFollowFraming(settings.framing(for: mode, camera: camera.id))
            operators[camera.id]?.setJob(job)
        }
    }

    func job(mode: ServiceMode, camera: CameraConfig) -> CameraJob { settings.job(for: mode, camera: camera) }

    func framing(mode: ServiceMode, camera: UUID) -> FollowFraming { settings.framing(for: mode, camera: camera) }

    func setFraming(_ f: FollowFraming, mode: ServiceMode, camera: UUID) {
        settings.setFraming(f, mode: mode, camera: camera)
        save()
        applyMode()
    }

    func setJob(_ j: CameraJob, mode: ServiceMode, camera: UUID) {
        settings.setJob(j, mode: mode, camera: camera)
        save()
        applyMode()
    }

    // MARK: - Cameras

    func camera(_ id: UUID) -> CameraConfig? { settings.cameras.first { $0.id == id } }

    /// Any camera live on the screen right now (then updates wait).
    var cameraIsLive: Bool { snapshots.values.contains { $0.onAir } }

    func updateCamera(_ c: CameraConfig, restart: Bool) {
        guard let i = settings.cameras.firstIndex(where: { $0.id == c.id }) else { return }
        let old = settings.cameras[i]
        let connectionChanged = c.host != old.host || c.make != old.make || c.viscaPort != old.viscaPort || c.framing != old.framing
            || c.streamURL != old.streamURL || c.username != old.username || c.switcherInput != old.switcherInput
        settings.cameras[i] = c
        save()
        noteShotChanges(from: old, to: c)
        if restart || connectionChanged { restartOperator(c) } else { operators[c.id]?.updateConfig(c) }
    }

    func addCamera(practice: Bool) {
        let n = settings.cameras.count + 1
        let c = practice ? CameraConfig(name: "Practice camera (this Mac)", kind: .practice)
                         : CameraConfig(name: "Camera \(n)")
        settings.cameras.append(c)
        save()
        startOperator(c)
        applyMode()
    }

    func removeCamera(_ id: UUID) {
        operators.removeValue(forKey: id)?.stop()
        matchTasks[id]?.cancel()
        for shot in camera(id)?.shots ?? [] { shotPictures.remove(shot.id) }
        pictures[id] = nil
        focusByHand.remove(id)
        settings.cameras.removeAll { $0.id == id }
        settings.factoryPasswordCameras.remove(id.uuidString)
        PasswordStore.setPassword(nil, for: id.uuidString)
        save()
    }

    func password(for id: UUID) -> String { PasswordStore.password(for: id.uuidString) ?? "" }

    func setPassword(_ p: String, for id: UUID) {
        PasswordStore.setPassword(p, for: id.uuidString)
        // A password someone typed isn't the factory one, so clear the note (unless it is a factory one).
        if !DefaultCredentials.isFactoryCameraLogin(user: camera(id)?.username, password: p),
           settings.factoryPasswordCameras.remove(id.uuidString) != nil {
            save()
        }
        if let c = camera(id) { restartOperator(c) }
    }

    func setPaused(_ id: UUID, _ paused: Bool) {
        // Pausing or handing back to Spotter ends a move someone pressed Play on.
        if playingMoves.removeValue(forKey: id) != nil { applyMode() }
        operators[id]?.setPaused(paused)
    }
    func follow(_ id: UUID, trackID: Int?) { operators[id]?.follow(trackID: trackID) }
    func pretendOnAir(_ id: UUID, _ on: Bool) { onAir.setPretend(id, on) }

    /// Manual nudges from the setup screen. Pauses Spotter on that camera so they don't fight.
    func nudge(_ id: UUID, pan: Double, tilt: Double, zoom: Double) {
        let letGo = pan == 0 && tilt == 0 && zoom == 0 && driveWishes[id] != nil
        guard letGo || !rehearsal || camera(id)?.kind == .practice, let op = operators[id] else { return }
        if playingMoves.removeValue(forKey: id) != nil { applyMode() }
        let wasStill = op.snapshot().paused
        op.setPaused(true)
        op.noteDirectedMove()
        driveWishes[id] = DriveWish(pan: pan, tilt: tilt, zoom: zoom)
        sendDrive(id)
        // Pausing a moving camera makes its next steering step send a stop, which would also
        // end this nudge, so say it again once that has gone out.
        if !wasStill {
            Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if driveWishes[id] != nil { sendDrive(id) }
            }
        }
    }

    /// Sends the newest wish, one at a time, so a "let go" can never be overtaken by an older push.
    private func sendDrive(_ id: UUID) {
        guard drivesBeingSent.insert(id).inserted else { return }
        Task {
            var sent: DriveWish?
            while let wish = driveWishes[id], wish != sent, let op = operators[id] {
                await op.ptz.drive(pan: wish.pan, tilt: wish.tilt)
                await op.ptz.zoom(speed: wish.zoom)
                sent = wish
            }
            drivesBeingSent.remove(id)
            if driveWishes[id]?.isStill == true { driveWishes[id] = nil }
        }
    }

    func saveShot(_ id: UUID, name: String) async -> Bool {
        guard let op = operators[id], let p = await op.freshPosition(), var c = camera(id), c.turns else { return false }
        c.shots.append(SavedShot(name: name.isEmpty ? "Shot \(c.shots.count + 1)" : name, position: p))
        updateCamera(c, restart: false)
        return true
    }

    /// Fixes the stage area to the room, from where the camera is pointing now.
    func pinStage(_ id: UUID, draft: StageZone) async -> Bool {
        guard let op = operators[id], let p = await op.freshPosition(), var c = camera(id) else { return false }
        c.stageZone = draft.pinning(cameraAt: p, lens: c.lens ?? .marshallGuess)
        updateCamera(c, restart: false)
        return true
    }

    func goToShot(_ id: UUID, shot: SavedShot) {
        guard camera(id)?.turns == true else { return }
        goToFraming(id, shot.position)
    }

    func goToFraming(_ id: UUID, _ position: PTZPosition) {
        guard !rehearsal || camera(id)?.kind == .practice, let op = operators[id] else { return }
        if playingMoves.removeValue(forKey: id) != nil { applyMode() }
        let wasStill = op.snapshot().paused
        op.setPaused(true)
        op.noteDirectedMove()
        Task {
            // Pausing a moving camera makes its next steering step send a stop. Let that go
            // out first, or it cancels this glide partway.
            if !wasStill { try? await Task.sleep(nanoseconds: 250_000_000) }
            await op.ptz.move(to: position, speed: 0.5)
        }
    }

    func deleteShot(_ id: UUID, shot: SavedShot) {
        guard var c = camera(id) else { return }
        c.shots.removeAll { $0.id == shot.id }
        updateCamera(c, restart: false)
    }

    func updateShotPosition(_ id: UUID, shot: SavedShot) async -> Bool {
        guard let op = operators[id], let p = await op.freshPosition(), var c = camera(id),
              let idx = c.shots.firstIndex(where: { $0.id == shot.id }) else { return false }
        c.shots[idx].position = p
        updateCamera(c, restart: false)
        return true
    }

    // MARK: - Moves

    /// Play a move now (main screen, Stream Deck, or Try it). It plays smoothly from wherever the
    /// camera is if it's live; off air it first goes to the start. "Let Spotter drive" ends it.
    func playMove(_ id: UUID, move: SavedMove) {
        guard !rehearsal || camera(id)?.kind == .practice, operators[id] != nil, camera(id)?.turns == true else { return }
        playingMoves[id] = move.id
        applyMode()
        operators[id]?.setPaused(false)
        record("Playing “\(move.name)” on \(camera(id)?.name ?? "a camera")")
    }

    /// Stops a move (or anything else) on this camera and holds it still.
    func stopCamera(_ id: UUID) { setPaused(id, true) }

    func isPlayingMove(_ id: UUID, move: SavedMove) -> Bool { playingMoves[id] == move.id }

    /// New move starting and ending at the camera's current view; set the end next.
    func addMove(_ id: UUID, name: String) async -> SavedMove? {
        guard let op = operators[id], let p = await op.freshPosition(), var c = camera(id), c.turns else { return nil }
        let move = SavedMove(name: name.isEmpty ? "Move \(c.moves.count + 1)" : name, start: p, end: p)
        c.moves.append(move)
        updateCamera(c, restart: false)
        return move
    }

    /// Saves the camera's current view as the start or the end of a move.
    func setMoveFramingFromCamera(_ id: UUID, move: SavedMove, end: Bool) async -> Bool {
        guard let op = operators[id], let p = await op.freshPosition() else { return false }
        var m = move
        if end { m.end = p } else { m.start = p }
        updateMove(id, m)
        return true
    }

    func updateMove(_ id: UUID, _ move: SavedMove) {
        guard var c = camera(id), let i = c.moves.firstIndex(where: { $0.id == move.id }) else { return }
        var m = move
        m.name = m.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? c.moves[i].name : m.name
        c.moves[i] = m
        updateCamera(c, restart: false)
    }

    func deleteMove(_ id: UUID, move: SavedMove) {
        guard var c = camera(id) else { return }
        c.moves.removeAll { $0.id == move.id }
        playingMoves = playingMoves.filter { $0.value != move.id }
        updateCamera(c, restart: false)
        applyMode()
    }

    /// Shortest and longest this move can take on this camera.
    func moveDurationRange(_ id: UUID, move: SavedMove) -> ClosedRange<Double> {
        let profile = operators[id]?.ptz.profile ?? .marshallCV630
        return MovePlan.durationRange(from: move.start, to: move.end, profile: profile)
    }

    func renameShot(_ id: UUID, shot: SavedShot, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var c = camera(id),
              let idx = c.shots.firstIndex(where: { $0.id == shot.id }) else { return }
        c.shots[idx].name = trimmed
        updateCamera(c, restart: false)
    }

    /// Says what a saved shot points at, for the room map and the invitation rule.
    func setShotPlace(_ id: UUID, shot: SavedShot, to place: PlaceKind?) {
        guard var c = camera(id), let idx = c.shots.firstIndex(where: { $0.id == shot.id }),
              c.shots[idx].place != place else { return }
        c.shots[idx].place = place
        updateCamera(c, restart: false)
        if place == .congregation { record("“\(shot.name)” on \(c.name) marked as the congregation") }
    }

    func reconnectVideo(_ id: UUID) {
        guard let c = camera(id) else { return }
        restartOperator(c)
    }

    /// Someone said what make a camera is: set it up that way and look for its video.
    func chooseMake(_ make: CameraMake, for id: UUID) {
        guard var c = camera(id), c.make != make else { return }
        c.use(make)
        updateCamera(c, restart: true)
        findStream(for: id, makeIsChosen: true)
    }

    static let noVideo = "Blackmagic cameras don't send Spotter a picture. Color, brightness and focus work without one."

    /// Looks for the camera's video address and login, trying its make's usual ones. A camera
    /// nobody has set up yet is first asked what make it is, unless someone just chose one.
    func findStream(for id: UUID, makeIsChosen: Bool = false) {
        guard let c = camera(id), !c.host.isEmpty, !findingStream.contains(id) else { return }
        guard c.make.sendsVideo else { findResults[id] = Self.noVideo; return }
        findingStream.insert(id)
        findResults[id] = "Looking for the video…"
        let pw = password(for: id)
        Task {
            var make = c.make
            let canGuess = !makeIsChosen && c.make == .marshall && c.isFresh
                && c.viscaPort == c.make.controlPort && c.framing == c.make.framing
            if canGuess, let told = await CameraDetector().make(of: c.host) { make = told }
            if !make.sendsVideo {
                findingStream.remove(id)
                guard var cam = camera(id), cam.host == c.host, cam.make == c.make, cam.streamURL.isEmpty else { return }
                cam.use(make)
                findResults[id] = "This is a \(make.shortName) camera. " + Self.noVideo
                updateCamera(cam, restart: true)
                return
            }
            let result = await StreamFinder.find(host: c.host, make: make, user: c.username.isEmpty ? nil : c.username,
                                                 password: c.username.isEmpty ? nil : pw)
            findingStream.remove(id)
            guard var cam = camera(id), cam.host == c.host, cam.username == c.username,
                  cam.make == c.make, cam.streamURL == c.streamURL, password(for: id) == pw else {
                findResults.removeValue(forKey: id)
                return
            }
            if make != cam.make { cam.use(make) }
            switch result {
            case .success(let f):
                cam.streamURL = f.url
                if canGuess { cam.learnMake(fromStream: f.url) }
                if let u = f.user, cam.username.isEmpty {
                    cam.username = u
                    PasswordStore.setPassword(f.password, for: id.uuidString)
                }
                // Note when it only connected because the device is still on its factory login.
                if DefaultCredentials.isFactoryCameraLogin(user: f.user, password: f.password) {
                    settings.factoryPasswordCameras.insert(id.uuidString)
                } else {
                    settings.factoryPasswordCameras.remove(id.uuidString)
                }
                findResults[id] = "Found the video (\(f.codec == .h264 ? "H.264" : "H.265"))."
                    + (cam.make == c.make ? "" : " It's a \(cam.make.shortName) camera.")
                updateCamera(cam, restart: true)
            case .failure(let e):
                findResults[id] = (cam.make == c.make ? "" : "This is a \(cam.make.shortName) camera. ")
                    + (e.errorDescription ?? "Couldn't find the video.")
                    + (cam.make == .canon && cam.username.isEmpty ? " Type the login you made on the camera." : "")
                if cam.make != c.make { updateCamera(cam, restart: true) }
            }
        }
    }

    // MARK: - Finding devices on the network

    /// Looks around the Mac's network for cameras and switchers and keeps the found list fresh.
    func findDevices() async {
        guard !scanningNetwork else { return }
        let (hosts, range, selfIP) = LocalNetwork.subnetHosts()
        guard !hosts.isEmpty else {
            lastScanNote = "Couldn't work out this Mac's network, so there's nothing to look through."
            return
        }
        scanningNetwork = true
        lastScanRange = range
        lastScanNote = "Looking through \(hosts.count) addresses on your network…"
        let found = await DeviceScanner(prober: NWPortProber(), detector: CameraDetector(), atem: NWAtemProber(), hyperDeck: NWHyperDeckProber(), encoder: NWEncoderProber(), blackmagicCamera: HTTPBlackmagicCameraProber()).scan(hosts: hosts)
        scanningNetwork = false
        discoveredDevices = found
        let fresh = found.filter { !alreadyAdded($0) }.count
        if found.isEmpty {
            lastScanNote = "No cameras, switchers or recorders answered on your network\(selfIP.map { " (this Mac is \($0))" } ?? "")."
        } else {
            lastScanNote = "Found \(found.count) device\(found.count == 1 ? "" : "s")"
                + (fresh == 0 ? ", all already added." : ", \(fresh) new.")
        }
    }

    /// Adds a found device and connects it, trying the factory login so it works with no password set.
    @discardableResult
    func addFoundDevice(_ d: FoundDevice) -> String {
        if alreadyAdded(d) { return "\(d.name) is already set up." }
        switch d.kind {
        case .camera:
            let used = Set(settings.cameras.compactMap { $0.switcherInput })
            let nextInput = (1...64).first { !used.contains($0) }
            let n = settings.cameras.count + 1
            var cam = CameraConfig(name: "Camera \(n)", host: d.host,
                                   viscaPort: d.viscaPort ?? Int(ViscaIP.defaultPort), switcherInput: nextInput)
            cam.kind = .network
            if let make = d.make { cam.use(make) }
            settings.cameras.append(cam)
            save()
            startOperator(cam)
            applyMode()
            findStream(for: cam.id)   // tries the factory logins; flags a factory password if that's what works
            return "Added \(cam.name) at \(d.host)" + (cam.make.sendsVideo ? " and looking for its video and login now." : ". It's a \(cam.make.shortName) camera: a person points it, and Spotter looks after its color, brightness and focus.")
        case .switcher:
            var s = settings.switcher
            s.use(d.switcherMake ?? .ross)
            s.host = d.host
            s.port = d.controlPort ?? s.make.defaultPort
            s.enabled = true
            updateSwitcher(s)
            return "Set the switcher to \(d.host) and turned it on."
        case .recorder:
            var c = settings.recording
            let n = (1...).first { n in !c.hyperDecks.contains { $0.name == (n == 1 ? "HyperDeck" : "HyperDeck \(n)") } }!
            let deck = HyperDeckConfig(name: n == 1 ? "HyperDeck" : "HyperDeck \(n)", host: d.host, port: d.controlPort ?? Int(HyperDeckClient.defaultPort))
            c.hyperDecks.append(deck)
            updateRecordingSettings(c)
            return "Added \(deck.name) at \(d.host). The Record button starts it."
        case .encoder:
            var c = settings.recording
            c.encoderHost = d.host
            c.encoderPort = d.controlPort ?? Int(EncoderClient.defaultPort)
            updateRecordingSettings(c)
            return "The Go live button now starts the one at \(d.host)."
        }
    }

    func setScanOnLaunch(_ on: Bool) {
        guard settings.discovery.scanOnLaunch != on else { return }
        settings.discovery.scanOnLaunch = on
        save()
    }

    /// Asks the camera a harmless question to see if control works.
    func checkControl(_ id: UUID) async -> String {
        guard let c = camera(id) else { return "" }
        if c.kind == .practice { return "The practice camera is built in; nothing to check." }
        guard !c.host.isEmpty else { return "Type the camera's address first." }
        guard (1...65535).contains(c.viscaPort) else {
            return "Enter a control port from 1 to 65535."
        }
        do {
            let p = try await c.makePTZ(password: password(for: id)).readPosition()
            guard c.turns else { return "Control works. Spotter can change this camera's color, brightness and focus." }
            return "Control works. The camera is at pan \(p.pan), tilt \(p.tilt), zoom \(p.zoom)."
        } catch let e as BlackmagicError {
            return e == .noAnswer ? "No answer from the camera. Check the address, and that its web media manager is on (port \(c.viscaPort))." : e.localizedDescription
        } catch let e as CanonError {
            guard e == .noAnswer else { return e.localizedDescription }
            return "No answer from the camera. Check the address, and that its web page opens (port \(c.viscaPort))."
        } catch {
            return "No answer to control commands. Check the address, and that VISCA over IP is on (port \(c.viscaPort))."
        }
    }

    private func startOperator(_ c: CameraConfig) {
        guard let op = makeOperator(c) else { return }
        let input = c.switcherInput
        let id = c.id
        let state = self.onAir
        op.isOnAir = {
            if state.isPretending(id) { return true }
            guard let input else { return false }
            return state.isOnProgram(input)
        }
        op.shouldHoldForRecovery = {
            if let holdInput = state.holdCamerasOnInput, state.isOnProgram(holdInput) {
                return true
            }
            return input.map { state.holdsForRecovery($0) } ?? false
        }
        op.isInTransition = { input.map { state.protects($0) } ?? false }
        operators[c.id] = op
        op.start()
        applyMode()
    }

    private func restartOperator(_ c: CameraConfig) {
        guard let old = operators.removeValue(forKey: c.id) else {
            startOperator(c)
            return
        }
        // Wait for the old one's stop to reach the camera, or it lands after the new
        // operator's first glide and halts it.
        let stopped = old.stop()
        let id = c.id
        Task { @MainActor [weak self] in
            await stopped.value
            guard let self, self.operators[id] == nil, let latest = self.camera(id) else { return }
            self.startOperator(latest)
        }
    }

    private func makeOperator(_ c: CameraConfig) -> CameraOperator? {
        switch c.kind {
        case .practice:
            let head = VirtualPTZ(wideFactor: 1.6, maxZoomFactor: 3, maxPanRate: 0.4)
            // A second one starts out too warm and dark, so matching can be tried with no gear.
            if settings.cameras.first(where: { $0.kind == .practice })?.id != c.id {
                head.picture.set(.whiteBalance(.outdoor))
                head.picture.set(.value(.brightness, 2))
            }
            return CameraOperator(config: c, ptz: head, video: PracticeCameraSource(head: head))
        case .network:
            guard !c.host.isEmpty else { return nil }
            let pw = password(for: c.id)
            let ptz = c.makePTZ(password: pw)
            let video = RTSPURL(c.streamURL, user: c.username.isEmpty ? nil : c.username, password: pw.isEmpty ? nil : pw)
                .map { RTSPVideoSource(url: $0) }
            return CameraOperator(config: c, ptz: ptz, video: video)
        }
    }

    // MARK: - Switcher

    var switcher: SwitcherConfig { settings.switcher }

    func updateProgramFeed(_ c: ProgramFeedConfig) {
        guard c != settings.programFeed else { return }
        settings.programFeed = c
        save()
        restartProgramFeed()
    }

    func updateSwitcher(_ s: SwitcherConfig) {
        let restart = s.host != settings.switcher.host || s.port != settings.switcher.port
            || s.tallyPort != settings.switcher.tallyPort || s.enabled != settings.switcher.enabled
            || s.me != settings.switcher.me || s.make != settings.switcher.make
        settings.switcher = s
        if !s.autoSwitchModes.contains(settings.mode) { autoArmed = false }
        onAir.setHoldInput(s.holdCamerasOnInput)
        save()
        if restart { restartSwitcher() }
    }

    private func restartSwitcher() {
        tslListener?.stop()
        tslListener = nil
        if let previous = link { Task { await previous.close() } }
        link = nil
        cancelKeyRepair()
        lyricsWatch = LyricsWatch()
        onAir.resetSwitcher(inputs: settings.switcher.make.inputs)
        pendingLyricsKey = nil
        lastReceivedTally = false
        lastProgramInputs = []
        autoArmed = false
        tallyIsReceiving = false
        workspaceProgram = []
        workspaceOutput = WorkspaceOutput()
        autoDirector.reset()
        isSendingSwitcherCommand = false
        switcherMessage = nil
        lowerThirdOn = false
        activeKeys.removeAll()
        let s = settings.switcher
        onAir.setHoldInput(s.holdCamerasOnInput)
        guard s.enabled else { return }
        switch s.make {
        case .ross:
            let l = TSLListener(port: UInt16(clamping: s.tallyPort), board: tally)
            l.start()
            tslListener = l
            if !s.host.isEmpty { link = RossLink(host: s.host, port: UInt16(clamping: s.port), me: s.me) }
        case .atem:
            guard !s.host.isEmpty else { return }
            let client = AtemClient(host: s.host, port: UInt16(clamping: s.port), me: s.me, board: tally)
            link = client
            Task { await client.start() }
        }
    }

    var tallyProblem: String? { tslListener?.problem }

    /// The buttons on the easy switcher strip: cameras with an input, then extra sources.
    var switcherButtons: [SwitcherButtonConfig] {
        let cams = settings.cameras.compactMap { c in
            c.switcherInput.map { SwitcherButtonConfig(id: c.id, name: c.name, source: RossTalk.input($0)) }
        }
        return cams + settings.switcher.extraSources
    }

    /// Read the board again at click time, including after a warning dialog.
    /// `byVoice`: the director chose the transition, so `choice.mix` may differ from the setting.
    @discardableResult
    func takeFromWorkspace(_ choice: WorkspaceTake, byVoice: Bool = false) -> Bool {
        let real = tally.isReceiving() ? Set(tally.programInputs) : []
        guard !isSendingSwitcherCommand, switcher.enabled, !autoArmed,
              choice.mode == mode, choice.rehearsal == rehearsal,
              byVoice || choice.mix == switcher.smoothTakes, choice.make == switcher.make,
              choice.isAvailable(buttons: switcherButtons,
                                 program: workspaceOutput.displayed(real: real, rehearsal: rehearsal)) else { return false }
        guard rehearsal || link != nil else {
            switcherMessage = "Set up the switcher’s address in Setup before taking a shot."
            return false
        }
        guard workspaceOutput.begin(choice, now: ProcessInfo.processInfo.systemUptime, frames: mixFrames) else { return false }
        take(choice.button.source, mix: byVoice ? choice.mix : nil)
        return true
    }

    /// Turns automatic switching off because the director took a shot by voice.
    func disarmForDirector() -> Bool {
        guard autoArmed else { return false }
        autoArmed = false
        autoDirector.reset()
        record("The director took a shot, so automatic switching is off")
        return true
    }

    /// Why a source mustn't go live during the invitation, if it mustn't.
    func invitationConcern(for source: String) -> String? {
        guard !isOnProgram(source), let input = RossTalk.inputNumber(source),
              let camera = settings.cameras.first(where: { $0.switcherInput == input }) else { return nil }
        if !camera.turns {
            return settings.mode == .invitation ? "It's the invitation, and a person points \(camera.name). Make sure it isn't showing the congregation." : nil
        }
        if let concern = InvitationPrivacy.concern(mode: settings.mode, job: settings.job(for: settings.mode, camera: camera),
                                                   shots: camera.shots, moves: camera.moves,
                                                   position: snapshots[camera.id]?.recentPosition ?? snapshots[camera.id]?.position) {
            return "It's the invitation and \(camera.name) may show the congregation. \(concern)"
        }
        return nil
    }

    func isOnProgram(_ source: String) -> Bool {
        guard let n = switcher.make.tallyNumber(source) else { return false }
        return onAir.isOnProgram(n)
    }

    func isOnPreview(_ source: String) -> Bool {
        guard let n = switcher.make.tallyNumber(source), tally.isReceiving() else { return false }
        return tally.isOnPreview(input: n)
    }

    var nextSwitcherButton: SwitcherButtonConfig? {
        let preview = tally.previewInputs
        guard tally.isReceiving(), preview.count == 1, let input = preview.first else { return nil }
        return switcherButtons.first { RossTalk.inputNumber($0.source) == input }
    }

    func takeWarning(for source: String) -> String? {
        guard !isOnProgram(source), let input = RossTalk.inputNumber(source),
              let camera = settings.cameras.first(where: { $0.switcherInput == input }) else { return nil }
        // A person points it, so only they know what it shows.
        if !camera.turns { return invitationConcern(for: source) }
        if let concern = invitationConcern(for: source) { return concern }
        guard let snap = snapshots[camera.id], snap.frame != nil else {
            return "Spotter has no fresh preview for \(camera.name). Check the picture on the switcher before taking it live."
        }
        if snap.isMovingToShot || snap.status.tone == .problem {
            return "\(camera.name) hasn't reached its planned shot. Check the picture before taking it live."
        }
        return nil
    }

    /// Pulls non-empty input labels from TSL tally into switcher extra buttons.
    @discardableResult
    func discoverSwitcherInputs() -> Int {
        let found = tally.discoveredInputs
        guard !found.isEmpty else { return 0 }
        let cameraInputs = Set(settings.cameras.compactMap(\.switcherInput))
        var s = settings.switcher
        var addedOrUpdated = 0
        for item in found where !cameraInputs.contains(item.input) {
            let source = RossTalk.input(item.input)
            if let idx = s.extraSources.firstIndex(where: { $0.source.uppercased() == source }) {
                if s.extraSources[idx].name != item.label {
                    s.extraSources[idx].name = item.label
                    addedOrUpdated += 1
                }
            } else {
                s.extraSources.append(SwitcherButtonConfig(name: item.label, source: source))
                addedOrUpdated += 1
            }
        }
        if addedOrUpdated > 0 { updateSwitcher(s) }
        return addedOrUpdated
    }

    /// "Show this on the screen": one tap, smooth mix or cut (or runs CC / MEM / AUX).
    /// `mix`: a smooth mix (true) or a cut (false), when the director says which; else as set up.
    func take(_ source: String, mix: Bool? = nil) {
        let s = settings.switcher
        if s.make.runsCommand(source) {
            send([.run(source: source)])
            return
        }
        let frames = mixFrames
        let smooth = mix ?? s.smoothTakes
        let dissolve = s.modeBasedTransitions && (settings.mode == .worship || settings.mode == .prayer)
        sendTake(.take(source: source, mix: smooth ? .init(frames: frames, dissolve: dissolve) : nil),
                 input: s.make.tallyNumber(source), mixFrames: smooth ? frames : nil)
    }

    /// How long a smooth mix takes in this part of the service.
    private var mixFrames: Int {
        RossTalk.transitionFrames(for: settings.mode, defaultFrames: settings.switcher.transitionFrames,
                                  modeBased: settings.switcher.modeBasedTransitions)
    }

    /// Put a source on the preview (next) bus without taking it live.
    func preview(_ source: String) {
        guard !switcher.make.runsCommand(source) else { return }
        send([.preview(source: source)])
    }

    /// Run a transition (auto mix or cut) between the current program and preview sources.
    func transitionNext() {
        mixToNext(frames: settings.switcher.smoothTakes ? mixFrames : nil)
    }

    private func mixToNext(frames: Int?) {
        let preview = tally.isReceiving() ? tally.previewInputs : []
        sendTake(.transition(frames: frames), input: preview.count == 1 ? preview.first : nil, mixFrames: frames)
    }

    func fadeToBlack() { send([.fadeToBlack]) }

    /// The ATEM was connected and stopped answering, so what's live is only a guess: Claude and the
    /// room survey move nothing.
    var switcherLost: Bool { switcher.enabled && switcher.make == .atem && lastReceivedTally && !tally.isReceiving() }

    func toggleLowerThird() {
        guard let k = settings.switcher.lowerThirdKey else { return }
        toggleKey(k)
    }

    func toggleKey(_ keyNumber: Int) {
        setKey(keyNumber, show: !activeKeys.contains(keyNumber) && keyComingOn != keyNumber)
    }

    func setKey(_ keyNumber: Int, show: Bool) {
        guard switcher.make.keys.contains(keyNumber) else {
            switcherMessage = "A \(switcher.make.shortName) has no key \(keyNumber)."
            return
        }
        let repair = settings.switcher.keyRepair
        if keyNumber == repair.key {
            // Lyrics go on only after the key has been put right, so nobody sees it wrong.
            if show && repair.enabled { runKeyRepair(thenShow: keyNumber); return }
            cancelKeyRepair()
        }
        send([.key(keyNumber, on: show, frames: switcher.transitionFrames)], onSent: {
            self.markKey(keyNumber, on: show)
        })
    }

    func markKey(_ keyNumber: Int, on: Bool) {
        if on { activeKeys.insert(keyNumber) } else { activeKeys.remove(keyNumber) }
        if keyNumber == settings.switcher.lowerThirdKey { lowerThirdOn = on }
    }

    /// The keys an ATEM says are on, whoever turned them on.
    func setActiveKeys(_ on: Set<Int>) {
        guard on != activeKeys else { return }
        activeKeys = on
        lowerThirdOn = settings.switcher.lowerThirdKey.map(on.contains) ?? false
    }

    static func parseCustomControl(_ source: String) -> (bank: Int, number: Int)? {
        let parts = source.uppercased().split(separator: ":")
        guard parts.count == 3, parts[0] == "CC", let bank = Int(parts[1]), let num = Int(parts[2]) else { return nil }
        return (bank, num)
    }

    private func sendTake(_ action: SwitcherAction, input: Int?, mixFrames: Int?) {
        let duration = mixFrames.map { Double(max(0, $0)) / 24 + 1 } ?? 1
        var protected = Set(tally.isReceiving() ? tally.programInputs : [])
        if let previous = onAir.taken { protected.insert(previous) }
        if let input { protected.insert(input) }
        send([action], beforeSend: {
            self.onAir.protectTransition(protected, for: duration + 3)
        }) {
            self.onAir.setTaken(input)
            self.onAir.protectTransition(protected, for: duration)
        }
    }

    private func send(_ actions: [SwitcherAction], beforeSend: () -> Void = {}, onSent: @escaping () -> Void = {}) {
        if rehearsal {
            record("Rehearsal switcher action: " + switcher.make.describe(actions, me: switcher.me))
            return
        }
        guard let link else { switcherMessage = "Set up the switcher's address first (Setup → Switcher)."; return }
        guard !isSendingSwitcherCommand else { return }
        isSendingSwitcherCommand = true
        switcherMessage = nil
        beforeSend()
        Task {
            defer { if self.link === link { isSendingSwitcherCommand = false } }
            do {
                try await link.send(actions)
                if self.link === link { onSent() }
            } catch {
                let message = await link.lastError ?? "Couldn't reach the switcher."
                if self.link === link {
                    switcherMessage = message
                    if case .take? = actions.first {
                        workspaceOutput.fail("Take failed. Check the switcher before trying again.")
                    }
                }
            }
        }
    }

    func sendWhenRehearsing(_ actions: [SwitcherAction]) { send(actions) }

    /// Sends once the switcher is free, so a repair never blocks (or is blocked by) a camera
    /// change. False if it was cancelled, couldn't be sent, or the switcher stayed busy.
    func sendWhenFree(_ actions: [SwitcherAction]) async -> Bool {
        guard let link else { switcherMessage = "Set up the switcher's address first (Setup → Switcher)."; return false }
        let giveUp = ProcessInfo.processInfo.systemUptime + 3
        while isSendingSwitcherCommand {
            guard !Task.isCancelled, self.link === link else { return false }
            guard ProcessInfo.processInfo.systemUptime < giveUp else {
                if switcher.make == .atem { switcherMessage = AtemError.busy.errorDescription }
                return false
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
        guard !Task.isCancelled, !rehearsal, self.link === link else { return false }
        isSendingSwitcherCommand = true
        switcherMessage = nil
        defer { if self.link === link { isSendingSwitcherCommand = false } }
        do {
            try await link.send(actions)
            return self.link === link
        } catch {
            if Task.isCancelled { return false }  // called off, so nothing went wrong
            let message = await link.lastError ?? "Couldn't reach the switcher."
            if self.link === link { switcherMessage = message }
            return false
        }
    }

    // MARK: - Cue Sync & Remote Control

    var cueSync: CueSyncConfig { settings.cueSync }
    var remoteControl: RemoteControlConfig { settings.remoteControl }

    func updateCueSync(_ c: CueSyncConfig) {
        var updated = c
        updated.host = settings.cueSync.host
        updated.port = settings.cueSync.port
        guard settings.cueSync != updated else { return }
        if settings.cueSync.worshipKeyer != updated.worshipKeyer { pendingLyricsKey = nil }
        settings.cueSync = updated
        cueChanges.reset()
        save()
    }

    func updateRemoteControl(_ r: RemoteControlConfig) {
        let restart = r.enabled != settings.remoteControl.enabled || r.port != settings.remoteControl.port
        settings.remoteControl = r
        save()
        if restart { restartRemoteControl() }
    }

    private func restartRemoteControl() {
        remoteServer?.stop()
        remoteServer = nil
        remoteControlProblem = nil
        guard settings.remoteControl.enabled else { return }
        let s = RemoteControlServer(port: UInt16(clamping: settings.remoteControl.port))
        s.onCommand = { [weak self, weak s] cmd in
            guard let self, let s else { return (false, "{\"ok\":false}") }
            return await self.handleRemoteCommand(cmd, from: s)
        }
        s.onProblemChange = { [weak self, weak s] message in
            Task { @MainActor in
                guard let self, let s, self.remoteServer === s else { return }
                self.remoteControlProblem = message
            }
        }
        s.start()
        remoteControlProblem = s.problem
        remoteServer = s
    }

    private func handleRemoteCommand(_ cmd: RemoteCommand, from server: RemoteControlServer) -> (ok: Bool, json: String) {
        guard remoteServer === server else { return (false, "{\"ok\":false}") }
        switch cmd {
        case .status:
            return (true, statusJSON())
        case .setMode(let m):
            setMode(m)
            return (true, "{\"ok\":true,\"mode\":\"\(m.rawValue)\"}")
        case .pauseCamera(let key, let paused):
            guard let cam = findCamera(matching: key) else { return (false, "{\"ok\":false,\"error\":\"camera not found\"}") }
            setPaused(cam.id, paused)
            return (true, "{\"ok\":true}")
        case .releaseCamera(let key):
            guard let cam = findCamera(matching: key) else { return (false, "{\"ok\":false,\"error\":\"camera not found\"}") }
            follow(cam.id, trackID: nil)
            return (true, "{\"ok\":true}")
        case .recallShot(let camKey, let shotKey):
            guard let cam = findCamera(matching: camKey),
                  let shot = cam.usableShots.first(where: { $0.name.caseInsensitiveCompare(shotKey) == .orderedSame }) else {
                return (false, "{\"ok\":false,\"error\":\"shot not found\"}")
            }
            goToShot(cam.id, shot: shot)
            return (true, "{\"ok\":true}")
        case .playMove(let camKey, let moveKey):
            guard let cam = findCamera(matching: camKey),
                  let move = cam.usableMoves.first(where: { $0.name.caseInsensitiveCompare(moveKey) == .orderedSame }) else {
                return (false, "{\"ok\":false,\"error\":\"move not found\"}")
            }
            playMove(cam.id, move: move)
            return (true, "{\"ok\":true}")
        case .stopCamera(let key):
            guard let cam = findCamera(matching: key) else { return (false, "{\"ok\":false,\"error\":\"camera not found\"}") }
            setPaused(cam.id, true)
            return (true, "{\"ok\":true}")
        case .take(let src):
            guard switcherButtons.contains(where: { $0.source == src }) else {
                return (false, "{\"ok\":false,\"error\":\"source is not configured in Spotter\"}")
            }
            guard rehearsal || takeWarning(for: src) == nil else {
                return (false, "{\"ok\":false,\"error\":\"confirm this take in Spotter\"}")
            }
            take(src)
            return (true, "{\"ok\":true}")
        case .cut:
            cutToNext()
            return (true, "{\"ok\":true}")
        case .auto:
            mixToNext(frames: mixFrames)
            return (true, "{\"ok\":true}")
        case .fadeToBlack:
            fadeToBlack()
            return (true, "{\"ok\":true}")
        case .learn(let on):
            setLearnMode(on)
            return (true, "{\"ok\":true}")
        case .autoSwitch(let on):
            setAutoArmed(on)
            if on && !autoArmed {
                return (false, "{\"ok\":false,\"error\":\"automatic switching needs the Setup setting on, Worship mode and one confirmed live camera\"}")
            }
            return (true, "{\"ok\":true,\"autoSwitchWorship\":\(autoArmed)}")
        case .record(let on):
            guard !recorders.isEmpty else { return (false, "{\"ok\":false,\"error\":\"no recorder is set up (Setup > Recording)\"}") }
            guard on || pressedTwice("record") else { return (false, "{\"ok\":false,\"error\":\"press again within 5 seconds to stop recording\"}") }
            guard !recordingBusy else { return (false, "{\"ok\":false,\"error\":\"still busy with the last press\"}") }
            if on { startRecording() } else { stopRecording() }
            return (true, "{\"ok\":true}")
        case .stream(let on):
            guard stream != nil else { return (false, "{\"ok\":false,\"error\":\"going live is not set up (Setup > Recording)\"}") }
            guard pressedTwice("stream \(on)") else { return (false, "{\"ok\":false,\"error\":\"press again within 5 seconds to \(on ? "go live" : "end the stream")\"}") }
            guard !streamBusy else { return (false, "{\"ok\":false,\"error\":\"still busy with the last press\"}") }
            if on { goLive() } else { endStream() }
            return (true, "{\"ok\":true}")
        case .key(let k, let on):
            guard switcher.make.keys.contains(k) else { return (false, "{\"ok\":false,\"error\":\"there is no key \(k)\"}") }
            if let on {
                setKey(k, show: on)
            } else {
                toggleKey(k)
            }
            return (true, "{\"ok\":true}")
        case .fixLyrics:
            guard fixLyricsTitle != nil else {
                return (false, "{\"ok\":false,\"error\":\"lyrics repair is off (Setup > Switcher > Keep lyrics looking right)\"}")
            }
            fixLyrics()
            return (true, "{\"ok\":true}")
        }
    }

    private func findCamera(matching key: String) -> CameraConfig? {
        if let idx = Int(key), idx >= 1, idx <= settings.cameras.count {
            return settings.cameras[idx - 1]
        }
        return settings.cameras.first { $0.name.caseInsensitiveCompare(key) == .orderedSame }
    }

    private func statusJSON() -> String {
        let cams: [[String: Any]] = settings.cameras.enumerated().map { idx, c in
            let snap = snapshots[c.id]
            return [
                "index": idx + 1,
                "name": c.name,
                "onAir": snap?.onAir ?? false,
                "paused": snap?.paused ?? false,
                "status": snap?.status.text ?? "",
            ]
        }
        let payload: [String: Any] = [
            "ok": true,
            "mode": settings.mode.rawValue,
            "tallyReceiving": tallyIsReceiving,
            "suggestedInput": suggestedInput as Any,
            "recording": isRecording,
            "live": isStreaming,
            "recordingWarnings": recordingWarnings.map(\.text),
            "cameras": cams,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else { return "{\"ok\":true}" }
        return text
    }

    // MARK: - Phone companion

    var companion: CompanionConfig { settings.companion }

    func setCompanion(enabled: Bool, port: Int) {
        let restart = enabled != settings.companion.enabled || port != settings.companion.port
        settings.companion.enabled = enabled
        settings.companion.port = port
        if !enabled { closePairing() }
        save()
        if restart { restartCompanion() }
    }

    /// Turns the relay connection on or off. The first time, this Mac gets its own site on the relay.
    func setAnywhere(_ on: Bool) {
        settings.companion.anywhere = on
        save()
        restartRelay()
    }

    /// Points this Mac at a different relay. A new relay means a new site there, so the old one is dropped.
    func setRelayURL(_ text: String) {
        var url = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while url.hasSuffix("/") { url.removeLast() }
        guard url != settings.companion.relayURL else { return }
        settings.companion.relayURL = url
        settings.companion.siteID = ""
        save()
        restartRelay()
    }

    /// The public address of this Spotter, when it's reachable from anywhere.
    var publicBase: String? {
        guard settings.companion.enabled, settings.companion.anywhere, !settings.companion.siteID.isEmpty,
              let relay = URL(string: settings.companion.relayURL) else { return nil }
        return RelayTunnel.publicBase(relay: relay, site: settings.companion.siteID)
    }

    var claudeConnectorURL: String? { publicBase.map { ConnectorAddress(base: $0).mcpURL } }

    func restartRelay() {
        relayTunnel?.stop()
        relayTunnel = nil
        relayConnected = false
        guard settings.companion.enabled, settings.companion.anywhere else {
            relayStatus = nil
            return
        }
        guard let relay = URL(string: settings.companion.relayURL), relay.scheme != nil, relay.host != nil else {
            relayStatus = "Type your relay's address above."
            return
        }
        let site = settings.companion.siteID
        guard !site.isEmpty, let secret = PasswordStore.password(for: CompanionConfig.relaySecretAccount(site: site)), !secret.isEmpty else {
            relayStatus = "Setting up…"
            Task {
                do {
                    let made = try await RelayTunnel.register(relay: relay)
                    guard settings.companion.anywhere, settings.companion.relayURL == relay.absoluteString else { return }
                    PasswordStore.setPassword(made.secret, for: CompanionConfig.relaySecretAccount(site: made.site))
                    settings.companion.siteID = made.site
                    save()
                    record("Spotter can now be reached from anywhere")
                    restartRelay()
                } catch {
                    relayStatus = "Couldn't set up the connection. Check this Mac's internet and try again."
                }
            }
            return
        }
        let tunnel = RelayTunnel(relay: relay, site: site, secret: secret)
        tunnel.handler = { [weak self] request in
            guard let self else { return .notFound }
            return await self.handleCompanion(request)
        }
        tunnel.onStateChange = { [weak self, weak tunnel] state in
            Task { @MainActor in
                guard let self, let tunnel, self.relayTunnel === tunnel else { return }
                switch state {
                case .connecting: self.relayStatus = "Connecting…"; self.relayConnected = false
                case .connected: self.relayStatus = "Connected"; self.relayConnected = true
                case .problem(let m): self.relayStatus = m; self.relayConnected = false
                }
            }
        }
        relayStatus = "Connecting…"
        tunnel.start()
        relayTunnel = tunnel
    }

    // MARK: Claude connector

    func openConnectCode() {
        connectCode = connectorAuth.connectCodes.openCode(now: ProcessInfo.processInfo.systemUptime)
    }

    func closeConnectCode() {
        connectorAuth.connectCodes.close()
        connectCode = nil
    }

    func forgetClaude(_ id: UUID) {
        settings.companion.claudeGrants.removeAll { $0.id == id }
        connectorAuth.forget(grant: id)
        save()
        record("Removed a Claude connection")
    }

    /// Saves Claude connection changes made while signing in or refreshing.
    func saveClaudeGrants(_ grants: [ConnectorGrant]) {
        let added = grants.count > settings.companion.claudeGrants.count
        settings.companion.claudeGrants = grants
        if added { connectCode = nil; record("Claude connected to Spotter") }
        save()
    }

    func noteConnectCodeUsed() { connectCode = connectorAuth.connectCodes.open }

    /// Where the camera points, asked fresh.
    func freshPosition(_ id: UUID) async -> PTZPosition? { await operators[id]?.freshPosition() }

    func openPairing() {
        justPaired = nil
        pairingCode = pairingDesk.openCode(now: ProcessInfo.processInfo.systemUptime)
    }

    func closePairing() {
        pairingDesk.close()
        pairingCode = nil
    }

    /// Swaps a pairing code for a phone key, remembering the phone.
    func redeemPairing(code: String, name: String) -> PairingDesk.Outcome {
        let outcome = pairingDesk.redeem(code, name: name, now: ProcessInfo.processInfo.systemUptime)
        pairingCode = pairingDesk.open
        if case .paired(let device, _) = outcome {
            settings.companion.devices.append(device)
            justPaired = device.name
            save()
            record("Paired \(device.name) as a phone companion")
        }
        return outcome
    }

    func forgetDevice(_ id: UUID) {
        guard let device = settings.companion.devices.first(where: { $0.id == id }) else { return }
        settings.companion.devices.removeAll { $0.id == id }
        save()
        record("Removed \(device.name) from the paired phones")
    }

    /// Stops a camera whose phone steering went quiet (signal lost or the stop never arrived).
    private func stopQuietNudges() {
        let now = ProcessInfo.processInfo.systemUptime
        if let pairing = pairingCode, now >= pairing.expiresAt { pairingCode = pairingDesk.current(now: now) }
        if let code = connectCode, now >= code.expiresAt { connectCode = connectorAuth.connectCodes.current(now: now) }
        for id in nudgeWatch.expired(now: ProcessInfo.processInfo.systemUptime) {
            guard let op = operators[id] else { continue }
            Task {
                await op.ptz.drive(pan: 0, tilt: 0)
                await op.ptz.zoom(speed: 0)
            }
        }
    }

    /// Cut straight to whatever is on preview.
    func cutToNext() {
        mixToNext(frames: nil)
    }

    func restartCompanion() {
        companionServer?.stop()
        companionServer = nil
        companionProblem = nil
        guard settings.companion.enabled else { restartRelay(); return }
        let s = HTTPServer(port: UInt16(clamping: settings.companion.port), label: "The phone companion")
        s.handler = { [weak self] request in
            guard let self else { return .notFound }
            return await self.handleCompanion(request)
        }
        s.onProblemChange = { [weak self, weak s] message in
            Task { @MainActor in
                guard let self, let s, self.companionServer === s else { return }
                self.companionProblem = message
            }
        }
        s.start()
        companionServer = s
        restartRelay()
    }

    // MARK: - Pre-service checks and recovery

    var shotChoices: [(ref: ShotReference, name: String)] {
        settings.cameras.flatMap { camera in
            camera.usableShots.map { (ShotReference(cameraID: camera.id, shotID: $0.id), camera.name + " · " + $0.name) }
        }
    }

    var moveChoices: [(ref: MoveReference, name: String)] {
        settings.cameras.flatMap { camera in
            camera.usableMoves.map { (MoveReference(cameraID: camera.id, moveID: $0.id), camera.name + " · " + $0.name) }
        }
    }

    var recoveryShot: ShotReference? { settings.recoveryShots[mode.rawValue] }

    func setRecoveryShot(_ shot: ShotReference?, for mode: ServiceMode) {
        recoveryPrep = nil
        settings.recoveryShots[mode.rawValue] = shot
        applyMode()
        save()
    }

    func setWorshipHold(_ seconds: Int) {
        settings.worshipHoldSeconds = min(90, max(5, seconds))
        autoDirector.reset()
        save()
    }

    /// Cameras on program. Keys (lyrics, lower thirds) also show as program sources, so count
    /// only switcher inputs that belong to a camera.
    private var programCameraCount: Int {
        let cameraInputs = Set(settings.cameras.compactMap(\.switcherInput))
        return Set(tally.programInputs).intersection(cameraInputs).count
    }

    var canArmAuto: Bool {
        !workspaceOutput.blocked && settings.switcher.autoSwitchModes.contains(mode) && !rehearsal && !recoveryNeeded && tallyIsReceiving
            && learnSession?.kind != .service
            && programCameraCount == 1 && link != nil
    }

    func setAutoArmed(_ armed: Bool) {
        autoArmed = armed && canArmAuto
        autoDirector.reset()
        if autoArmed { record("Automatic \(mode.title.lowercased()) switching armed") }
    }

    func setRehearsal(_ enabled: Bool) {
        if enabled != rehearsal { workspaceOutput = WorkspaceOutput() }
        rehearsal = enabled
        pendingLyricsKey = nil
        cancelKeyRepair()
        autoArmed = false
        lastProposal = nil
        cuePrep = nil
        cueMove = nil
        playingMoves = [:]
        recoveryPrep = nil
        applyMode()
        record(enabled ? "Rehearsal started" : "Rehearsal ended")
    }

    func rehearsePreview(_ id: UUID) async -> String {
        guard !rehearsal, let input = camera(id)?.switcherInput, let link else {
            return "Enable the switcher and assign this camera an input."
        }
        guard !isSendingSwitcherCommand else { return "Wait for the current switcher command." }
        isSendingSwitcherCommand = true
        defer { if self.link === link { isSendingSwitcherCommand = false } }
        let board = tally
        let started = ProcessInfo.processInfo.systemUptime
        do {
            try await link.send([.preview(source: RossTalk.input(input))])
            for _ in 0..<30 {
                guard self.link === link, !rehearsal else { return "The switcher setup changed during the check." }
                if board.hasReportedPreview(input: input, since: started) {
                    record("Preview tally verified for input \(input)")
                    return "Preview tally confirmed"
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            return "Switcher sent the cue, but preview tally did not confirm it."
        } catch {
            return "Couldn't cue the switcher for the check."
        }
    }

    func prepareRecovery() {
        guard !rehearsal, mode != .manual, let shot = recoveryShot,
              canPrepare(shot) else { return }
        recoveryPrep = shot
        recoveryPreparing = true
        applyMode()
        record("Preparing recovery wide shot")
    }

    var canPrepareRecovery: Bool { recoveryShot.map { canPrepare($0) } ?? false }

    private func canPrepare(_ shot: ShotReference) -> Bool {
        guard tallyIsReceiving, let camera = camera(shot.cameraID), let input = camera.switcherInput,
              let snap = snapshots[camera.id], !snap.paused, !snap.manualControl, !snap.onAir,
              snap.frame != nil, snap.recentPosition != nil, snap.controlProblem == nil,
              programCameraCount == 1, !tally.isOnProgram(input: input),
              camera.usableShots.contains(where: { $0.id == shot.shotID }) else { return false }
        return true
    }

    func takeRecovery() {
        guard !isSendingSwitcherCommand, !rehearsal, recoveryReady, let ref = recoveryShot, verified(ref),
              let input = camera(ref.cameraID)?.switcherInput else { return }
        take(RossTalk.input(input))
        record("Volunteer chose the verified recovery wide shot")
    }

    private func verified(_ ref: ShotReference) -> Bool {
        guard let shot = camera(ref.cameraID)?.shots.first(where: { $0.id == ref.shotID }),
              let snap = snapshots[ref.cameraID], snap.frame != nil, snap.controlProblem == nil,
              let position = snap.recentPosition, !snap.manualControl, !snap.isMovingToShot else { return false }
        return position.isNear(shot.position)
    }

    private func updateRecovery(_ current: [UUID: OperatorSnapshot]) {
        let staleTally = lastReceivedTally && !tallyIsReceiving
        let affected = settings.cameras.filter { camera in
            guard let input = camera.switcherInput, lastProgramInputs.contains(input),
                  let snap = current[camera.id] else { return false }
            if staleTally || snap.frame == nil && camera.expectsVideo { return true }
            if case .follow = job(mode: mode, camera: camera) { return snap.status.targetID == nil }
            return false
        }
        let needsRecovery = switcher.enabled && !affected.isEmpty && !rehearsal && mode != .manual
        recoveryNeeded = needsRecovery
        // Follow can reacquire a fresh target without moving. Keep a stale or ambiguous
        // program assignment from starting a new move on any switcher-mapped camera.
        // Only lost tally is ambiguous. More than one program source is normal: lyrics or a
        // lower third keyed over the camera, or both cameras during a mix.
        let unknown = lastReceivedTally && !tallyIsReceiving
        let inputs = unknown ? settings.cameras.compactMap(\.switcherInput) : affected.filter {
            current[$0.id]?.frame == nil && $0.expectsVideo
        }.compactMap(\.switcherInput)
        onAir.setRecoveryInputs(Set(inputs))
        if let prep = recoveryPrep, verified(prep) { recoveryPreparing = false }
        if let prep = recoveryPrep, !tallyIsReceiving || current[prep.cameraID]?.onAir == true && !verified(prep) {
            recoveryPreparing = false
            recoveryPrep = nil
            applyMode()
        }
        if let prep = recoveryPrep, current[prep.cameraID]?.status.tone == .problem {
            recoveryPreparing = false
        }
        recoveryReady = recoveryShot.map { verified($0) } ?? false
    }

    private func recordChanges(from old: [UUID: OperatorSnapshot], to current: [UUID: OperatorSnapshot]) {
        for camera in settings.cameras {
            guard let before = old[camera.id], let after = current[camera.id] else { continue }
            if before.frame != nil && after.frame == nil { record("\(camera.name) video stopped") }
            if before.frame == nil && after.frame != nil { record("\(camera.name) video connected") }
            if !before.manualControl && after.manualControl { record("\(camera.name) joystick took over") }
            if before.status.tone != .problem && after.status.tone == .problem {
                record("\(camera.name) reported a camera job problem")
            }
        }
    }

    func record(_ message: String) {
        timeline = Array((timeline + [ServiceEvent(message)]).suffix(400))
        try? journal.save(timeline)
    }

    // MARK: - Service cues

    var nextCue: ServiceCue? { cueProgress.next(in: settings.cues) }

    func setCues(_ cues: [ServiceCue]) {
        settings.cues = cues
        save()
    }

    func mergePlanningCues(_ imported: [ServiceCue]) {
        let known = Set(settings.cues.compactMap(\.planningItemID))
        setCues(settings.cues + imported.filter { cue in
            cue.planningItemID.map { !known.contains($0) } ?? true
        })
        record("Planning Center service plan imported")
    }

    /// A linked slide can advance the plan between showing a button and pressing it.
    func advanceCue(skip: Bool = false, expected: ServiceCue? = nil) {
        guard let cue = nextCue, expected == nil || cue == expected else { return }
        let destination = cue.mode ?? mode
        if !skip, let shot = cue.shot {
            guard destination != .manual, rehearsal || (!recoveryPreparing && canPrepare(shot)) else {
                let message = "Can't prepare “\(cue.title)”. Check tally, video, and control on an off-air camera, then run or skip."
                if cueProblem != message { record(message) }
                cueProblem = message
                return
            }
        }
        if !skip {
            if let mode = cue.mode, mode != self.mode { setMode(mode) }
            if !recoveryPreparing { recoveryPrep = nil }
            cuePrep = cue.shot
            cueMove = cue.move
            if let move = cue.move { playingMoves.removeValue(forKey: move.cameraID) }
            applyMode()
        }
        cueProblem = nil
        if !skip { cueStartedAt = Date() }
        cueProgress.advance(cue.id, skip: skip)
        record(skip ? "Skipped “\(cue.title)”" : "Ran “\(cue.title)”")
    }

    func resetCues() {
        cueStartedAt = nil
        cueProgress.reset()
        cueProblem = nil
        cueChanges.reset()
        cuePrep = nil
        cueMove = nil
        applyMode()
    }

    var proPresenterAddress: String {
        if !settings.proPresenterAddress.isEmpty { return settings.proPresenterAddress }
        let legacy = settings.cueSync
        guard !legacy.host.isEmpty else { return "" }
        var legacyURL = URLComponents()
        legacyURL.scheme = "http"
        legacyURL.host = legacy.host
        legacyURL.port = legacy.port
        return legacyURL.string ?? ""
    }

    func setProPresenterAddress(_ address: String) {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value != proPresenterAddress else { return }
        cueFollowing = false
        settings.proPresenterAddress = value
        settings.cueSync.host = ""
        save()
        restartProPresenter()
    }

    func setCueFollowing(_ enabled: Bool) {
        let shouldFollow = enabled && (try? CueSources.proPresenterURL(address: proPresenterAddress)) != nil
        guard cueFollowing != shouldFollow else { return }
        cueFollowing = shouldFollow
        cueChanges.reset()
        record(shouldFollow ? "ProPresenter slide following armed" : "ProPresenter slide following stopped")
    }

    func linkActiveSlide(to cueID: UUID) {
        guard let slide = activeSlide,
              let index = settings.cues.firstIndex(where: { $0.id == cueID }) else { return }
        settings.cues[index].link(slide)
        save()
    }

    private func restartProPresenter() {
        cuePoll?.cancel()
        cuePoll = nil
        cueChanges.reset()
        activeSlide = nil
        cueConnection = nil
        let address = proPresenterAddress
        guard !address.isEmpty else { return }
        guard (try? CueSources.proPresenterURL(address: address)) != nil else {
            cueConnection = "Enter a valid ProPresenter network address."
            return
        }
        cueConnection = "Connecting to ProPresenter…"
        cuePoll = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let slide = try await CueSources.activeSlide(address: address)
                    guard !Task.isCancelled, let self else { return }
                    if self.cueConnection != "ProPresenter connected" {
                        self.cueConnection = "ProPresenter connected"
                        self.record("ProPresenter connected")
                    }
                    if self.activeSlide != slide { self.activeSlide = slide }
                    let change = self.cueChanges.observe(slide)
                    if let slide {
                        if self.cueFollowing {
                            if change.slide, let cue = self.nextCue, self.cueProgress.matches(cue, active: slide) {
                                self.advanceCue()
                            }
                        } else if change.presentation, self.mode != .manual, self.cueSync.enabled,
                                  let mode = CueMatcher.mode(forTitle: slide.presentation, config: self.cueSync),
                                  self.mode != mode {
                            self.setMode(mode)
                            self.record("ProPresenter selected \(mode.title)")
                        }
                    }
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    if self.cueConnection == "ProPresenter connected" { self.record("ProPresenter connection lost") }
                    self.cueChanges.reset()
                    if self.activeSlide != nil { self.activeSlide = nil }
                    let message = "Couldn't read ProPresenter. Check its Network address and port."
                    if self.cueConnection != message { self.cueConnection = message }
                }
                do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
            }
        }
    }

    // MARK: - Saving

    func save() {
        try? store.save(settings)
    }

    /// Changes settings from another file (the setter is private to this one) and saves.
    /// Settings changed by learn mode (adopting or undoing): saved and put to work.
    func applyLearnedSettings(_ s: SpotterSettings) {
        let holdChanged = s.worshipHoldSeconds != settings.worshipHoldSeconds
        settings = s
        if holdChanged { autoDirector.reset() }
        save()
        applyMode()
    }

    func changeSettings(_ change: (inout SpotterSettings) -> Void) {
        change(&settings)
        save()
    }
}
