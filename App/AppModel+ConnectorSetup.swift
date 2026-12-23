import Foundation
import SpotterCore

/// The connector's tools for running a service and changing settings. Everything here is saved
/// at once, the same way as the buttons in the app.
extension AppModel {
    /// Tools that aren't about one camera. nil when `name` isn't one of them.
    func runServiceTool(_ name: String, _ raw: [String: Any]) async -> ToolResult? {
        let a = ToolArgs(raw)
        do {
            switch name {
            case "set_service_moment": return try setMomentForClaude(a)
            case "set_rehearsal": return try setRehearsalForClaude(a)
            case "use_switcher": return try await useSwitcherForClaude(a)
            case "run_cues": return try await runCuesForClaude(a)
            case "set_service_cues": return try setCuesForClaude(a)
            case "add_camera": return addCameraForClaude(a)
            case "find_devices": return await findDevicesForClaude(a)
            case "add_found_device": return try addFoundDeviceForClaude(a)
            case "change_switcher":
                var s = settings.switcher
                var said = try ConnectorEdits.switcher(&s, a)
                let pull = a.bool("pull_input_names") == true
                let remember = a.object("lyrics_repair")?.bool("remember_now") == true
                guard !said.isEmpty || pull || remember else { throw EditProblem("Say what to change.") }
                if s != settings.switcher { updateSwitcher(s) }
                if remember { said.append(try await rememberLyricsForClaude()) }
                if pull {
                    let n = discoverSwitcherInputs()
                    said.append(n == 0 ? "no new input names from the switcher (is it connected, with tally coming in?)" : "\(n) buttons added or renamed from the switcher's input names")
                }
                return .text("Switcher: " + said.joined(separator: "; ") + ". Saved.")
            case "change_service_settings": return try changeServiceSettingsForClaude(a)
            case "use_recorder": return try await useRecorderForClaude(a)
            case "change_recording": return try changeRecordingForClaude(a)
            case "change_voice": return try changeVoiceForClaude(a)
            case "try_call": return try tryCallForClaude(a)
            case "learn_the_room": return try await learnTheRoomForClaude(a)
            case "learn_mode": return try learnModeForClaude(a)
            case "get_learn_report": return try learnReportForClaude(a)
            case "list_shot_styles": return try stylesForClaude(a)
            case "save_shot_style": return try saveStyleForClaude(a)
            case "undo_learned_change": return try undoLearnedForClaude(a)
            case "use_suggested_job": return try useJobForClaude(a)
            default: return nil
            }
        } catch let p as EditProblem {
            return .error(p.text)
        } catch {
            return .error("Something went wrong: \(error.localizedDescription)")
        }
    }

    /// Tools about one camera that live here. nil when `name` isn't one of them.
    func runCameraSetupTool(_ name: String, _ cam: CameraConfig, _ raw: [String: Any]) async -> ToolResult? {
        let a = ToolArgs(raw)
        do {
            switch name {
            case "change_camera": return try await changeCameraForClaude(cam, a)
            case "remove_camera":
                removeCamera(cam.id)
                return .text("Removed \(cam.name), with its saved shots and moves.")
            case "follow_person": return try followPersonForClaude(cam, a)
            case "check_camera": return try await checkCameraForClaude(cam, a)
            default: return nil
            }
        } catch let p as EditProblem {
            return .error(p.text)
        } catch {
            return .error("Something went wrong: \(error.localizedDescription)")
        }
    }

    /// Real cameras live on the screen now.
    var liveRealCameras: [CameraConfig] {
        settings.cameras.filter { $0.kind == .network && snapshots[$0.id]?.onAir == true }
    }

    // MARK: Running the service

