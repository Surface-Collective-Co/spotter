import Foundation
import SpotterCore

/// Listening to the director on comms and following the calls.
extension AppModel {
    var voice: VoiceConfig { settings.voice }

    func updateVoice(_ v: VoiceConfig) {
        guard v != settings.voice else { return }
        // Listen only ↔ Follow calls needs no new start: only off ↔ on, or another input.
        let restart = (v.mode == .off) != (settings.voice.mode == .off) || v.inputID != settings.voice.inputID
        changeSettings { $0.voice = v }
        if restart { restartVoice() } else { voiceInput?.updateHints(voiceVocabulary.hints) }
    }

    /// The sources the director can call (switcher inputs only, not macros), and the keys.
    var voiceSources: [VoiceSource] {
        VoiceSource.list(buttons: WorkspaceTake.sources(switcherButtons, make: switcher.make),
                         cameras: settings.cameras, voice: voice)
    }

    var voiceVocabulary: CallVocabulary {
        var keys: [VoiceKey] = switcher.extraKeys.filter { !$0.name.isEmpty }.map { VoiceKey(name: $0.name, number: $0.keyNumber) }
        if let k = switcher.lowerThirdKey {
            keys.append(VoiceKey(name: "lower third", number: k))
            keys.append(VoiceKey(name: "caption", number: k))
        }
        if !keys.contains(where: { $0.name.lowercased() == "lyrics" }) {
            keys.append(VoiceKey(name: "lyrics", number: switcher.keyRepair.key))
        }
        return CallVocabulary(sources: voiceSources, keys: keys)
    }

