import CoreVideo
import Foundation
import SpotterCore

/// The session being recorded now.
struct LearnSessionState {
    var kind: LearnSessionInfo.Kind
    var started: Date
    var log: LearnLog
    var info: LearnSessionInfo
    var samples = 0
    var pictures = 0
    /// Last time a person moved a camera (quiet sessions end after a while without one).
    var lastHandMove: Date
}

/// A past session, for the Learn window.
struct LearnSessionSummary: Identifiable {
    var folder: URL
    var info: LearnSessionInfo
    var outcome: LearnOutcome?
    var id: URL { folder }
}

/// What the recording loop remembers between readings, per camera.
struct LearnWatch {
    var lastPosition: [UUID: PTZPosition] = [:]
    var lastMovedAt: [UUID: Double] = [:]
    var lastPictureAt: [UUID: Double] = [:]
    var settledPictureTaken: [UUID: Bool] = [:]
    var wasOnAir: [UUID: Bool] = [:]
    var lastIdlePoll = 0.0
}

/// Learn mode: Spotter watches the operators run the cameras (never moving one itself), then
/// judges their choices, learns the good ones and writes a report.
extension AppModel {
    /// The Learn switch stops by itself after this long.
    static let learnServiceLimit: TimeInterval = 4 * 3600
    /// A quiet session ends after this long without anyone moving a camera.
    static let quietSessionGap: TimeInterval = 30 * 60

    var isLearningService: Bool { learnSession?.kind == .service }

    /// Called at start-up: loads past sessions, finishes any left unanalysed, starts the loop.
    func startLearning() {
        loadLearnSessions()
        for s in learnSessions where s.outcome == nil { analyseLearnSession(s.folder) }
        ensureLearnLoop()
    }

    // MARK: Switches

    /// The whole-service switch: hands off every camera and the switcher, and watch.
    func setLearnMode(_ on: Bool) {
        if on {
            if let s = learnSession {
                if s.kind == .service { return }
                finishLearnSession()
            }
            beginLearnSession(.service)
            setAutoArmed(false)
            applyMode()
            record("Learn mode on: the operators run the cameras; Spotter watches")
        } else if isLearningService {
            finishLearnSession()
            applyMode()
            record("Learn mode off")
        }
    }

    func setQuietLearning(_ on: Bool) {
        changeSettings { $0.learn.quietLearning = on }
        if !on, let s = learnSession, s.kind == .quiet { finishLearnSession() }
        ensureLearnLoop()
    }

    func setAdoptLearned(_ on: Bool) { changeSettings { $0.learn.adoptChanges = on } }

    // MARK: Sessions

    private func beginLearnSession(_ kind: LearnSessionInfo.Kind) {
        let now = Date()
        let info = LearnSessionInfo(kind: kind, started: now, cameras: settings.cameras.filter(\.turns).map(LearnCamera.init),
                                    worshipHoldSeconds: settings.worshipHoldSeconds)
        let log = LearnLog(folder: LearnLog.folder(settingsURL: store.url, date: now))
        log.write(info: info)
        log.add(LearnEvent(t: now.timeIntervalSince1970, kind: .start, mode: mode))
        log.add(LearnEvent(t: now.timeIntervalSince1970, kind: .mode, mode: mode))
        learnSession = LearnSessionState(kind: kind, started: now, log: log, info: info, lastHandMove: now)
        learnWatch = LearnWatch()
        learnStatus = nil
        ensureLearnLoop()
    }

    /// Ends the session being recorded and analyses it.
    func finishLearnSession() {
        guard var s = learnSession else { return }
        learnSession = nil
        s.info.ended = Date()
        s.log.add(LearnEvent(t: Date().timeIntervalSince1970, kind: .stop))
        s.log.write(info: s.info)
        LearnLog.prune(settingsURL: store.url)
        if s.samples < 20 {
            // Nothing worth reading (nobody moved a camera).
            try? FileManager.default.removeItem(at: s.log.folder)
            learnStatus = "Nothing to learn from that session: no camera was moved."
        } else {
            analyseLearnSession(s.log.folder)
        }
        loadLearnSessions()
        ensureLearnLoop()
    }

    /// At quit: write down that the session ended (it's analysed at the next start).
    func endLearnSessionForQuit() {
        guard var s = learnSession else { return }
        s.info.ended = Date()
        s.log.add(LearnEvent(t: Date().timeIntervalSince1970, kind: .stop))
        s.log.write(info: s.info)
        learnTask?.cancel()
    }

