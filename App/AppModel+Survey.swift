import CoreGraphics
import CoreVideo
import Foundation
import SpotterCore

/// How a room survey is going, for the Room page.
struct SurveyProgress {
    enum Stage { case emptyRoom, warmUp }
    var stage: Stage
    var startedAt: Date
    var endsAt: Date
    /// What each camera is doing, in plain words.
    var cameras: [UUID: String] = [:]
    var spent = 0.0
    var found = 0
}

/// The room survey: Spotter moves each camera itself, looks around, has Claude say what's there,
/// tries shots, and offers them on the Room page. Only runs when someone presses Start, and never
/// moves a camera that is on preview, live, being steered, or stopped (`SurveySafety`).
extension AppModel {
    static let emptyRoomLimit: TimeInterval = 45 * 60
    static let warmUpLimit: TimeInterval = 2 * 3600

    var isSurveying: Bool { survey != nil }

    func startSurvey(_ stage: SurveyProgress.Stage) {
        guard survey == nil else { return }
        guard let credential = ClaudeKey.credential() else {
            surveyStatus = ClaudeError.noKey.localizedDescription
            return
        }
        guard settings.ai.canSpend() else {
            surveyStatus = ClaudeError.overBudget(settings.ai.monthlyCapDollars).localizedDescription
            return
        }
        let ids = settings.cameras.filter(\.turns).map(\.id).filter { operators[$0] != nil }
        guard !ids.isEmpty else {
            surveyStatus = "There are no cameras to survey."
            return
        }
        var limit = stage == .emptyRoom ? Self.emptyRoomLimit : Self.warmUpLimit
        if Self.testSurvey != nil, let minutes = ProcessInfo.processInfo.environment["SPOTTER_TEST_SURVEY_MINUTES"].flatMap(Double.init) {
            limit = minutes * 60
        }
        survey = SurveyProgress(stage: stage, startedAt: Date(), endsAt: Date().addingTimeInterval(limit))
        surveyStatus = nil
        surveyStopRequested = false
        for id in ids { surveyJobs[id] = .stayPut }
        applyMode()
        record(stage == .emptyRoom ? "Started the empty-room survey (Spotter moves the cameras)"
                                   : "Started the warm-up survey (Spotter moves the cameras)")
        let client = ClaudeClient(credential: credential)
        // Keep macOS from slowing Spotter down while the survey runs with another app in front.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "Room survey")
        surveyTask = Task { [weak self] in
            defer { ProcessInfo.processInfo.endActivity(activity) }
            guard let self else { return }
            var starts: [UUID: PTZPosition] = [:]
            for id in ids { if let p = await self.operators[id]?.freshPosition() { starts[id] = p } }
            switch stage {
            case .emptyRoom:
                for id in ids where self.surveyContinues { await self.surveyEmptyRoom(id, client: client) }
            case .warmUp:
                await withTaskGroup(of: Void.self) { group in
                    for id in ids { group.addTask { await self.surveyWarmUp(id, client: client) } }
                }
            }
            await self.finishSurvey(returningTo: starts)
        }
    }

    func stopSurvey() {
        guard survey != nil else { return }
        surveyStopRequested = true
        setSurveyStatus("Stopping: putting the cameras back where they were…")
    }

    var surveyContinues: Bool {
        guard let s = survey else { return false }
        return !surveyStopRequested && Date() < s.endsAt
    }

    private func setSurveyStatus(_ text: String) { surveyStatus = text }

    func setSurveyCamera(_ id: UUID, _ text: String) {
        if Self.testSurvey != nil, survey?.cameras[id] != text { Self.testLog("\(camera(id)?.name ?? "?"): \(text)") }
        survey?.cameras[id] = text
    }

    /// For testing a test copy without clicking: SPOTTER_TEST_SURVEY=empty or warmup starts that
    /// survey a few seconds after launch, prints its progress, and saves what it found to
    /// SPOTTER_TEST_SURVEY_OUT (a places file) when it ends. SPOTTER_TEST_SURVEY_MINUTES shortens
    /// its time limit.
    static let testSurvey = ProcessInfo.processInfo.environment["SPOTTER_TEST_SURVEY"]