    /// A sound file to listen to instead of an input, for testing (`SPOTTER_VOICE_FILE`).
    private var voiceTestFile: URL? {
        ProcessInfo.processInfo.environment["SPOTTER_VOICE_FILE"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    func restartVoice() {
        voiceInput?.stop()
        voiceInput = nil
        voiceGeneration += 1
        voiceListeners = [:]
        voiceListening = false
        voiceQuiet = false
        voiceLevel = -160
        voiceProblem = nil
        guard voice.mode != .off else { return }
        if let script = ProcessInfo.processInfo.environment["SPOTTER_VOICE_SCRIPT"], !script.isEmpty {
            playVoiceScript(URL(fileURLWithPath: script))
            return
        }
        let file = voiceTestFile
        guard file != nil || !voice.inputID.isEmpty else {
            voiceProblem = "Choose the sound input the comms bodypack is plugged into."
            return
        }
        let generation = voiceGeneration
        let input = VoiceInput { [weak self] event in
            Task { @MainActor in
                guard let self, self.voiceGeneration == generation else { return }
                self.handleVoice(event)
            }
        }
        voiceInput = input
        let deviceID = voice.inputID
        let hints = voiceVocabulary.hints
        Task {
            if let problem = await VoiceInput.requestPermission(needsMicrophone: file == nil) {
                if file != nil { voiceLog("voice problem: \(problem)") }
                if voiceInput === input { voiceProblem = problem }
                return
            }
            guard voiceInput === input else { return }
            input.start(deviceID: deviceID, file: file, hints: hints)
        }
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// For tests with a sound file only.
    private func voiceLog(_ line: String) { FileHandle.standardError.write(Data((line + "\n").utf8)) }

    func handleVoice(_ event: VoiceInput.Event) {
        // Testing with a sound file: say what happens, so a script can check it.
        if voiceTestFile != nil || ProcessInfo.processInfo.environment["SPOTTER_VOICE_SCRIPT"] != nil {
            switch event {
            case .level: break
            case let .heard(stretch, text, isFinal): voiceLog("voice heard \(stretch)\(isFinal ? " final" : ""): \(text)")
            case .problem(let p): voiceLog("voice problem: \(p)")
            case .listening: voiceLog("voice listening")
            }
        }
        switch event {
        case .listening:
            voiceListening = true
            voiceProblem = nil
            voiceStartedAt = now
            voiceLoudAt = now
        case .problem(let problem):
            voiceListening = false
            voiceProblem = problem
        case .level(let level):
            if level > VoiceInput.silence { voiceLoudAt = now; voiceQuiet = false }
            // The meter needs only a few changes a second.
            if now - voiceLevelShownAt > 0.15 { voiceLevel = level; voiceLevelShownAt = now }
        case let .heard(stretch, text, isFinal):
            guard voice.mode != .off else { return }
            showHeard(text, stretch: stretch)
            var listener = voiceListeners[stretch] ?? CallListener()
            let calls = listener.hear(text, isFinal: isFinal, now: now, voiceVocabulary)
            voiceListeners[stretch] = isFinal ? nil : listener
            voiceListeners = voiceListeners.filter { $0.key >= stretch - 2 }
            calls.forEach(followCall)
        }
    }

    /// For tests: plays the recognizer's part from a file of "seconds: words" lines, word by word
    /// like its growing guesses, so everything after the recognizer can be checked without a microphone.
    private func playVoiceScript(_ url: URL) {
        let lines = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { line -> (Double, String)? in
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let t = Double(parts[0].trimmingCharacters(in: .whitespaces)) else { return nil }
            return (t, parts[1].trimmingCharacters(in: .whitespaces))
        }
        handleVoice(.listening)
        let generation = voiceGeneration
        Task {
            let start = now
            for (stretch, (at, text)) in lines.enumerated() {
                try? await Task.sleep(for: .seconds(max(0, at - (now - start))))
                let words = text.split(separator: " ")
                for n in 1...max(1, words.count) {
                    guard voiceGeneration == generation else { return }
                    handleVoice(.heard(stretch: stretch + 1, text: words.prefix(n).joined(separator: " "), isFinal: false))
                    try? await Task.sleep(for: .milliseconds(150))
                }
                try? await Task.sleep(for: .milliseconds(1200))
                guard voiceGeneration == generation else { return }
                handleVoice(.heard(stretch: stretch + 1, text: text, isFinal: true))
            }
            voiceLog("voice script done")
        }
    }

    private func showHeard(_ text: String, stretch: Int) {
        guard !text.isEmpty else { return }
        if let i = voiceHeardStretches.lastIndex(of: stretch), i < voiceHeard.count {
            voiceHeard[i] = text
        } else {
            voiceHeard.append(text)
            voiceHeardStretches.append(stretch)
        }
        if voiceHeard.count > 5 {
            voiceHeard.removeFirst(voiceHeard.count - 5)
            voiceHeardStretches.removeFirst(voiceHeardStretches.count - 5)
        }
    }

    /// A few times a second: calls that were waiting for a pause, and silence on the input.
    func tickVoice() {
        guard voice.mode != .off else { return }
        let vocab = voiceVocabulary
        for (stretch, var listener) in voiceListeners {
            let calls = listener.tick(now: now, vocab)
            voiceListeners[stretch] = listener
            calls.forEach(followCall)
        }
        if voiceListening, now - voiceLoudAt > 120, !voiceQuiet {
            voiceQuiet = true
            record("No sound from the director's comms for 2 minutes")
        }
    }

    /// A call typed in Setup or sent by Claude, as if the director said it.
    @discardableResult
    func tryCall(_ text: String) -> [String] {
        var listener = CallListener()
        let calls = listener.hear(text, isFinal: true, now: now, voiceVocabulary)
        guard !calls.isEmpty else {
            voiceLastAction = "“\(text)” isn't a call Spotter knows."
            return [voiceLastAction ?? ""]
        }
        return calls.map { followCall($0); return voiceLastAction ?? "" }
    }

    // MARK: - Doing what was called

    private enum Plan {
        case refuse(String)
        /// What it did (past) and would do (future), and doing it.
        case act(past: String, future: String, run: () -> Void)
    }

    func followCall(_ heard: HeardCall) {
        let following = voice.mode == .follow
        let words = "Heard “\(heard.words)”"
        switch plan(heard.call) {
        case .refuse(let why):
            voiceLastAction = "\(words), but \(why)"
        case let .act(past, future, run):
            if following {
                run()
                voiceLastAction = "\(words): \(past)."
                // The timeline is saved, so it keeps what was done, never the words heard.
                record("The director's call: \(past)")
            } else {
                voiceLastAction = "\(words): would \(future) (Listen only)."
                // Keep track of what's readied anyway, so a later “take” reads true.
                switch heard.call {
                case let .ready(id, transition): voiceReadied = ReadiedSource(id: id, transition: transition, at: now)
                case .take: voiceReadied = nil
                default: break
                }
            }
        }
        if voiceTestFile != nil || ProcessInfo.processInfo.environment["SPOTTER_VOICE_SCRIPT"] != nil { voiceLog("voice call: \(voiceLastAction ?? "")") }
    }

    private func source(_ id: UUID) -> VoiceSource? { voiceSources.first { $0.id == id } }

    private func isLive(_ s: VoiceSource) -> Bool {
        guard let input = switcher.make.tallyNumber(s.source) else { return false }
        return rehearsal ? deskProgram.contains(input) : isOnProgram(s.source)
    }

    private func plan(_ call: DirectorCall) -> Plan {
        switch call {
        case .unknown(let n):
            return .refuse("nothing is number \(n). Set the numbers in Setup → Director's voice.")

        case let .ready(id, transition):
            guard switcher.enabled else { return .refuse("the switcher isn't set up in Spotter.") }
            guard let s = source(id) else { return .refuse("that source is gone.") }
            if isLive(s) {
                // “Take two, ready one”: one is still live for a moment. Remember it for the next take;
                // the switcher puts it on preview by itself as it comes off.
                return .act(past: "readied \(s.name) for the next take", future: "ready \(s.name) for the next take") { [self] in
                    voiceReadied = ReadiedSource(id: id, transition: transition, at: now)
                }
            }
            return .act(past: "readied \(s.name)", future: "ready \(s.name)") { [self] in
                voiceReadied = ReadiedSource(id: id, transition: transition, at: now)
                voiceStagedID = id
                voiceStageCount += 1
                queueSwitcher("ready \(s.name)") { [self] in preview(s.source) }
            }

        case let .take(id, transition):
            guard switcher.enabled else { return .refuse("the switcher isn't set up in Spotter.") }
            let readied = voiceReadied.flatMap { $0.isFresh(now: now) ? $0 : nil }
            guard let id = id ?? readied?.id else { return .refuse("nothing was readied.") }
            guard let s = source(id) else { return .refuse("that source is gone.") }
            if isLive(s) { return .refuse("\(s.name) is already live.") }
            if !rehearsal, let concern = invitationConcern(for: s.source) { return .refuse(concern) }
            if let problem = workspaceOutput.problem { return .refuse(problem) }
            let chosen = transition ?? (call == .take(nil, nil) || id == readied?.id ? readied?.transition : nil)
            let how = chosen.map { $0 == .cut ? " with a cut" : " with a mix" } ?? ""
            let off = autoArmed ? ", and turned automatic switching off" : ""
            return .act(past: "took \(s.name)\(how)\(off)", future: "take \(s.name)\(how)") { [self] in
                voiceReadied = nil
                _ = disarmForDirector()
                voiceQueuedTakes.append(s.id)
                queueSwitcher("take \(s.name)", done: { [self] in
                    if let i = voiceQueuedTakes.firstIndex(of: s.id) { voiceQueuedTakes.remove(at: i) }
                }) { [self] in voiceTake(s, mix: chosen.map { $0 == .mix }) }
            }

        case let .nudge(id, direction):
            if let refusal = moveRefusal(id) { return .refuse(refusal) }
            let name = camera(id)?.name ?? "the camera"
            let number = source(id).map { "\($0.number)" } ?? name
            return .act(past: "\(direction.pastWords) \(name), and Spotter holds it there until “\(number) follow”",
                        future: "\(direction.words) \(name)") { [self] in
                let (pan, tilt, zoom): (Double, Double, Double) = switch direction {
                case .zoomIn: (0, 0, 0.4)
                case .zoomOut: (0, 0, -0.4)
                case .panLeft: (-0.3, 0, 0)
                case .panRight: (0.3, 0, 0)
                case .tiltUp: (0, 0.3, 0)
                case .tiltDown: (0, -0.3, 0)
                }
                nudge(id, pan: pan, tilt: tilt, zoom: zoom)
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    nudge(id, pan: 0, tilt: 0, zoom: 0)
                }
            }

        case let .shot(id, shotID):
            if let refusal = moveRefusal(id) { return .refuse(refusal) }
            guard let cam = camera(id), let shot = cam.usableShots.first(where: { $0.id == shotID }) else { return .refuse("that shot is gone.") }
            return .act(past: "sent \(cam.name) to \(shot.name)", future: "send \(cam.name) to \(shot.name)") { [self] in
                goToShot(id, shot: shot)
            }

        case let .move(id, moveID):
            if let refusal = moveRefusal(id) { return .refuse(refusal) }
            guard let cam = camera(id), let move = cam.usableMoves.first(where: { $0.id == moveID }) else { return .refuse("that move is gone.") }
            return .act(past: "played “\(move.name)” on \(cam.name)", future: "play “\(move.name)” on \(cam.name)") { [self] in
                playMove(id, move: move)
            }

        case .resume(let id):
            guard let cam = camera(id), cam.turns else { return .refuse("Spotter doesn't run that camera.") }
            if mode == .manual { return .refuse("Spotter is on Hands Off, so it leaves the cameras to the joysticks.") }
            return .act(past: "gave \(cam.name) back to Spotter", future: "give \(cam.name) back to Spotter") { [self] in
                setPaused(id, false)
            }

        case let .key(number, on):
            guard switcher.enabled else { return .refuse("the switcher isn't set up in Spotter.") }
            let name = voiceVocabulary.keys.first { $0.number == number }?.name ?? "Key \(number)"
            let what = on ? "put \(name) on" : "took \(name) off"
            return .act(past: what, future: on ? "put \(name) on" : "take \(name) off") { [self] in
                queueSwitcher(on ? "put \(name) on" : "take \(name) off") { [self] in setKey(number, show: on) }
            }

        case .fadeToBlack:
            guard switcher.enabled else { return .refuse("the switcher isn't set up in Spotter.") }
            // Fade to black is an on/off switch: a second call straight after would bring the picture back.
            if let at = voiceFadedAt, now - at < 15 { return .refuse("it already faded to black a moment ago.") }
            return .act(past: "pressed Fade to black", future: "press Fade to black") { [self] in
                voiceFadedAt = now
                queueSwitcher("fade to black") { [self] in fadeToBlack() }
            }
        }
    }

    /// Why a spoken call can't move this camera, if it can't.
    private func moveRefusal(_ id: UUID) -> String? {
        guard let cam = camera(id) else { return "that camera is gone." }
        let snap = snapshots[id]
        let input = cam.switcherInput
        return VoiceSafety.refusal(.init(
            cameraName: cam.name, turns: cam.turns, isPractice: cam.kind == .practice,
            isLive: (input.map { onAir.isOnProgram($0) || onAir.protects($0) } ?? false) || snap?.onAir == true
                || voiceQueuedTakes.contains(id)
                || (input != nil && workspaceOutput.pending.map { switcher.make.tallyNumber($0.choice.button.source) == input } == true),
            rehearsal: rehearsal, handsOff: mode == .manual,
            joystickActive: snap?.manualControl ?? false, phoneSteering: nudgeWatch.steering.contains(id),
            switcherLost: switcherLost,
            controlProblem: snap == nil ? "it isn't connected" : snap?.controlProblem))
    }

    /// Runs called switcher work after what was called before it, once the switcher is free (a lyrics
    /// fade, or the last take not yet confirmed), so nothing said in one breath is dropped or reordered.
    func queueSwitcher(_ what: String, done: (@MainActor () -> Void)? = nil, _ work: @escaping @MainActor () -> Void) {
        let previous = voiceWork
        voiceWork = Task { [self] in
            await previous?.value
            defer { done?() }
            let giveUp = now + 3
            while isSendingSwitcherCommand || workspaceOutput.pending != nil {
                guard now < giveUp else {
                    voiceLastAction = "Couldn't \(what): the switcher stayed busy. Do it by hand."
                    return
                }
                try? await Task.sleep(for: .milliseconds(40))
            }
            work()
            // Let the command go out before the next one is looked at.
            try? await Task.sleep(for: .milliseconds(60))
        }
    }

    /// Takes a source the director called, once the switcher is free.
    private func voiceTake(_ s: VoiceSource, mix: Bool?) {
        guard !isLive(s) else { return }
        // The moment may have changed while it waited.
        if !rehearsal, let concern = invitationConcern(for: s.source) {
            voiceLastAction = "Didn't take \(s.name): \(concern)"
            return
        }
        voiceStagedID = nil
        voiceStageCount += 1
        let button = SwitcherButtonConfig(id: s.id, name: s.name, source: s.source)
        // A key (lyrics) also shows on Program in tally, and then a take can't be confirmed: take it directly.
        if rehearsal || (tallyIsReceiving && deskProgram.count == 1) {
            let choice = WorkspaceTake(button: button, program: deskProgram, mode: mode, rehearsal: rehearsal,
                                       make: switcher.make, mix: mix ?? switcher.smoothTakes)
            if !takeFromWorkspace(choice, byVoice: true) {
                voiceLastAction = "Couldn't take \(s.name). Check Program on the switcher."
            }
        } else {
            take(s.source, mix: mix)
        }
    }
}

extension DirectorCall.Nudge {
    var pastWords: String {
        switch self {
        case .zoomIn: return "pushed in on"
        case .zoomOut: return "went wider on"
        case .panLeft: return "panned left on"
        case .panRight: return "panned right on"
        case .tiltUp: return "tilted up on"
        case .tiltDown: return "tilted down on"
        }
    }
}

// MARK: - What it says, and Claude

extension AppModel {
    /// Something wrong with listening, in words.
    var voiceTrouble: String? {
        guard voice.mode != .off else { return nil }
        return voiceProblem ?? (voiceQuiet ? "No sound from the director's comms for 2 minutes. Check the bodypack and its cable." : nil)
    }

    /// One line for the main window, the Director desk and the phone: what's wrong, or what was last heard.
    var directorLine: String? {
        guard voice.mode != .off else { return nil }
        return voiceTrouble ?? voiceLastAction
            ?? (voice.mode == .listen ? "Listening to the director (Listen only)" : "Listening to the director")
    }

    func voiceInfo() -> [String: Any] {
        [
            "mode": ["off": "off", "listen": "listen_only", "follow": "follow_calls"][voice.mode.rawValue] ?? "off",
            "input": voice.inputName.isEmpty ? NSNull() : voice.inputName,
            "inputs_on_this_mac": VoiceInput.devices().map(\.name),
            "listening": voiceListening,
            "problem": voiceTrouble ?? NSNull(),
            "last_call": voiceLastAction ?? NSNull(),
            "calls": voiceSources.map { s -> [String: Any] in
                let own = voice.call(for: s.id).name
                return ["source": s.name, "number": s.number, "also_called": own,
                        "shots": s.shots.map(\.name), "moves": s.moves.map(\.name)]
            },
        ]
    }

    func changeVoiceForClaude(_ a: ToolArgs) throws -> ToolResult {
        var v = voice
        var said = try ConnectorEdits.voice(&v, a, sources: voiceSources)
        if let name = a.string("input") {
            let devices = VoiceInput.devices()
            guard let d = devices.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })
                ?? devices.first(where: { $0.name.localizedCaseInsensitiveContains(name) }) else {
                throw EditProblem("No sound input called “\(name)”. This Mac has: " + (devices.isEmpty ? "none" : devices.map(\.name).joined(separator: ", ")) + ".")
            }
            v.inputID = d.id
            v.inputName = d.name
            said.append("listening to \(d.name)")
        }
        guard !said.isEmpty else { throw EditProblem("Say what to change.") }
        updateVoice(v)
        return .text("Director's voice: " + said.joined(separator: "; ") + ". Saved.")
    }

    func tryCallForClaude(_ a: ToolArgs) throws -> ToolResult {
        guard let text = a.string("call"), !text.isEmpty else { throw EditProblem("Send the call's words, e.g. “take two”.") }
        guard voice.mode != .off else { throw EditProblem("Spotter isn't listening to the director. Turn on listen_only or follow_calls first (change_voice).") }
        var listener = CallListener()
        let calls = listener.hear(text, isFinal: true, now: ProcessInfo.processInfo.systemUptime, voiceVocabulary)
        guard !calls.isEmpty else { throw EditProblem("“\(text)” isn't a call Spotter knows.") }
        var lines: [String] = []
        for heard in calls {
            // Claude moving a camera keeps Claude's own rule, whoever's words they are.
            let moved: UUID? = switch heard.call {
            case .nudge(let id, _), .shot(let id, _), .move(let id, _): id
            default: nil
            }
            if voice.mode == .follow, let id = moved, let cam = camera(id), let no = refusal(cam) {
                lines.append("“\(heard.words)”: \(no)")
                continue
            }
            followCall(heard)
            lines.append(voiceLastAction ?? "")
        }
        return .text(lines.joined(separator: " "))
    }
}
