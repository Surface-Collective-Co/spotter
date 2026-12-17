import Foundation
import SpotterCore

/// What Spotter hears on the ATEM, in words.
struct SoundStatus: Equatable {
    var words: String
    var isFine: Bool
}

/// Recording the service and going live. People press the buttons; Spotter never starts or stops
/// anything by itself. It watches, and says when something isn't right (`RecordingWatch`).
extension AppModel {
    static let atemRecorderID = "atem"
    static let stillBusy = "Spotter is still busy with the last press. Try again in a moment."

    var recording: RecordingConfig { settings.recording }

    /// The ATEM, when Spotter runs one.
    private var recordingAtem: AtemClient? { link as? AtemClient }

    var isRecording: Bool { recorders.contains { $0.report.connected && $0.report.isRecording } }
    /// Some recorder could still be started.
    var canStartRecording: Bool { recorders.contains { !($0.report.connected && $0.report.isRecording) } }
    var isStreaming: Bool { stream?.connected == true && (stream?.phase == .live || stream?.phase == .connecting) }
    /// "YouTube", or plain words when the ATEM doesn't say.
    var streamPlace: String { stream.flatMap { $0.service.isEmpty ? nil : $0.service } ?? "the streaming service set on the \(stream?.device ?? "ATEM")" }

    func updateRecordingSettings(_ c: RecordingConfig) {
        guard c != settings.recording else { return }
        changeSettings { $0.recording = c }
        restartRecorders()
    }

    /// Connects to the HyperDecks in the settings, leaving the ones that didn't change alone.
    func restartRecorders() {
        let wanted = settings.recording.hyperDecks.filter { !$0.host.isEmpty }
        for (id, deck) in decks where !wanted.contains(where: { $0.id == id && $0.host == deck.host && UInt16(clamping: $0.port) == deck.port }) {
            decks[id] = nil
            recordingWatch.forget(id.uuidString)
            Task { await deck.close() }
        }
        for d in wanted where decks[d.id] == nil {
            let client = HyperDeckClient(host: d.host, port: UInt16(clamping: d.port))
            decks[d.id] = client
            Task { await client.start() }
        }
        restartEncoder()
    }

    /// Connects to the Web Presenter or Streaming Encoder in the settings, if there is one.
    private func restartEncoder() {
        let c = settings.recording
        let port = UInt16(clamping: c.encoderPort)
        if let old = encoder {
            if old.host == c.encoderHost, old.port == port { return }
            encoder = nil
            recordingWatch.forgetStream()
            Task { await old.close() }
        }
        guard !c.encoderHost.isEmpty else { return }
        let client = EncoderClient(host: c.encoderHost, port: port)
        encoder = client
        recordingWatch.forgetStream()
        Task { await client.start() }
    }

    // MARK: - Watching

    private func recorderList() -> [RecordingWatch.Recorder] {
        var out = settings.recording.hyperDecks.compactMap { d in
            decks[d.id].map { RecordingWatch.Recorder(id: d.id.uuidString, name: d.name.isEmpty ? "HyperDeck" : d.name, report: $0.live.now) }
        }
        if settings.recording.atemRecords {
            var report = atemNow?.recorder ?? RecorderReport()
            if atemNow == nil { report.problem = "isn't the switcher Spotter runs (Setup → Switcher)." }
            out.append(.init(id: Self.atemRecorderID, name: "ATEM", report: report))
        }
        return out
    }

    /// Runs four times a second.
    func updateRecording() {
        let list = recorderList()
        let s = encoder != nil ? encoder?.live.now : settings.recording.atemStreams ? atemNow?.stream ?? StreamReport() : nil
        let now = ProcessInfo.processInfo.systemUptime
        let events = recordingWatch.update(.init(recorders: list, stream: s, mode: mode, rehearsal: rehearsal,
                                                 lowDiskSeconds: settings.recording.lowDiskMinutes * 60), now: now)
        events.forEach { record($0) }
        if list != recorders { recorders = list }
        if s != stream { stream = s }
        let wantsSound = settings.recording.warnsWhenSilent
        if let atem = recordingAtem, soundAsked?.of !== atem || soundAsked?.on != wantsSound {
            soundAsked = (atem, wantsSound)
            Task { await atem.listen(wantsSound) }
        }
        let goingOut = isRecording || (s?.connected == true && s?.phase == .live)
        soundWatch.update(.init(sound: atemNow?.sound, goingOut: goingOut, mode: mode, rehearsal: rehearsal,
                                isBlack: atemNow?.isBlack(me: switcher.me) ?? false, seconds: settings.recording.silentSeconds), now: now)
            .forEach { record($0) }
        let words = describeSound(now: now)
        if words != soundStatus { soundStatus = words }
        // The sound goes first: it's the one nobody in the room notices.
        let all = (soundWatch.warning.map { [$0] } ?? []) + recordingWatch.warnings
        let warnings = all.filter { $0.level == .serious } + all.filter { $0.level == .notice }
        if warnings != recordingWarnings { recordingWarnings = warnings }
        let since = list.filter { $0.report.connected && $0.report.isRecording }.compactMap { recordingWatch.since($0.id) }.min()
        let seconds = since.map { Int(now - $0) }
        if seconds != recordingSeconds { recordingSeconds = seconds }
        let liveFor = recordingWatch.streamingSince.map { Int(now - $0) }
        if liveFor != streamSeconds { streamSeconds = liveFor }
    }