    static func testLog(_ text: String) { FileHandle.standardError.write(Data("survey: \(text)\n".utf8)) }

    func startTestSurveyIfAsked() {
        guard let which = Self.testSurvey, survey == nil,
              ProcessInfo.processInfo.environment["SPOTTER_SETTINGS"]?.isEmpty == false else { return }
        Task {
            try? await Task.sleep(for: .seconds(4))
            startSurvey(which == "warmup" ? .warmUp : .emptyRoom)
            if let s = surveyStatus { Self.testLog(s) }
        }
    }

    private func setSurveyJob(_ id: UUID, _ job: CameraJob) {
        guard surveyJobs[id] != job else { return }
        surveyJobs[id] = job
        applyMode()
    }

    // MARK: - Safety

    /// Why the survey can't move this camera now, or nil.
    func surveyWait(_ id: UUID, running: Bool? = nil) -> SurveySafety.Wait? {
        guard let cam = camera(id), let op = operators[id] else { return .leaveAlone("That camera is no longer set up.") }
        let snap = op.snapshot()
        return SurveySafety.wait(.init(
            cameraName: cam.name, isPractice: cam.kind == .practice, surveyRunning: running ?? surveyContinues,
            onProgram: snap.onAir, onPreview: cam.switcherInput.map { isOnPreview(RossTalk.input($0)) } ?? false,
            rehearsal: rehearsal, joystickActive: snap.manualControl, phoneSteering: nudgeWatch.steering.contains(id),
            pausedByVolunteer: snap.paused, controlProblem: snap.controlProblem, switcherLost: switcherLost))
    }