    private func setMomentForClaude(_ a: ToolArgs) throws -> ToolResult {
        guard let m = a.string("moment").flatMap(ServiceMode.init(rawValue:)) else {
            throw EditProblem("moment must be manual, worship, preaching, invitation, announcements or prayer.")
        }
        if !rehearsal {
            let changing = liveRealCameras.filter { c in
                snapshots[c.id]?.paused == false
                    && (job(mode: m, camera: c) != job(mode: mode, camera: c) || framing(mode: m, camera: c.id) != framing(mode: mode, camera: c.id))
            }
            if !changing.isEmpty {
                let names = changing.map(\.name).joined(separator: " and ")
                throw EditProblem("\(names) \(changing.count == 1 ? "is" : "are") live on the screen and would start doing something else, so Claude can't change the moment now. Change it when \(changing.count == 1 ? "that camera is" : "they are") off the screen, or press the moment's button in Spotter.")
            }
        }
        setMode(m)
        let jobs = settings.cameras.map { "\($0.name): \(describe(job(mode: m, camera: $0), on: $0).lowercased())" }
        return .text("The service moment is now \(m.title). " + (m == .manual ? "Spotter isn't moving any camera." : jobs.joined(separator: "; ") + "."))
    }

    private func setRehearsalForClaude(_ a: ToolArgs) throws -> ToolResult {
        guard let on = a.bool("on") else { throw EditProblem("on must be true or false.") }
        if !on, rehearsal, !liveRealCameras.isEmpty {
            throw EditProblem("\(liveRealCameras.map(\.name).joined(separator: " and ")) is live on the screen; ending rehearsal would start moving it. End rehearsal when no camera is live, or in Spotter.")
        }
        setRehearsal(on)
        return .text(on ? "Rehearsal is on: real cameras hold still and switcher buttons only go in the timeline."
                        : "Rehearsal is off: Spotter is running the cameras and the switcher for real.")
    }

    private func rememberLyricsForClaude() async throws -> String {
        for _ in 0..<30 where atemNow?.connected != true { try? await Task.sleep(for: .milliseconds(100)) }
        guard let look = lyricsLookNow(key: switcher.keyRepair.key) else {
            throw EditProblem("Spotter isn't connected to the ATEM, or it has no \(switcher.make.keyName(switcher.keyRepair.key).lowercased()), so there's nothing to remember yet. Any other changes were saved.")
        }
        var s = settings.switcher
        s.keyRepair.atemLook = look
        updateSwitcher(s)
        return "remembered how lyrics look now (\(describe(look)))"
            + (look.coversEverything ? "" : "; this kind of key has more settings than Spotter can put back")
    }

    private func switcherButton(_ v: String?) throws -> SwitcherButtonConfig {
        guard let v, !v.isEmpty else { throw EditProblem("Say which source (a camera or switcher button name).") }
        let buttons = switcherButtons
        if let b = buttons.first(where: { $0.name.caseInsensitiveCompare(v) == .orderedSame }) { return b }
        if let cam = findCameraForClaude(v) {
            guard let b = buttons.first(where: { $0.id == cam.id }) else {
                throw EditProblem("\(cam.name) has no switcher input yet (change_camera switcher_input).")
            }
            return b
        }
        if let b = buttons.first(where: { $0.source.caseInsensitiveCompare(v) == .orderedSame }) { return b }
        if settings.switcher.make.tallyNumber(v.uppercased()) != nil { return SwitcherButtonConfig(name: v.uppercased(), source: v.uppercased()) }
        throw EditProblem("There's no switcher button called “\(v)”. Buttons: \(buttons.map(\.name).joined(separator: ", ")).")
    }

    private func switcherReady() throws {
        guard rehearsal || (settings.switcher.enabled && !settings.switcher.host.isEmpty) else {
            throw EditProblem("The switcher isn't set up yet (change_switcher with on and address).")
        }
    }