    func dismiss(_ warning: RecordingWarning) {
        guard let about = warning.about else { return }
        if about == SoundWatch.id { soundWatch.dismiss() } else { recordingWatch.dismiss(about) }
        updateRecording()
    }

    /// How the ATEM's sound is doing; nil when Spotter isn't listening to one.
    private func describeSound(now: Double) -> SoundStatus? {
        guard settings.recording.warnsWhenSilent, let atem = atemNow, atem.connected else { return nil }
        guard atem.state.tellsSound else { return .init(words: "this ATEM doesn't tell its sound levels", isFine: false) }
        guard let sound = atem.sound else { return .init(words: "listening…", isFine: false) }
        guard let heard = sound.heardAt, now - heard < 10 else { return .init(words: "silent", isFine: false) }
        return .init(words: "there's sound", isFine: true)
    }

    /// How one recorder is doing, e.g. "recording, 3 h 10 min left".
    func describe(_ r: RecorderReport) -> String {
        guard r.connected else { return r.problem ?? "connecting…" }
        if r.fault == .cantRecord { return RecorderReport.Fault.cantRecord.words }
        var parts = [r.isRecording ? "recording" : r.fault == nil ? "ready" : nil, r.fault?.words].compactMap { $0 }
        if let left = r.secondsLeft, left > 0 { parts.append("\(RecordingWords.timeLeft(left)) left") }
        return parts.joined(separator: ", ")
    }

    func describe(_ s: StreamReport) -> String {
        guard s.connected else { return s.problem.map { "the \(s.device) \($0.trimmingCharacters(in: CharacterSet(charactersIn: ".")))" } ?? "the \(s.device) isn't connected" }
        guard s.canStream else { return "this ATEM can't stream by itself" }
        let place = s.service.isEmpty ? "" : " \(s.phase == .live ? "on" : "to") \(s.service)"
        switch s.phase {
        case .off: return "not live" + (s.service.isEmpty ? "" : ", set up for \(s.service)")
        case .connecting: return "connecting\(place)"
        case .live: return "live\(place)" + (s.bitsPerSecond.map { String(format: ", %.1f Mb/s", Double($0) / 1_000_000) } ?? "")
        case .stopping: return "ending"
        }
    }

    // MARK: - Buttons

    func startRecording() { Task { _ = await setRecording(true) } }
    func stopRecording() { Task { _ = await setRecording(false) } }
    func goLive() { Task { _ = await setStreaming(true) } }
    func endStream() { Task { _ = await setStreaming(false) } }

    /// Starts every recorder, or stops them all. What went wrong, in words, or nil.
    func setRecording(_ on: Bool) async -> String? {
        guard !recordingBusy else { return fail(Self.stillBusy) }
        recordingMessage = nil
        // Asked afresh: the list on the screen can be a moment old.
        let all = recorderList()
        guard !all.isEmpty else { return fail("No recorder is set up yet (Setup → Recording).") }
        if on, rehearsal {
            record("Rehearsal: Record pressed")
            return fail("Rehearsal is on, so nothing was started.")
        }
        if on { recordingWatch.expectStart() }
        let these = all.filter { !$0.report.connected || $0.report.isRecording != on }
        guard !these.isEmpty else { return nil }
        recordingBusy = true
        defer { recordingBusy = false }
        record(on ? "Record pressed" : "Stop pressed")
        if !on { recordingWatch.expectStop() }
        let clients: [(id: String, name: String, run: @Sendable () async throws -> Void)] = these.compactMap { r in
            if r.id == Self.atemRecorderID { return recordingAtem.map { a in (r.id, r.name, { try await a.record(on) }) } }
            return UUID(uuidString: r.id).flatMap { decks[$0] }.map { d in (r.id, r.name, { try await d.record(on) }) }
        }
        var problems: [String: String] = [:]
        await withTaskGroup(of: (String, String?).self) { group in
            for c in clients {
                group.addTask {
                    do { try await c.run(); return (c.id, nil) } catch { return (c.id, "\(c.name) " + (error.localizedDescription)) }
                }
            }
            for await (id, problem) in group { problems[id] = problem }
        }
        if !on { for id in problems.keys { recordingWatch.stopFailed(id) } }
        updateRecording()
        guard !problems.isEmpty else { return nil }
        return fail(these.compactMap { problems[$0.id] }.joined(separator: " "))
    }