    func noteLearnMoment(_ m: ServiceMode) {
        learnSession?.log.add(LearnEvent(t: Date().timeIntervalSince1970, kind: .mode, mode: m))
    }

    // MARK: Watching

    private func ensureLearnLoop() {
        let wanted = learnSession != nil || settings.learn.quietLearning
        if !wanted { learnTask?.cancel(); learnTask = nil; return }
        guard learnTask == nil else { return }
        learnTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.learnTick()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// Whether Spotter can tell which camera is on the screen right now.
    private var knowsOnAir: Bool {
        if tallyIsReceiving { return true }
        if settings.programFeed.enabled, case .unsure = programReading { return false }
        return settings.programFeed.enabled
    }

    /// Whether a person, not Spotter, is running this camera now.
    private func runByHand(_ c: CameraConfig) -> Bool {
        let snap = snapshots[c.id]
        if snap?.manualControl == true || snap?.paused == true { return true }
        if playingMoves[c.id] != nil { return false }
        if case .stayPut = job(mode: mode, camera: c) { return true }
        return mode == .manual
    }

    private func learnTick() async {
        let now = Date()
        let t = now.timeIntervalSince1970
        if let s = learnSession {
            if s.kind == .service, now.timeIntervalSince(s.started) > Self.learnServiceLimit {
                setLearnMode(false)
                learnStatus = "Learn mode stopped by itself after 4 hours."
                return
            }
            if s.kind == .quiet, now.timeIntervalSince(s.lastHandMove) > Self.quietSessionGap {
                finishLearnSession()
                return
            }
        } else {
            // Quiet learning, waiting for someone to move a camera: look once a second.
            guard settings.learn.quietLearning, t - learnWatch.lastIdlePoll >= 1 else { return }
            learnWatch.lastIdlePoll = t
        }
        let service = isLearningService
        let knows = knowsOnAir
        // There's nothing to learn about moving one that a person points.
        for c in settings.cameras where c.turns {
            guard let op = operators[c.id], surveyJobs[c.id] == nil else { continue }
            let byHand = service || runByHand(c)
            guard byHand else { learnWatch.lastPosition[c.id] = nil; continue }
            guard let p = await op.freshPosition() else { continue }
            let moved = learnWatch.lastPosition[c.id].map { abs($0.pan - p.pan) > 3 || abs($0.tilt - p.tilt) > 3 || abs($0.zoom - p.zoom) > 8 } ?? false
            learnWatch.lastPosition[c.id] = p
            if moved {
                learnWatch.lastMovedAt[c.id] = t
                learnWatch.settledPictureTaken[c.id] = false
            }
            if learnSession == nil {
                // A hand move starts a quiet session.
                guard moved, settings.learn.quietLearning else { continue }
                beginLearnSession(.quiet)
            }
            guard var s = learnSession else { return }
            if moved { s.lastHandMove = now }
            let snap = snapshots[c.id]
            let live: Bool? = knows ? (snap?.onAir ?? false) : nil
            let key = c.id.uuidString
            let people: [LearnPerson] = (snap?.tracks ?? []).compactMap { tr in
                if tr.box.maxY > 0.97 && tr.box.minY > 0.5 { return nil }
                guard tr.box.height > 0.01 else { return nil }
                return LearnPerson(x: tr.box.midX, y: tr.box.midY, bottom: tr.box.maxY, height: tr.box.height,
                                   torso: tr.body?.torso, facing: tr.body?.facing,
                                   speed: hypot(tr.velocity.dx, tr.velocity.dy))
            }
            s.log.add(LearnSample(t: t, camera: key, position: p, onAir: live, mode: mode, byHand: true, people: people))
            s.samples += 1
            // A cut: this camera just went on the screen.
            // (A camera already live when watching starts wasn't just cut to.)
            let cut = live == true && learnWatch.wasOnAir[c.id] == false
            if cut { s.log.add(LearnEvent(t: t, kind: .cut, camera: key)) }
            learnWatch.wasOnAir[c.id] = live == true
            // Pictures: every 3 s from the live camera, 1.5 s after a move ends, every 15 s otherwise.
            let since = t - (learnWatch.lastPictureAt[c.id] ?? 0)
            let settled = !moved && t - (learnWatch.lastMovedAt[c.id] ?? 0) >= 1.5 && learnWatch.settledPictureTaken[c.id] == false
            if since >= (live == true ? 3 : 15) || settled || cut {
                if let jpeg = learnPictures.jpeg(for: c.id, frame: snap?.frame) {
                    s.log.addPicture(jpeg, camera: key, at: t)
                    s.pictures += 1
                    learnWatch.lastPictureAt[c.id] = t
                    if settled { learnWatch.settledPictureTaken[c.id] = true }
                }
            }
            learnSession = s
        }
    }

    // MARK: Analysing

    func loadLearnSessions() {
        learnSessions = LearnLog.sessions(settingsURL: store.url).compactMap { folder in
            let log = LearnLog(folder: folder)
            guard let info = log.info(), folder != learnSession?.log.folder else { return nil }
            return LearnSessionSummary(folder: folder, info: info, outcome: log.outcome())
        }
    }

    func analyseLearnSession(_ folder: URL) {
        guard !learnAnalysing.contains(folder) else { return }
        learnAnalysing.insert(folder)
        let log = LearnLog(folder: folder)
        let storeRef = learnedStore
        Task {
            defer { learnAnalysing.remove(folder) }
            let analysed: (result: LearnResult, memory: LearnedMemory)? = await Task.detached(priority: .utility) {
                guard let rec = log.read() else { return nil }
                let session = LearnAnalyzer.readSession(rec, log: log)
                let result = LearnAnalyzer.analyze(rec, readings: session.readings, peopleReadings: session.people)
                var mem = storeRef.load()
                if result.info.kind != .recording {
                    mem.ingest(LearnedSessionDigest.from(sessionKey: folder.lastPathComponent, result: result))
                    storeRef.save(mem)
                }
                return (result, mem)
            }.value
            guard let analysed else { return }
            let result = analysed.result
            var changes: [LearnedChange] = []
            if settings.learn.adoptChanges, result.info.kind != .recording {
                var s = settings
                changes = LearnAdoption.plan(result, memory: analysed.memory, settings: s).filter { LearnAdoption.apply($0, to: &s) }
                if !changes.isEmpty { applyLearnedSettings(s) }
            }
            let (names, places) = await nameStyles(result, log: log)
            let outcome = LearnOutcome(result: result, report: LearnReport.make(result, changes: changes), changes: changes,
                                       names: names, places: places)
            log.save(outcome)
            record("Learn mode: " + outcome.report.headline)
            learnStatus = outcome.report.headline
            loadLearnSessions()
        }
    }

    /// Forgets multi-session cumulative learned memory and any learned bounds, speeds, and director weights.
    func clearLearnedMemory() {
        learnedStore.clear()
        var s = settings
        for i in s.cameras.indices {
            s.cameras[i].operatingBounds = nil
            s.cameras[i].learnedMotion = nil
        }
        s.directorPreferences = nil
        applyLearnedSettings(s)
        learnStatus = "Cleared learned bounds, speeds, and cumulative memory."
    }

    /// Asks Claude what the busiest styles show, when a key is set and the month's budget allows.
    private func nameStyles(_ r: LearnResult, log: LearnLog) async -> ([String: String], [String: PlaceKind]) {
        guard let credential = ClaudeKey.credential() else { return ([:], [:]) }
        let client = ClaudeClient(credential: credential)
        var names: [String: String] = [:], places: [String: PlaceKind] = [:]
        let byCamera = Dictionary(grouping: r.styles, by: \.camera)
        for (cam, styles) in byCamera {
            for style in styles.prefix(6) {
                guard settings.ai.canSpend(), let t = style.pictureTime, let jpeg = log.picture(camera: cam, at: t) else { continue }
                do {
                    let (answer, usage) = try await RoomNamer.ask(jpeg, camera: r.cameraName(cam), client: client)
                    changeSettings { $0.ai.add(usage.dollars()) }
                    var p = PlaceProposal(cameraAddress: "", position: style.position, seconds: style.seconds, visits: style.count, name: style.name)
                    RoomNamer.apply(answer, to: &p)
                    names[style.id] = "\(p.name) (\(style.reading.size.shortName.lowercased()))"
                    if let kind = p.place { places[style.id] = kind }
                } catch {
                    return (names, places)
                }
            }
        }
        return (names, places)
    }

    // MARK: Using what was learned

    func learnOutcome(_ folder: URL) -> LearnOutcome? { learnSessions.first { $0.folder == folder }?.outcome }

    /// The newest session with a report.
    var latestLearn: LearnSessionSummary? { learnSessions.first { $0.outcome != nil } }

    /// Undoes one change Spotter made. Returns a problem, or nil when it worked.
    func undoLearned(_ id: UUID, in folder: URL) -> String? {
        let log = LearnLog(folder: folder)
        guard var outcome = log.outcome(), let i = outcome.changes.firstIndex(where: { $0.id == id }) else { return "That change is gone." }
        guard !outcome.changes[i].undone else { return "It was already undone." }
        var s = settings
        guard LearnAdoption.undo(outcome.changes[i], in: &s) else {
            return "That setting was changed again since, so Spotter left it as it is."
        }
        applyLearnedSettings(s)
        outcome.changes[i].undone = true
        outcome.report = LearnReport.make(outcome.result, changes: outcome.changes)
        log.save(outcome)
        loadLearnSessions()
        return nil
    }

    func describeLearned(_ c: LearnedChange, in outcome: LearnOutcome) -> String {
        LearnReport.describe(c) { outcome.result.cameraName($0) }
    }

    /// Saves a shot style as a shot on its camera. Returns the shot, or nil if the camera is gone.
    @discardableResult
    func saveStyleAsShot(_ style: ShotStyle, outcome: LearnOutcome, name: String? = nil) -> SavedShot? {
        guard var c = settings.cameras.first(where: { $0.id.uuidString == style.camera }) else { return nil }
        let wanted = (name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? outcome.name(of: style)
        let shot = SavedShot(name: uniqueName(wanted, among: c.shots.map(\.name)), position: style.position, place: outcome.places[style.id])
        c.shots.append(shot)
        updateCamera(c, restart: false)
        record("Saved “\(shot.name)” on \(c.name) from learn mode")
        return shot
    }

    /// Saves a move style as a move on its camera.
    @discardableResult
    func saveMoveStyle(_ m: MoveStyle, name: String? = nil) -> SavedMove? {
        guard var c = settings.cameras.first(where: { $0.id.uuidString == m.camera }) else { return nil }
        let wanted = (name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? m.name
        var move = SavedMove(name: uniqueName(wanted, among: c.moves.map(\.name)), start: m.from, end: m.to)
        let range = moveDurationRange(c.id, move: move)
        move.seconds = min(range.upperBound, max(range.lowerBound, m.seconds))
        c.moves.append(move)
        updateCamera(c, restart: false)
        record("Saved the move “\(move.name)” on \(c.name) from learn mode")
        return move
    }

    /// Takes a suggested job: holding a style saves it as a shot first (or uses a saved shot there).
    func useSuggestedJob(_ j: JobSuggestion, outcome: LearnOutcome) -> String? {
        guard let cam = settings.cameras.first(where: { $0.id.uuidString == j.camera }) else { return "That camera is gone." }
        switch j.kind {
        case .follow:
            setJob(.follow(j.size ?? .medium), mode: j.mode, camera: cam.id)
        case .holdStyle:
            guard let style = outcome.result.styles.first(where: { $0.id == j.styleID }) else { return "That shot style is gone." }
            let existing = cam.shots.first { RoomLearner.isSaved($0.position, among: [style.position]) }
            guard let shot = existing ?? saveStyleAsShot(style, outcome: outcome) else { return "Couldn't save the shot." }
            setJob(.holdShot(shot.id), mode: j.mode, camera: cam.id)
        }
        return nil
    }

    private func uniqueName(_ name: String, among names: [String]) -> String {
        guard names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return name }
        var n = 2
        while names.contains(where: { $0.caseInsensitiveCompare("\(name) \(n)") == .orderedSame }) { n += 1 }
        return "\(name) \(n)"
    }

    /// A short line for the phone and Claude.
    var learnLine: String {
        if let s = learnSession {
            return (s.kind == .service ? "Learn mode on" : "Learning quietly") + " since \(s.started.formatted(date: .omitted, time: .shortened)): \(s.samples) readings, \(s.pictures) pictures."
        }
        if !learnAnalysing.isEmpty { return "Reading the last session's pictures…" }
        return learnStatus ?? (settings.learn.quietLearning ? "Learning quietly when a camera is run by hand." : "Learn mode is off.")
    }
}