    /// Waits a moment for the switcher to answer, then says how it went.
    private func switcherOutcome(_ done: String) async -> ToolResult {
        if rehearsal { return .text("Rehearsal is on, so this only went in the timeline: \(done.lowercased())") }
        for _ in 0..<40 {  // an ATEM finishes a change that's going on first
            try? await Task.sleep(nanoseconds: 150_000_000)
            if !isSendingSwitcherCommand && keyTask == nil { break }
        }
        if let problem = switcherMessage { return .error("The switcher didn't take it: \(problem)") }
        if isSendingSwitcherCommand || keyTask != nil {
            return .error("The switcher hasn't answered yet, so it may or may not have happened. Look at get_spotter before trying again.")
        }
        return .text(done)
    }

    private func useSwitcherForClaude(_ a: ToolArgs) async throws -> ToolResult {
        guard let action = a.string("action") else { throw EditProblem("Say what to do.") }
        switch action {
        case "show":
            try switcherReady()
            let b = try switcherButton(a.string("source"))
            if let warning = takeWarning(for: b.source), a.bool("even_if_warned") != true {
                throw EditProblem("Spotter warns: \(warning) Nothing was changed. If the person still wants it, send even_if_warned.")
            }
            take(b.source)
            return await switcherOutcome("\(b.name) is on the screen.")
        case "get_ready":
            try switcherReady()
            let b = try switcherButton(a.string("source"))
            guard !settings.switcher.make.runsCommand(b.source) else {
                throw EditProblem("“\(b.name)” runs a switcher command, so it can't go on preview. Use show.")
            }
            preview(b.source)
            return await switcherOutcome("\(b.name) is ready on preview.")
        case "show_next":
            try switcherReady()
            transitionNext()
            return await switcherOutcome("Took what was on preview to the screen.")
        case "fade_to_black":
            try switcherReady()
            fadeToBlack()
            return await switcherOutcome("Faded to black (do it again to come back).")
        case "key_on", "key_off":
            try switcherReady()
            let k = try keyNumber(a.string("key"))
            setKey(k.number, show: action == "key_on")
            return await switcherOutcome("\(k.name) \(action == "key_on" ? "is on" : "is off").")
        case "fix_lyrics":
            try switcherReady()
            guard fixLyricsTitle != nil else { throw EditProblem("Lyrics repair is off. Turn it on with change_switcher lyrics_repair {on: true}.") }
            fixLyrics()
            return await switcherOutcome(switcher.make == .atem
                ? "The \(switcher.repairedKeyName) key is set the way it was remembered, and the ATEM confirmed it."
                : "The \(switcher.repairedKeyName) key's settings were sent to the switcher again. Spotter can't read them back, so ask the person whether it looks right.")
        case "prepare_backup_shot":
            guard let ref = recoveryShot, let cam = camera(ref.cameraID) else {
                throw EditProblem("There's no backup shot for \(mode.title). Set one with change_service_settings backup_shot.")
            }
            prepareRecovery()
            guard recoveryPreparing else {
                throw EditProblem("Spotter can't get \(cam.name) ready now. It needs: not rehearsal, tally from the switcher, exactly one camera on the screen, and \(cam.name) off the screen, connected, with a picture and not being steered.")
            }
            return .text("Getting \(cam.name)'s backup shot ready. Use show_backup_shot once it's there.")
        case "show_backup_shot":
            guard recoveryReady else { throw EditProblem("The backup shot isn't ready yet (prepare_backup_shot first, then wait for the camera to get there).") }
            takeRecovery()
            return await switcherOutcome("The backup shot is on the screen.")
        case "arm_auto_switching":
            guard settings.switcher.autoSwitchModes.contains(mode) else {
                throw EditProblem("Automatic switching isn't allowed in \(mode.title). Allow it with change_switcher (auto_switch_worship / auto_switch_invitation).")
            }
            setAutoArmed(true)
            guard autoArmed else {
                throw EditProblem("Spotter can't arm it right now. It needs: not in rehearsal, nothing going wrong, tally coming from the switcher, and exactly one camera on the screen.")
            }
            return .text("Automatic switching is armed for \(mode.title.lowercased()).")
        case "disarm_auto_switching":
            setAutoArmed(false)
            return .text("Automatic switching is off; cameras change only when someone presses a button.")
        default:
            throw EditProblem("action must be show, get_ready, show_next, fade_to_black, key_on, key_off, fix_lyrics, arm_auto_switching or disarm_auto_switching.")
        }
    }