    /// Goes live from the encoder or the ATEM, or ends the stream. What went wrong, in words, or nil.
    func setStreaming(_ on: Bool) async -> String? {
        guard !streamBusy else { return fail(Self.stillBusy) }
        recordingMessage = nil
        let encoder = encoder, atem = settings.recording.atemStreams ? recordingAtem : nil
        guard encoder != nil || atem != nil else { return fail("Going live isn't set up yet (Setup → Recording).") }
        if on, rehearsal {
            record("Rehearsal: Go live pressed")
            return fail("Rehearsal is on, so nothing went live.")
        }
        streamBusy = true
        defer { streamBusy = false }
        record(on ? "Go live pressed" : "End stream pressed")
        if !on { recordingWatch.expectStreamEnd() }
        do {
            if let encoder { try await encoder.stream(on) } else { try await atem?.stream(on) }
            updateRecording()
            return nil
        } catch {
            if !on { recordingWatch.streamEndFailed() }
            return fail("The \(stream?.device ?? "ATEM") " + error.localizedDescription)
        }
    }

    private func fail(_ text: String) -> String {
        recordingMessage = text
        return text
    }

    // MARK: - Asking first

    /// What to ask before doing something that can't be taken back.
    func recordingQuestion(stream: Bool, on: Bool) -> (text: String, ok: String)? {
        switch (stream, on) {
        case (true, true): return ("Go live on \(streamPlace)? People can see it straight away.", "Go live")
        case (true, false): return ("End the live stream? Everyone watching is cut off.", "End stream")
        case (false, false): return ("Stop recording?", "Stop recording")
        case (false, true): return nil
        }
    }

    /// A Stream Deck can't ask "are you sure?", so those buttons have to be pressed twice.
    func pressedTwice(_ what: String) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        let again = firstPress.map { $0.what == what && now - $0.at <= 5 } ?? false
        firstPress = again ? nil : (what, now)
        return again
    }

    // MARK: - Phones

    var companionRecording: CompanionState.Recording? {
        guard !recorders.isEmpty || stream != nil || !recordingWarnings.isEmpty else { return nil }
        return .init(canRecord: canStartRecording, recording: isRecording, canStream: stream?.canStream == true, live: isStreaming,
                     lines: recorders.map { "\($0.name): \(describe($0.report))" } + (stream.map { ["Live stream: \(describe($0))"] } ?? []),
                     warnings: recordingWarnings.map(\.text), message: recordingMessage)
    }

    // MARK: - Claude

    func useRecorderForClaude(_ a: ToolArgs) async throws -> ToolResult {
        let action = a.string("action") ?? ""
        let what: (stream: Bool, on: Bool)
        switch action {
        case "start_recording": what = (false, true)
        case "stop_recording": what = (false, false)
        case "go_live": what = (true, true)
        case "end_stream": what = (true, false)
        case "dismiss_warning":
            let old = recordingWarnings.filter(\.canDismiss)
            guard !old.isEmpty else { throw EditProblem("There's no warning to put away. The others go away once what they say is put right.") }
            old.forEach { dismiss($0) }
            return .text("Put away: " + old.map(\.text).joined(separator: " "))
        default: throw EditProblem("action must be start_recording, stop_recording, go_live, end_stream or dismiss_warning.")
        }
        if let ask = recordingQuestion(stream: what.stream, on: what.on), a.bool("confirmed") != true {
            throw EditProblem("Nothing was done. Ask the person first: “\(ask.text)” If they say yes, send confirmed.")
        }
        if let problem = what.stream ? await setStreaming(what.on) : await setRecording(what.on) { throw EditProblem(problem) }
        let lines = companionRecording?.lines.joined(separator: "; ") ?? ""
        return .text(["start_recording": "Recording.", "stop_recording": "Stopped recording.",
                      "go_live": "Going live.", "end_stream": "The live stream is ended."][action]! + " Now: \(lines).")
    }

    func changeRecordingForClaude(_ a: ToolArgs) throws -> ToolResult {
        var c = settings.recording
        let said = try ConnectorEdits.recording(&c, a)
        guard !said.isEmpty else { throw EditProblem("Say what to change.") }
        updateRecordingSettings(c)
        return .text("Recording: " + said.joined(separator: "; ") + ". Saved. get_spotter says whether each recorder answers.")
    }

    func recordingInfo() -> [String: Any] {
        let c = settings.recording
        return [
            "hyperdecks": c.hyperDecks.map { ["name": $0.name, "address": $0.host, "control_port": $0.port] as [String: Any] },
            "record_on_atem": c.atemRecords, "stream_from_atem": c.atemStreams,
            "web_presenter": c.encoderHost, "web_presenter_port": c.encoderPort, "warn_when_minutes_left": c.lowDiskMinutes,
            "recording_now": isRecording, "live_now": isStreaming,
            "recorders": recorders.map { r in
                ["name": r.name, "connected": r.report.connected, "recording": r.report.isRecording, "status": describe(r.report),
                 "minutes_left": r.report.secondsLeft.map { $0 / 60 } ?? NSNull()] as [String: Any]
            },
            "stream": stream.map { describe($0) } ?? "not set up",
            "warn_when_silent": c.warnsWhenSilent, "silent_seconds": c.silentSeconds,
            "atem_sound": soundStatus?.words ?? "not listening",
            "warnings": recordingWarnings.map(\.text),
            "last_problem": recordingMessage ?? NSNull(),
        ]
    }
}