    /// Waits until the survey may move the camera: straight away if it's free, or 10 seconds
    /// after it becomes free again. Holds it still meanwhile. false when the survey is over.
    func surveyWaitUntilFree(_ id: UUID) async -> Bool {
        var wasBusy = false
        var stopped = false
        var freeSince: Date?
        while surveyContinues {
            if let wait = surveyWait(id) {
                if !wasBusy { setSurveyJob(id, .stayPut) }
                if case .stopCamera = wait, !stopped {
                    await operators[id]?.ptz.stopAll()
                    stopped = true
                }
                wasBusy = true
                freeSince = nil
                setSurveyCamera(id, wait.reason)
            } else if !wasBusy {
                return true
            } else {
                let since = freeSince ?? Date()
                freeSince = since
                if Date().timeIntervalSince(since) >= SurveySafety.resumeAfter { return true }
                setSurveyCamera(id, "Free again. Carrying on in a few seconds.")
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return false
    }

    /// Moves a camera for the survey and waits until it has arrived and its picture has caught
    /// up. false when the survey is over.
    func surveyGo(_ id: UUID, to target: PTZPosition, speed: Double) async -> Bool {
        while true {
            guard await surveyWaitUntilFree(id), let op = operators[id] else { return false }
            setSurveyJob(id, .stayPut)
            // Tell the camera's operator this move is Spotter's, or it takes it for the joystick.
            op.noteDirectedMove()
            await op.ptz.move(to: target, speed: speed)
            let started = Date()
            var last: PTZPosition?
            var steadySince: Date?
            var interrupted = false
            while Date().timeIntervalSince(started) < 25 {
                try? await Task.sleep(for: .milliseconds(250))
                if surveyWait(id) != nil { interrupted = true; break }
                guard let p = await op.freshPosition() else { continue }
                if let l = last, l.isNear(p) { steadySince = steadySince ?? Date() } else { steadySince = nil }
                last = p
                guard let s = steadySince, Date().timeIntervalSince(started) > 0.75 else { continue }
                let there = abs(p.pan - target.pan) <= 80 && abs(p.tilt - target.tilt) <= 80 && abs(p.zoom - target.zoom) <= 160
                // Arrived, or stopped short (at the end of its travel) and isn't going further.
                if there || Date().timeIntervalSince(s) >= 1.5 { break }
            }
            if interrupted { continue }
            // Let the picture catch up with the head.
            try? await Task.sleep(for: .milliseconds(900))
            if surveyWait(id) != nil { continue }
            return true
        }
    }

    // MARK: - Asking Claude

    /// Asks Claude (once more after a short wait if it's busy or slow), counting what it costs.
    /// nil if it can't: the reason is shown on that camera's line.
    func surveyAsk<T>(_ id: UUID, price: ClaudePrice = .haiku, _ call: () async throws -> (T, ClaudeUsage)) async -> T? {
        for attempt in 0..<2 {
            guard settings.ai.canSpend() else {
                setSurveyCamera(id, ClaudeError.overBudget(settings.ai.monthlyCapDollars).localizedDescription)
                surveyStopRequested = true
                return nil
            }
            do {
                let (answer, usage) = try await call()
                let dollars = usage.dollars(price)
                changeSettings { $0.ai.add(dollars) }
                survey?.spent += dollars
                return answer
            } catch let e as ClaudeError where attempt == 0 && (e == .tooSlow || e == .cutOff || e == .badAnswer || {
                if case .http(let status, _) = e { return status == 429 || status >= 500 }
                return false
            }()) {
                try? await Task.sleep(for: .seconds(3))
            } catch {
                setSurveyCamera(id, error.localizedDescription)
                return nil
            }
        }
        return nil
    }

    // MARK: - Pictures

    private func surveyFrame(_ id: UUID) -> CVPixelBuffer? { operators[id]?.snapshot().frame }

    /// A clear picture for Claude, and the small one shown on the Room page. Waits up to 5
    /// seconds for the video if it has dropped out.
    private func surveyPictures(_ id: UUID) async -> (big: Data, small: Data?)? {
        for _ in 0..<20 {
            if let frame = surveyFrame(id), let big = surveyPictures.jpeg(for: id, frame: frame) {
                return (big, roomPictures.jpeg(for: id, frame: frame))
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        setSurveyCamera(id, "No picture from this camera, so the survey can't look.")
        return nil
    }

    private func surveyStill(_ id: UUID) async -> CGImage? {
        for _ in 0..<20 {
            if let image = surveyFrame(id).flatMap({ ImageShift.picture($0) }) { return image }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    // MARK: - Measuring the lens

    /// Pans and tilts a little at several zooms and measures how far the picture slides.
    func surveyMeasureLens(_ id: UUID, around centre: PTZPosition, guess: LensCalibration) async -> LensCalibration? {
        var pans: [LensCalibration.Measurement] = []
        var tilts: [LensCalibration.Measurement] = []
        for (n, zoom) in [0, 5461, 10923, 16384].enumerated() {
            for axis in [true, false] where axis || n % 2 == 0 {
                setSurveyCamera(id, "Measuring the lens (\(n + 1) of 4)")
                var step = 0.08 * (axis ? guess.panUnitsAcross(zoom: zoom) : guess.tiltUnitsDown(zoom: zoom))
                for _ in 0..<3 {
                    let base = PTZPosition(pan: centre.pan, tilt: centre.tilt, zoom: zoom)
                    guard await surveyGo(id, to: base, speed: 0.6) else { return nil }
                    guard let from = await operators[id]?.freshPosition(), let a = await surveyStill(id)
                    else { break }
                    let d = max(16, Int(step))
                    let moved = axis ? PTZPosition(pan: from.pan + d, tilt: from.tilt, zoom: from.zoom)
                                     : PTZPosition(pan: from.pan, tilt: RoomSurveyClamp.tilt(from.tilt + d), zoom: from.zoom)
                    guard await surveyGo(id, to: moved, speed: 0.6) else { return nil }
                    guard let to = await operators[id]?.freshPosition(), let b = await surveyStill(id),
                          let shift = ImageShift.shift(from: a, to: b) else { break }
                    let units = axis ? to.pan - from.pan : to.tilt - from.tilt
                    let slid = axis ? Double(shift.dx) : Double(shift.dy)
                    guard units != 0 else { break }   // the head can't go that way here (or this is too wide to pan)
                    // Too small to measure well: try a bigger step.
                    if abs(slid) < 0.02 { step *= 4; continue }
                    if abs(slid) < 0.5 {
                        let m = LensCalibration.Measurement(zoom: from.zoom, units: units, shift: slid)
                        if axis { pans.append(m) } else { tilts.append(m) }
                    }
                    break
                }
            }
        }
        return LensCalibration.fit(pan: pans, tilt: tilts, guess: guess)
    }

    // MARK: - Stage 1: the empty room

    func surveyEmptyRoom(_ id: UUID, client: ClaudeClient) async {
        guard let cam = camera(id) else { return }
        let known = cam.shots.map(\.position) + placeProposals.filter { $0.cameraID == id }.map(\.position)
        var lens = cam.lens ?? .marshallGuess
        let first = RoomSurvey.area(around: known, lens: lens)
        let centre = PTZPosition(pan: (first.pan.lowerBound + first.pan.upperBound) / 2,
                                 tilt: (first.tilt.lowerBound + first.tilt.upperBound) / 2, zoom: 0)
        if let measured = await surveyMeasureLens(id, around: centre, guess: lens) {
            lens = measured
            if var c = camera(id) {
                c.lens = measured
                updateCamera(c, restart: false)
            }
            record(String(format: "Measured %@'s lens: %.0f° across when wide", cam.name, measured.panUnitsPerWidth / Visca.unitsPerDegree))
        } else if surveyContinues {
            record("Couldn't measure \(cam.name)'s lens (the picture may be too plain); using the usual figures")
        }
        guard surveyContinues else { return }

        let area = RoomSurvey.area(around: known, lens: lens)
        let stops = RoomSurvey.sweepStops(pan: area.pan, tilt: area.tilt, lens: lens)
        var things: [FoundThing] = []
        for (i, stop) in stops.enumerated() {
            setSurveyCamera(id, "Looking around: picture \(i + 1) of \(stops.count)")
            guard await surveyGo(id, to: stop, speed: 0.6) else { return }
            guard let pictures = await surveyPictures(id) else { continue }
            var finder = client
            finder.model = SurveyClaude.findModel
            guard let found = await surveyAsk(id, price: .sonnet, { try await SurveyClaude.find(pictures.big, client: finder) }) else { return }
            things += SurveyClaude.things(found, at: stop, lens: lens)
        }
        let list = RoomSurvey.shotList(RoomSurvey.merge(things))
        var kept = 0
        for (n, found) in list.enumerated() where kept < RoomSurvey.emptyRoomMostShots {
            var thing = found
            for (size, offer) in RoomSurvey.sizes(for: thing.kind) where kept < RoomSurvey.emptyRoomMostShots {
                setSurveyCamera(id, "Trying shots: \(thing.name), \(size.rawValue) (\(n + 1) of \(list.count) things)")
                var attempt = FramingAttempt(start: RoomSurvey.framing(thing, size: size, lens: lens), lens: lens)
                var next: PTZPosition? = attempt.position
                var check: ShotCheck?
                var picture: Data?
                while let target = next {
                    guard await surveyGo(id, to: target, speed: 0.6) else { return }
                    guard let pictures = await surveyPictures(id) else { break }
                    picture = pictures.small
                    guard let answer = await surveyAsk(id, {
                        try await SurveyClaude.check(pictures.big, shows: "\(thing.name) (\(thing.kind.title))", size: size, client: client)
                    }) else { return }
                    check = answer
                    next = attempt.next(after: answer)
                }
                if attempt.missing { break }
                // The next, tighter framing starts where this one ended up.
                thing.pan = attempt.position.pan
                thing.tilt = attempt.position.tilt
                guard offer else { continue }
                let faces = thing.facesShow || check?.seats == "faces"
                // Already offered (the head couldn't zoom out further, or two finds were one thing).
                if placeProposals.contains(where: { $0.cameraID == id && RoomSurvey.sameShot($0.position, attempt.position) }) { continue }
                placeProposals.append(PlaceProposal(
                    cameraAddress: cam.host, cameraID: id, position: attempt.position, seconds: 0, visits: 1,
                    name: "\(thing.name) · \(size.rawValue)", place: faces ? .congregation : thing.kind,
                    facesShow: faces, named: true, picture: picture, note: "Found by the room survey"))
                kept += 1
                survey?.found += 1
            }
        }
        setSurveyCamera(id, "Done: \(list.count) things, \(kept) shots to look at below.")
    }

    // MARK: - Stage 2: the warm-up

    /// Where to watch for people: the stage places found or saved, a little wider, or the whole
    /// area if none are known yet.
    private func warmUpVisits(_ cam: CameraConfig, lens: LensCalibration) -> [PTZPosition] {
        let stage: Set<PlaceKind> = [.speaker, .instrument, .singers, .stageWide]
        let places = placeProposals.filter { $0.cameraID == cam.id && $0.place.map(stage.contains) == true }.map(\.position)
            + cam.shots.filter { $0.place.map(stage.contains) == true }.map(\.position)
        var visits: [PTZPosition] = []
        for p in places {
            let fov = max(lens.fieldOfViewFraction(zoom: p.zoom), 0.5)
            let wider = PTZPosition(pan: p.pan, tilt: p.tilt, zoom: lens.zoom(forFieldOfView: fov))
            let third = lens.panUnitsAcross(zoom: wider.zoom) / 3
            if !visits.contains(where: { abs(Double($0.pan - wider.pan)) < third && abs(Double($0.tilt - wider.tilt)) < third }) {
                visits.append(wider)
            }
        }
        if visits.isEmpty {
            let area = RoomSurvey.area(around: cam.shots.map(\.position), lens: lens)
            visits = RoomSurvey.sweepStops(pan: area.pan, tilt: area.tilt, lens: lens)
        }
        return Array(visits.prefix(8))
    }

    func surveyWarmUp(_ id: UUID, client: ClaudeClient) async {
        guard let cam = camera(id), let op = operators[id] else { return }
        let lens = cam.lens ?? .marshallGuess
        let visits = warmUpVisits(cam, lens: lens)
        var sightings: [PersonSighting] = []
        var tried: [PersonSpot] = []
        var framed = 0
        while surveyContinues {
            for (i, visit) in visits.enumerated() {
                setSurveyCamera(id, "Watching for people: place \(i + 1) of \(visits.count)\(framed > 0 ? ", \(framed) shots so far" : "")")
                guard await surveyGo(id, to: visit, speed: 0.4) else { return }
                let until = Date().addingTimeInterval(20)
                while Date() < until, surveyContinues, surveyWait(id) == nil {
                    let now = Date().timeIntervalSince1970
                    for t in op.snapshot().tracks where t.hits >= 3 {
                        sightings.append(RoomSurvey.sighting(box: t.box, at: visit, lens: lens, t: now))
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            let fresh = RoomSurvey.personSpots(sightings).filter { s in
                !tried.contains { abs(Double($0.pan - s.pan)) <= RoomSurvey.sameThing && abs(Double($0.tilt - s.tilt)) <= RoomSurvey.sameThing }
            }
            for spot in fresh.prefix(4) where surveyContinues {
                tried.append(spot)
                framed += await frameSpot(spot, camera: cam, lens: lens, client: client)
            }
        }
    }

    /// Frames the person at a spot medium then close, using Spotter's own following so the
    /// framing is what it would do in a service, and has Claude say their role.
    private func frameSpot(_ spot: PersonSpot, camera cam: CameraConfig, lens: LensCalibration, client: ClaudeClient) async -> Int {
        let id = cam.id
        var role: RoomNamer.Answer?
        var count = 0
        for size in [ShotSize.medium, .close] {
            setSurveyCamera(id, "Trying a \(size.rawValue) shot of someone on the stage")
            guard await surveyGo(id, to: RoomSurvey.framing(spot, size: size, lens: lens), speed: 0.4),
                  let op = operators[id] else { return count }
            guard !op.snapshot().tracks.isEmpty else { return count }   // they've gone
            setSurveyJob(id, .follow(size))
            var last: PTZPosition?
            var steadySince: Date?
            let started = Date()
            while Date().timeIntervalSince(started) < 12, surveyContinues, surveyWait(id) == nil {
                try? await Task.sleep(for: .milliseconds(250))
                guard let p = await op.freshPosition() else { continue }
                if let l = last, l.isNear(p) { steadySince = steadySince ?? Date() } else { steadySince = nil }
                last = p
                if let s = steadySince, Date().timeIntervalSince(s) >= 2 { break }
            }
            setSurveyJob(id, .stayPut)
            guard surveyContinues, surveyWait(id) == nil, let position = await op.freshPosition(),
                  let pictures = await surveyPictures(id) else { return count }
            if role == nil {
                var namer = client
                namer.model = SurveyClaude.spotModel
                role = await surveyAsk(id, price: .sonnet, { try await SurveyClaude.nameSpot(pictures.big, client: namer) })
                guard role != nil else { return count }
            }
            guard let role else { return count }
            let faces = role.facesInSeats
            let name = role.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if placeProposals.contains(where: { $0.cameraID == id && RoomSurvey.sameShot($0.position, position) }) { continue }
            placeProposals.append(PlaceProposal(
                cameraAddress: cam.host, cameraID: id, position: position, seconds: 0, visits: 1,
                name: "\(name.isEmpty ? "Person" : String(name.prefix(40))) · \(size.rawValue)",
                place: faces ? .congregation : (PlaceKind(rawValue: role.kind) ?? .other),
                facesShow: faces, named: true, picture: pictures.small, note: "Seen during the warm-up"))
            survey?.found += 1
            count += 1
        }
        markInstrumentsInUse(near: spot, camera: id)
        return count
    }

    /// An instrument found in the empty room with someone at it during the warm-up is in use.
    private func markInstrumentsInUse(near spot: PersonSpot, camera id: UUID) {
        let withinPan = RoomSurvey.sameThing, withinTilt = 8 * Visca.unitsPerDegree
        for i in placeProposals.indices where placeProposals[i].cameraID == id && placeProposals[i].place == .instrument
            && abs(Double(placeProposals[i].position.pan - spot.pan)) <= withinPan
            && abs(Double(placeProposals[i].position.tilt - spot.tilt)) <= withinTilt {
            placeProposals[i].note = "Found by the room survey · played during the warm-up"
        }
    }

    // MARK: - Finishing

    func finishSurvey(returningTo starts: [UUID: PTZPosition]) async {
        let stage = survey?.stage
        for (id, start) in starts {
            // Put back only cameras the survey may still move (not live, not being steered).
            guard surveyWait(id, running: true) == nil, let op = operators[id] else { continue }
            op.noteDirectedMove()
            await op.ptz.move(to: start, speed: 0.5)
        }
        if stage == .warmUp {
            // Instruments nobody played go last.
            let unplayed = { (p: PlaceProposal) in p.place == .instrument && p.note == "Found by the room survey" }
            placeProposals = placeProposals.filter { !unplayed($0) } + placeProposals.filter(unplayed)
        }
        let found = survey?.found ?? 0
        let spent = survey?.spent ?? 0
        let timedOut = !surveyStopRequested
        surveyJobs.removeAll()
        applyMode()
        survey = nil
        surveyTask = nil
        surveyStopRequested = false
        var text = found == 0 ? "The survey found no shots." : "The survey found \(found) shots. They're below: keep the ones you want."
        if timedOut { text += " (It stopped by itself at its time limit.)" }
        text += spent < 0.01 ? " Claude cost less than a cent." : String(format: " Claude cost $%.2f.", spent)
        surveyStatus = text
        record("Room survey finished: \(found) shots offered")
        if Self.testSurvey != nil {
            Self.testLog(text)
            if let out = ProcessInfo.processInfo.environment["SPOTTER_TEST_SURVEY_OUT"] {
                let file = PlacesFile(source: "Test survey", places: placeProposals)
                try? JSONEncoder().encode(file).write(to: URL(fileURLWithPath: out))
            }
        }
    }
}

/// Keeps survey moves inside what the head can do.
enum RoomSurveyClamp {
    static func tilt(_ v: Int) -> Int { max(Visca.tiltMin, min(Visca.tiltMax, v)) }
}