    private func keyNumber(_ v: String?) throws -> (number: Int, name: String) {
        guard let v, !v.isEmpty else { throw EditProblem("Say which key (its button name, or its number).") }
        let s = settings.switcher
        if let k = s.extraKeys.first(where: { $0.name.caseInsensitiveCompare(v) == .orderedSame }) { return (k.keyNumber, k.name) }
        if let n = Int(v), s.make.keys.contains(n) { return (n, s.make.keyName(n)) }
        if v.lowercased().contains("lower"), let n = s.lowerThirdKey { return (n, "Lower thirds") }
        throw EditProblem("There's no key called “\(v)”. Keys: " + (s.extraKeys.map(\.name) + (s.lowerThirdKey == nil ? [] : ["Lower thirds"])).joined(separator: ", ") + ", or 1-\(s.make.keys.upperBound).")
    }

    private func followPersonForClaude(_ cam: CameraConfig, _ a: ToolArgs) throws -> ToolResult {
        if let no = refusal(cam) { throw EditProblem(no) }
        guard case .follow = job(mode: mode, camera: cam), snapshots[cam.id]?.paused == false else {
            throw EditProblem("\(cam.name) isn't following anyone right now (\(describe(job(mode: mode, camera: cam), on: cam).lowercased())"
                              + (snapshots[cam.id]?.paused == true ? ", and Spotter is paused on it" : "")
                              + "). Give it a follow job for \(mode.title) (set_camera_job) and let Spotter drive it first.")
        }
        let who = a.string("person")?.lowercased() ?? ""
        if who == "anyone" || who.isEmpty {
            follow(cam.id, trackID: nil)
            return .text("\(cam.name) will pick someone on the stage again.")
        }
        let tracks = snapshots[cam.id]?.tracks ?? []
        guard let n = Int(who.replacingOccurrences(of: "person", with: "").trimmingCharacters(in: .whitespaces)),
              tracks.contains(where: { $0.id == n }) else {
            throw EditProblem("\(cam.name) doesn't see person \(who) now. " + peopleLine(cam.id))
        }
        follow(cam.id, trackID: n)
        return .text("\(cam.name) is following person \(n), even if they leave the stage.")
    }

    /// The people a camera sees, numbered for follow_person.
    func peopleLine(_ id: UUID) -> String {
        let snap = snapshots[id]
        let tracks = (snap?.tracks ?? []).sorted { $0.box.midX < $1.box.midX }
        guard !tracks.isEmpty else { return "It sees nobody right now." }
        let parts = tracks.map { t -> String in
            let side = t.box.midX < 0.36 ? "left" : t.box.midX > 0.64 ? "right" : "middle"
            let size = t.box.height > 0.5 ? "close" : t.box.height > 0.2 ? "mid-size" : "small (far away)"
            return "person \(t.id) (\(side), \(size)\(snap?.lockedTargetID == t.id ? ", being followed" : ""))"
        }
        return "It sees: " + parts.joined(separator: ", ") + "."
    }

    private func runCuesForClaude(_ a: ToolArgs) async throws -> ToolResult {
        switch a.string("action") {
        case "next", "skip":
            guard let cue = nextCue else { throw EditProblem("There are no cues left. Use start_over to go back to the first.") }
            advanceCue(skip: a.string("action") == "skip")
            if let problem = cueProblem { throw EditProblem(problem) }
            return .text("\(a.string("action") == "skip" ? "Skipped" : "Ran") “\(cue.title)”." + (nextCue.map { " Next: “\($0.title)”." } ?? " That was the last cue."))
        case "start_over":
            resetCues()
            return .text("Back to the first cue" + (nextCue.map { ": “\($0.title)”." } ?? " (the list is empty)."))
        case "follow_slides_on":
            setCueFollowing(true)
            guard cueFollowing else { throw EditProblem("Spotter can't follow ProPresenter yet: set its address first (change_service_settings propresenter_address).") }
            return .text("Cues now run by themselves as ProPresenter changes slides.")
        case "follow_slides_off":
            setCueFollowing(false)
            return .text("Cues no longer follow ProPresenter.")
        case "link_current_slide":
            guard let title = a.string("cue"),
                  let cue = settings.cues.first(where: { $0.title.caseInsensitiveCompare(title) == .orderedSame }) else {
                throw EditProblem("Say which cue (by its title). Cues: \(settings.cues.map(\.title).joined(separator: ", ")).")
            }
            guard let slide = activeSlide else { throw EditProblem("Spotter can't see a slide in ProPresenter right now.") }
            linkActiveSlide(to: cue.id)
            return .text("“\(cue.title)” now runs on \(slide.presentation) slide \(slide.index + 1).")
        default:
            throw EditProblem("action must be next, skip, start_over, follow_slides_on, follow_slides_off or link_current_slide.")
        }
    }

    private func setCuesForClaude(_ a: ToolArgs) throws -> ToolResult {
        guard let list = a.objects("cues") else { throw EditProblem("Send cues as a list (empty to clear).") }
        var cues: [ServiceCue] = []
        for item in list {
            guard let title = item.string("title"), !title.isEmpty else { throw EditProblem("Every cue needs a title.") }
            var cue = settings.cues.first { $0.title.caseInsensitiveCompare(title) == .orderedSame } ?? ServiceCue(title: title)
            cue.title = title
            cue.mode = nil; cue.shot = nil; cue.move = nil
            if let m = item.string("moment"), !m.isEmpty {
                guard let mode = ServiceMode(rawValue: m), mode != .manual else { throw EditProblem("“\(title)”: moment must be worship, preaching, invitation, announcements or prayer.") }
                cue.mode = mode
            }
            if item.has("shot") || item.has("move") {
                guard let cam = findCameraForClaude(item.raw["camera"]) else { throw EditProblem("“\(title)”: say which camera the shot or move is on.") }
                if let s = item.string("shot"), !s.isEmpty {
                    guard let shot = shot(named: s, on: cam) else { throw EditProblem("“\(title)”: " + noSuch("shot", s, cam.shots.map(\.name))) }
                    cue.shot = ShotReference(cameraID: cam.id, shotID: shot.id)
                }
                if let m = item.string("move"), !m.isEmpty {
                    guard let move = move(named: m, on: cam) else { throw EditProblem("“\(title)”: " + noSuch("move", m, cam.moves.map(\.name))) }
                    cue.move = MoveReference(cameraID: cam.id, moveID: move.id)
                }
            }
            cues.append(cue)
        }
        setCues(cues)
        return .text(cues.isEmpty ? "The cue list is empty." : "Saved \(cues.count) cues: " + cues.map { "“\($0.title)”" }.joined(separator: ", ") + ".")
    }

    // MARK: Cameras

    private func checkCameraForClaude(_ cam: CameraConfig, _ a: ToolArgs) async throws -> ToolResult {
        switch a.string("action") {
        case "find_video":
            guard cam.kind == .network, !cam.host.isEmpty else { throw EditProblem("Give \(cam.name) its address first (change_camera).") }
            findStream(for: cam.id)
            for _ in 0..<100 where findingStream.contains(cam.id) { try? await Task.sleep(nanoseconds: 300_000_000) }
            return .text("\(cam.name): " + (findResults[cam.id] ?? "Still looking; check get_spotter in a minute."))
        case "reconnect_video":
            reconnectVideo(cam.id)
            return .text("Reconnecting \(cam.name)'s video and control.")
        case "check_control":
            return .text("\(cam.name): " + (await checkControl(cam.id)))
        case "check_preview_tally":
            return .text("\(cam.name): " + (await rehearsePreview(cam.id)))
        default:
            throw EditProblem("action must be find_video, reconnect_video, check_control or check_preview_tally.")
        }
    }

    private func addCameraForClaude(_ a: ToolArgs) -> ToolResult {
        addCamera(practice: a.bool("practice") == true)
        guard var c = settings.cameras.last else { return .error("The camera wasn't added.") }
        if let name = a.string("name"), !name.isEmpty,
           !settings.cameras.dropLast().contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            c.name = name
            updateCamera(c, restart: false)
        }
        return .text("Added \(c.name) (camera \(settings.cameras.count))."
                     + (c.kind == .practice ? " It uses this Mac's camera." : " Give it its address with change_camera."))
    }

    private func changeCameraForClaude(_ cam: CameraConfig, _ a: ToolArgs) async throws -> ToolResult {
        guard var c = camera(cam.id) else { throw EditProblem("That camera is gone.") }
        let before = c
        var said = try ConnectorEdits.camera(&c, a, otherNames: settings.cameras.filter { $0.id != cam.id }.map(\.name))
        let pin = a.bool("pin_stage")
        if a.has("pin_stage"), pin == nil { throw EditProblem("pin_stage must be true or false.") }
        if pin == false, c.stageZone?.pinned != nil {
            c.stageZone?.pinned = nil
            said.append("stage no longer pinned to the room")
        }
        guard !said.isEmpty || pin == true else { throw EditProblem("Say what to change.") }
        if c != before {
            let restart = c.maxPanSpeed != before.maxPanSpeed || c.maxTiltSpeed != before.maxTiltSpeed
                || c.invertPan != before.invertPan || c.invertTilt != before.invertTilt
            updateCamera(c, restart: restart)
            if c.make != before.make, c.streamURL.isEmpty, !c.host.isEmpty {
                findStream(for: c.id, makeIsChosen: true)
                if c.make.sendsVideo { said.append("looking for its video now") }
            }
        }
        if pin == true {
            let draft = c.stageZone ?? StageZone()
            guard await pinStage(cam.id, draft: draft) else {
                throw EditProblem("Couldn't read where \(cam.name) is pointing, so the stage wasn't pinned. Check it's connected and try again."
                                  + (said.isEmpty ? "" : " (The other changes were saved: \(said.joined(separator: "; ")).)"))
            }
            said.append("stage pinned to the room from where it points now")
        }
        return .text("\(c.name): " + said.joined(separator: "; ") + ". Saved.")
    }

    // MARK: Other settings

    private func changeServiceSettingsForClaude(_ a: ToolArgs) throws -> ToolResult {
        // Work everything out first, so a mistake changes nothing.
        var said: [String] = []
        var hold: Int?
        if a.has("worship_hold_seconds") {
            guard let v = a.int("worship_hold_seconds"), (5...90).contains(v) else { throw EditProblem("worship_hold_seconds must be 5–90.") }
            hold = v; said.append("worship shots held \(v) s before Spotter suggests another")
        }
        var backup: (ShotReference?, ServiceMode)?
        if let b = a.object("backup_shot") {
            guard let m = b.string("moment").flatMap(ServiceMode.init(rawValue:)), m != .manual else {
                throw EditProblem("backup_shot needs a moment (worship, preaching, invitation, announcements or prayer).")
            }
            if b.isNone("shot") || !b.has("shot") {
                backup = (nil, m); said.append("no backup shot in \(m.title)")
            } else {
                guard let cam = findCameraForClaude(b.raw["camera"]) else { throw EditProblem("backup_shot needs the camera.") }
                guard let s = shot(named: b.string("shot"), on: cam) else { throw EditProblem(noSuch("shot", b.string("shot"), cam.shots.map(\.name))) }
                backup = (ShotReference(cameraID: cam.id, shotID: s.id), m); said.append("backup shot in \(m.title): \(cam.name) “\(s.name)”")
            }
        }
        let address = a.string("propresenter_address")
        if let address { said.append(address.isEmpty ? "no ProPresenter" : "ProPresenter at \(address)") }
        var cues = settings.cueSync
        said += try ConnectorEdits.cueSync(&cues, a, keys: settings.switcher.make.keys)
        var feed = settings.programFeed
        said += try ConnectorEdits.programFeed(&feed, a)
        var remote = settings.remoteControl
        said += try ConnectorEdits.remoteControl(&remote, a)
        var cap: Double?
        if a.has("monthly_claude_limit_dollars") {
            guard let v = a.number("monthly_claude_limit_dollars"), v >= 0, v <= 200 else { throw EditProblem("monthly_claude_limit_dollars must be 0–200.") }
            cap = v; said.append(String(format: "Claude limit $%.2f a month", v))
        }
        var clearDirector = false
        if a.has("learned_switching") {
            guard a.isNone("learned_switching") else { throw EditProblem("learned_switching can only be cleared with \"none\".") }
            clearDirector = true
            said.append("cleared learned auto-switching preferences")
        }
        guard !said.isEmpty else { throw EditProblem("Say what to change.") }

        if let hold { setWorshipHold(hold) }
        if let backup { setRecoveryShot(backup.0, for: backup.1) }
        if let address { setProPresenterAddress(address) }
        if cues != settings.cueSync { updateCueSync(cues) }
        if feed != settings.programFeed { updateProgramFeed(feed) }
        if remote != settings.remoteControl { updateRemoteControl(remote) }
        if let cap { setClaudeMonthlyCap(cap) }
        if clearDirector {
            var s = settings
            s.directorPreferences = nil
            applyLearnedSettings(s)
        }
        return .text(said.joined(separator: "; ") + ". Saved.")
    }

    private func learnTheRoomForClaude(_ a: ToolArgs) async throws -> ToolResult {
        switch a.string("action") {
        case "clear":
            clearRoomLearning()
            return .text("Forgot what Spotter learned about the room (saved shots stay).")
        case "start", "stop":
            return try learnModeForClaude(ToolArgs(["action": a.string("action")!]))
        case "find_places" where placeProposals.isEmpty && latestLearn != nil:
            return try stylesForClaude(ToolArgs([:]))
        case "find_places":
            findPlaces()
            return .text((roomStatus ?? "") + (placeProposals.isEmpty ? "" : " Places: " + placeProposals.map(placeLine).joined(separator: "; ") + ". Claude in Spotter may still be naming them; check get_spotter in a minute."))
        case "keep_all":
            let n = placeProposals.filter { $0.cameraID != nil }.count
            keepAllPlaces()
            return .text("Saved \(n) places as shots.")
        case "keep", "skip":
            guard let name = a.string("place"),
                  let p = placeProposals.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw EditProblem("Say which place by name. Places: " + placeProposals.map(\.name).joined(separator: ", ") + ".")
            }
            if a.string("action") == "keep" { keepPlace(p) } else { skipPlace(p.id) }
            return .text(a.string("action") == "keep" ? "Saved “\(p.name)” as a shot." : "Dropped “\(p.name)”.")
        case "survey_empty_room", "survey_warm_up":
            startSurvey(a.string("action") == "survey_empty_room" ? .emptyRoom : .warmUp)
            guard isSurveying else { throw EditProblem(surveyStatus ?? "The survey didn't start.") }
            return .text("The survey has started; Spotter is moving the cameras to map the room. stop_survey puts them back.")
        case "stop_survey":
            stopSurvey()
            return .text("Stopping the survey: the cameras are going back where they were.")
        default:
            throw EditProblem("action must be start, stop, find_places, keep_all, keep, skip, survey_empty_room, survey_warm_up or stop_survey.")
        }
    }

    func placeLine(_ p: PlaceProposal) -> String {
        let cam = p.cameraID.flatMap(camera)?.name ?? "a camera not on this Mac"
        return "“\(p.name.isEmpty ? "unnamed" : p.name)” on \(cam)"
    }
}
