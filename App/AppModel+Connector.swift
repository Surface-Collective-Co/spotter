import CoreVideo
import Foundation
import SpotterCore

private struct LookBox: @unchecked Sendable { let frame: CVPixelBuffer? }
private struct Problem: Error { let text: String }

/// The Claude connector's tools.
extension AppModel {
    func runTool(_ name: String, _ a: [String: Any]) async -> ToolResult {
        if name == "get_spotter" { return .json(overview()) }
        if let r = await runServiceTool(name, a) { return r }
        if let r = await runPictureToolForAll(name, a) { return r }
        guard let cam = findCameraForClaude(a["camera"]) else {
            return .error("There's no camera called “\(String(describing: a["camera"] ?? ""))”. Cameras: "
                          + settings.cameras.enumerated().map { "\($0.offset + 1). \($0.element.name)" }.joined(separator: ", "))
        }
        if !cam.turns, !["look_through_camera", "aim_camera", "get_camera_picture", "change_camera_picture", "focus_camera", "camera_looks", "match_cameras",
                        "change_camera", "remove_camera", "check_camera", "delete_shot", "delete_move"].contains(name) {
            return .error(Self.cantTurn(cam))
        }
        switch name {
        case "look_through_camera": return await look(cam)
        case "aim_camera": return await aim(cam, a)
        case "go_to_shot":
            if let no = refusal(cam) { return .error(no) }
            guard let shot = shot(named: a["shot"], on: cam) else { return .error(noSuch("shot", a["shot"], cam.shots.map(\.name))) }
            goToShot(cam.id, shot: shot)
            let at = await settle(cam.id, near: shot.position)
            return .text("\(cam.name) went to “\(shot.name)”\(at ? "" : " (it's still on its way)"). Spotter is paused on it.")
        case "save_shot": return await saveShotForClaude(cam, a)
        case "rename_shot":
            guard let shot = shot(named: a["shot"], on: cam) else { return .error(noSuch("shot", a["shot"], cam.shots.map(\.name))) }
            let newName = (a["new_name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let placeText = a["place"] as? String
            let place = placeText.flatMap(PlaceKind.init(rawValue:))
            guard !newName.isEmpty || placeText != nil else { return .error("Give the new name or the place.") }
            if placeText != nil, place == nil, placeText != "none" {
                return .error("place must be one of: " + PlaceKind.allCases.map(\.rawValue).joined(separator: ", ") + ", or none.")
            }
            var said: [String] = []
            if placeText != nil {
                setShotPlace(cam.id, shot: shot, to: place)
                said.append(place.map { "it shows \($0.title.lowercased())" } ?? "no place set")
            }
            if !newName.isEmpty, let fresh = camera(cam.id)?.shots.first(where: { $0.id == shot.id }) {
                renameShot(cam.id, shot: fresh, to: newName)
                said.insert("renamed to “\(newName)”", at: 0)
            }
            return .text("“\(shot.name)” on \(cam.name): " + said.joined(separator: ", ") + ".")
        case "delete_shot":
            guard let shot = shot(named: a["shot"], on: cam) else { return .error(noSuch("shot", a["shot"], cam.shots.map(\.name))) }
            deleteShot(cam.id, shot: shot)
            return .text("Deleted “\(shot.name)” from \(cam.name).")
        case "save_move": return await saveMoveForClaude(cam, a)
        case "delete_move":
            guard let move = move(named: a["move"], on: cam) else { return .error(noSuch("move", a["move"], cam.moves.map(\.name))) }
            deleteMove(cam.id, move: move)
            return .text("Deleted the move “\(move.name)” from \(cam.name).")
        case "try_move":
            if let no = refusal(cam) { return .error(no) }
            guard let move = move(named: a["move"], on: cam) else { return .error(noSuch("move", a["move"], cam.moves.map(\.name))) }
            playMove(cam.id, move: move)
            return .text("Playing “\(move.name)” on \(cam.name) (\(Int(move.seconds)) seconds). Look through the camera to see it; stop_camera stops it.")
        case "set_camera_job": return setJobForClaude(cam, a)
        case "get_camera_picture", "change_camera_picture", "focus_camera", "camera_looks", "match_cameras":
            return await runPictureTool(name, cam, ToolArgs(a))
        case "change_camera", "remove_camera", "follow_person", "check_camera":
            return await runCameraSetupTool(name, cam, a) ?? .error("Unknown tool")
        case "let_spotter_drive":
            if let no = refusal(cam) { return .error(no) }
            setPaused(cam.id, false)
            return .text("Spotter is driving \(cam.name) again: \(describe(job(mode: mode, camera: cam), on: cam)) (\(mode.title)).")
        case "stop_camera":
            stopCamera(cam.id)
            return .text("\(cam.name) stopped, and Spotter is paused on it.")
        default:
            return .error("Unknown tool")
        }
    }

    private static func cantTurn(_ cam: CameraConfig) -> String {
        "\(cam.name) has no motors: a person points it. Spotter can change its color, brightness and focus, and its zoom (aim_camera with only zoom_percent) if the lens has a motor."
    }

    // MARK: Safety

    func refusal(_ cam: CameraConfig) -> String? {
        let snap = snapshots[cam.id]
        let live = settings.cameras.filter { $0.kind == .network && snapshots[$0.id]?.onAir == true }.map(\.name)
        return MoveSafety.refusal(.init(
            cameraName: cam.name, isPractice: cam.kind == .practice, cameraIsLive: snap?.onAir ?? false,
            liveCameras: live, rehearsal: rehearsal, joystickActive: snap?.manualControl ?? false,
            phoneSteering: nudgeWatch.steering.contains(cam.id),
            controlProblem: snap == nil ? "it isn't connected" : snap?.controlProblem,
            switcherLost: switcherLost))
    }

    // MARK: Looking and aiming

    private func look(_ cam: CameraConfig) async -> ToolResult {
        let box = LookBox(frame: snapshots[cam.id]?.frame)
        let pictures = lookPictures
        let data = await Task.detached(priority: .userInitiated) { pictures.jpeg(for: cam.id, frame: box.frame) }.value
        let position = await freshPosition(cam.id)
        var caption = "\(cam.name)"
        if let p = position {
            let d = CameraUnits.describe(p)
            caption += ": pan \(d["pan_degrees"]!)°, tilt \(d["tilt_degrees"]!)°, zoom \(d["zoom_percent"]!)%"
        }
        if snapshots[cam.id]?.onAir == true { caption += ". It is LIVE on the screen." }
        caption += ". " + peopleLine(cam.id)
        guard let data else { return .error("\(cam.name) has no picture right now (\(snapshots[cam.id]?.videoStatus ?? "not connected")).") }
        return .image(data, caption: caption)
    }

    private func aim(_ cam: CameraConfig, _ a: [String: Any]) async -> ToolResult {
        if let no = refusal(cam) { return .error(no) }
        let pan = (a["pan_by_degrees"] as? NSNumber)?.doubleValue
        let tilt = (a["tilt_by_degrees"] as? NSNumber)?.doubleValue
        let zoom = (a["zoom_percent"] as? NSNumber)?.doubleValue
        if !cam.turns, pan != nil || tilt != nil { return .error(Self.cantTurn(cam)) }
        guard pan != nil || tilt != nil || zoom != nil else { return .error("Say how to turn (pan_by_degrees, tilt_by_degrees) or zoom (zoom_percent).") }
        guard let now = await stillPosition(cam.id) else { return .error("\(cam.name) isn't answering, so Spotter can't aim it.") }
        if !cam.turns {
            let target = CameraUnits.aim(from: now, panBy: nil, tiltBy: nil, zoomTo: zoom)
            goToFraming(cam.id, target)
            guard await settle(cam.id, near: target) else { return .error("\(cam.name)'s zoom didn't get there. Its lens may have no zoom motor.") }
            return .text("\(cam.name) is zoomed to \(CameraUnits.describe(target)["zoom_percent"]!)%.")
        }
        let target = CameraUnits.aim(from: now, panBy: pan, tiltBy: tilt, zoomTo: zoom)
        goToFraming(cam.id, target)
        let arrived = await settle(cam.id, near: target)
        let d = CameraUnits.describe(await freshPosition(cam.id) ?? target)
        return .text("\(cam.name) is \(arrived ? "now" : "still moving, heading") at pan \(d["pan_degrees"]!)°, tilt \(d["tilt_degrees"]!)°, zoom \(d["zoom_percent"]!)%. Spotter is paused on it. Look through the camera to check the picture.")
    }

    /// Stops the camera if Spotter was moving it, then reads where it came to rest, so turns are
    /// measured from where it really is.
    private func stillPosition(_ id: UUID) async -> PTZPosition? {
        if snapshots[id]?.paused == false || playingMoves[id] != nil { stopCamera(id) }
        var last = await freshPosition(id)
        for _ in 0..<10 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            let p = await freshPosition(id)
            if let p, let l = last, p.isNear(l) { return p }
            last = p
        }
        return last
    }

    /// Waits (up to about 8 seconds) for the camera to reach a framing.
    private func settle(_ id: UUID, near target: PTZPosition) async -> Bool {
        for _ in 0..<27 {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if let p = await freshPosition(id), p.isNear(target) { return true }
        }
        return false
    }

    // MARK: Shots and moves

    private func saveShotForClaude(_ cam: CameraConfig, _ a: [String: Any]) async -> ToolResult {
        let name = (a["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .error("Give the shot a name.") }
        guard let p = await freshPosition(cam.id), var c = camera(cam.id) else {
            return .error("\(cam.name) isn't answering, so Spotter can't tell where it points.")
        }
        let existing = c.shots.firstIndex { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        let place = (a["place"] as? String).flatMap(PlaceKind.init(rawValue:))
        if let i = existing {
            c.shots[i].position = p
            if let place { c.shots[i].place = place }
        } else {
            c.shots.append(SavedShot(name: name, position: p, place: place))
        }
        updateCamera(c, restart: false)
        return .text("\(existing == nil ? "Saved" : "Updated") the shot “\(name)” on \(cam.name).")
    }

    private func saveMoveForClaude(_ cam: CameraConfig, _ a: [String: Any]) async -> ToolResult {
        let name = (a["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .error("Give the move a name.") }
        let existing = move(named: name, on: cam)
        func framing(_ key: String) async throws -> PTZPosition? {
            guard let v = a[key] as? String, !v.isEmpty else { return nil }
            if v.lowercased() == "current" {
                guard let p = await freshPosition(cam.id) else { throw Problem(text: "\(cam.name) isn't answering.") }
                return p
            }
            guard let s = shot(named: v, on: cam) else { throw Problem(text: noSuch("shot", v, cam.shots.map(\.name))) }
            return s.position
        }
        let start: PTZPosition?, end: PTZPosition?
        do {
            start = try await framing("start_shot")
            end = try await framing("end_shot")
        } catch {
            return .error((error as? Problem)?.text ?? "Something went wrong.")
        }
        var m: SavedMove
        if let existing {
            m = existing
            if let start { m.start = start }
            if let end { m.end = end }
        } else {
            guard let start, let end else { return .error("A new move needs start_shot and end_shot (saved shot names, or \"current\").") }
            m = SavedMove(name: name, start: start, end: end)
        }
        if let ending = a["ending"] as? String {
            switch ending {
            case "hold": m.ending = .hold
            case "back_and_forth": m.ending = .backAndForth
            case "start_over": m.ending = .startOver
            default: return .error("ending must be hold, back_and_forth or start_over.")
            }
        }
        let range = moveDurationRange(cam.id, move: m)
        // Whole seconds inside what the camera can do.
        let lo = range.lowerBound.rounded(.up), hi = max(lo, range.upperBound.rounded(.down))
        var note = ""
        if let s = (a["seconds"] as? NSNumber)?.doubleValue {
            m.seconds = min(hi, max(lo, s.rounded()))
            if m.seconds != s.rounded() { note = " (\(cam.name) can do this move in \(Int(lo))–\(Int(hi)) seconds)" }
        } else {
            m.seconds = min(hi, max(lo, m.seconds))
        }
        if existing == nil {
            guard var c = camera(cam.id) else { return .error("That camera is gone.") }
            c.moves.append(m)
            updateCamera(c, restart: false)
        } else {
            updateMove(cam.id, m)
        }
        return .text("\(existing == nil ? "Saved" : "Updated") the move “\(m.name)” on \(cam.name): \(Int(m.seconds.rounded())) seconds, then \(m.ending.title.lowercased())\(note). Use try_move to see it.")
    }

    // MARK: Jobs

    private func setJobForClaude(_ cam: CameraConfig, _ a: [String: Any]) -> ToolResult {
        guard let m = (a["mode"] as? String).flatMap(ServiceMode.init(rawValue:)), m != .manual else {
            return .error("mode must be worship, preaching, announcements or prayer.")
        }
        var f = framing(mode: m, camera: cam.id)
        let framingSaid: [String]
        do { framingSaid = try ConnectorEdits.followFraming(&f, ToolArgs(a)) } catch { return .error((error as? EditProblem)?.text ?? "") }
        let j: CameraJob
        switch a["job"] as? String {
        case nil:
            guard !framingSaid.isEmpty else { return .error("Say the job, or the headroom / placement to change.") }
            j = job(mode: m, camera: cam)
        case "follow":
            j = .follow((a["size"] as? String).flatMap(ShotSize.init(rawValue:)) ?? .medium)
        case "hold_shot":
            guard let s = shot(named: a["shot"], on: cam) else { return .error(noSuch("shot", a["shot"], cam.shots.map(\.name))) }
            j = .holdShot(s.id)
        case "rotate":
            let names = a["shots"] as? [String] ?? []
            var ids: [UUID] = []
            for n in names {
                guard let s = shot(named: n, on: cam) else { return .error(noSuch("shot", n, cam.shots.map(\.name))) }
                ids.append(s.id)
            }
            guard ids.count >= 2 else { return .error("Rotate needs at least two saved shots.") }
            let secs = (a["seconds"] as? NSNumber)?.doubleValue ?? 15
            j = .rotate(ids, seconds: min(120, max(5, secs)))
        case "play_move":
            guard let mv = move(named: a["move"], on: cam) else { return .error(noSuch("move", a["move"], cam.moves.map(\.name))) }
            j = .move(mv.id, start: (a["start"] as? String) == "right_away" ? .rightAway : .whenLive)
        case "stay_still":
            j = .stayPut
        default:
            return .error("job must be follow, hold_shot, rotate, play_move or stay_still.")
        }
        let changes = j != job(mode: m, camera: cam) || f != framing(mode: m, camera: cam.id)
        if changes, m == mode, snapshots[cam.id]?.paused == false, let no = refusal(cam) {
            return .error("That would change what \(cam.name) is doing right now. " + no)
        }
        if f != framing(mode: m, camera: cam.id) { setFraming(f, mode: m, camera: cam.id) }
        if a["job"] != nil { setJob(j, mode: m, camera: cam.id) }
        var text = "In \(m.title), \(cam.name) will \(describe(j, on: cam).lowercased())"
        if case .follow = j { text += ", \(f.headroom.label.lowercased()), \(f.placement.label.lowercased())" }
        else if !framingSaid.isEmpty { text += ". (The framing is saved for when it follows someone in \(m.title).)" }
        return .text(text + ".")
    }

    // MARK: Overview

    private func overview() -> [String: Any] {
        let liveNames = settings.cameras.filter { $0.kind == .network && snapshots[$0.id]?.onAir == true }.map(\.name)
        let cams: [[String: Any]] = settings.cameras.enumerated().map { i, c in
            let snap = snapshots[c.id]
            var out: [String: Any] = [
                "number": i + 1, "name": c.name, "kind": c.kind == .practice ? "practice camera on this Mac" : c.turns ? "PTZ camera" : "camera a person points (no motors)",
                "live_on_screen": snap?.onAir ?? false, "spotter_paused": snap?.paused ?? false,
                "status": snap?.controlProblem.map { "Camera control: \($0)" } ?? snap?.status.text ?? "not connected",
                "has_picture": snap?.frame != nil,
                "claude_may_move_it": refusal(c) == nil,
                "shots": c.shots.map { shot in
                    var info: [String: Any] = ["name": shot.name]
                    if let place = shot.place { info["shows"] = place.title }
                    return info.merging(CameraUnits.describe(shot.position)) { a, _ in a }
                },
                "moves": c.moves.map { m in
                    ["name": m.name, "seconds": Int(m.seconds.rounded()), "ending": m.ending.rawValue,
                     "from": c.shots.first { $0.position.isNear(m.start) }?.name ?? "a custom framing",
                     "to": c.shots.first { $0.position.isNear(m.end) }?.name ?? "a custom framing"] as [String: Any]
                },
                "jobs": Dictionary(uniqueKeysWithValues: ServiceMode.serviceModes.filter { $0 != .manual }.map {
                    ($0.rawValue, describe(job(mode: $0, camera: c), on: c))
                }),
            ]
            out["follow_framing"] = Dictionary(uniqueKeysWithValues: ServiceMode.serviceModes.filter { $0 != .manual }.map { m in
                let f = framing(mode: m, camera: c.id)
                return (m.rawValue, ["headroom": f.headroom.rawValue, "placement": placementName(f.placement)])
            })
            out["settings"] = cameraSettings(c)
            if !c.turns { out["a_person_points_it"] = true }
            out["looks"] = c.looks.map(\.name)
            out["focus"] = focusByHand.contains(c.id) ? "by hand (it can go soft when people move)" : "automatic"
            if isOnFactoryPassword(c.id) {
                out["on_factory_password"] = "Connected with the factory password, still unchanged. Anyone on the network can reach it until the church changes it."
            }
            if c.turns, let p = snap?.recentPosition ?? snap?.position { out["pointing"] = CameraUnits.describe(p) }
            if let no = refusal(c) { out["why_claude_cant_move_it"] = no }
            return out
        }
        return [
            "service_moment": mode.title,
            "rehearsal": rehearsal,
            "cameras_live_on_screen": liveNames,
            "switcher_buttons": switcherButtons.map { ["name": $0.name, "source": $0.source, "live": isOnProgram($0.source)] as [String: Any] },
            "key_buttons": settings.switcher.extraKeys.map { ["name": $0.name, "key": $0.keyNumber, "on": activeKeys.contains($0.keyNumber)] as [String: Any] },
            "automatic_switching_armed": autoArmed,
            "switcher_settings": switcherSettings(),
            "recording": recordingInfo(),
            "director_voice": voiceInfo(),
            "cue_list": settings.cues.map(cueInfo),
            "next_cue": nextCue?.title ?? NSNull(),
            "cues_follow_propresenter": cueFollowing,
            "service_settings": serviceSettings(),
            "room": [
                "learning": isLearningRoom, "surveying": isSurveying,
                "status": [roomStatus, surveyStatus].compactMap { $0 }.joined(separator: " "),
                "suggested_places": placeProposals.map(placeLine),
            ] as [String: Any],
            "learn_mode": [
                "watching_a_service": isLearningService, "quiet_learning": settings.learn.quietLearning,
                "adopts_changes": settings.learn.adoptChanges, "status": learnLine,
                "sessions": learnSessions.map { s in
                    ["date": learnDate(s), "kind": s.info.kind.rawValue,
                     "headline": s.outcome?.report.headline ?? (learnAnalysing.contains(s.folder) ? "being read" : "not read yet")]
                },
            ] as [String: Any],
            "not_through_claude": ConnectorCoverage.notThroughClaude,
            "found_on_network": [
                "scanning": scanningNetwork,
                "note": lastScanNote ?? "No look around the network yet.",
                "scans_on_start": settings.discovery.scanOnLaunch,
                "devices": discoveredDevices.map { d in
                    ["kind": d.kind.rawValue, "address": d.host,
                     "detail": d.detail, "already_added": alreadyAdded(d)] as [String: Any]
                },
            ] as [String: Any],
            "cameras": cams,
            "rule": "Claude may move a real camera only when no camera is live on the screen, rehearsal is off, and nobody is steering it.",
        ]
    }

    private func placementName(_ p: Placement) -> String {
        switch p { case .automatic: "automatic"; case .centre: "centre"; case .leftThird: "left_third"; case .rightThird: "right_third" }
    }

    private func cameraSettings(_ c: CameraConfig) -> [String: Any] {
        var out: [String: Any] = [
            "fastest_pan_speed": c.maxPanSpeed, "fastest_tilt_speed": c.maxTiltSpeed,
            "turn_pan_the_other_way": c.invertPan, "turn_tilt_the_other_way": c.invertTilt,
            "fine_tune_headroom": Int((c.framingVerticalOffset * 100).rounded()),
            "fine_tune_tightness": Int((c.framingSizeOffset * 100).rounded()),
            "switcher_input": c.switcherInput ?? 0,
            "shot_when_stage_empty": c.shots.first { $0.id == c.idleShotID }?.name ?? "none",
            "room_measured": c.lens != nil,
        ]
        if c.kind == .network {
            out["address"] = c.host
            out["camera_make"] = ConnectorEdits.makeName(c.make)
            out["control_port"] = c.viscaPort
            if c.make != .canon && c.make != .blackmagic { out["control_style"] = c.framing == .raw ? "bare" : "normal" }
            out["video_address"] = c.streamURL.isEmpty ? "found automatically" : c.streamURL
            out["video_username"] = c.username
        }
        if let z = c.stageZone {
            out["stage_area"] = ["left": Int((z.minX * 100).rounded()), "right": Int((z.maxX * 100).rounded()),
                                 "top": Int((z.minY * 100).rounded()), "front_edge": Int((z.maxY * 100).rounded()),
                                 "pinned_to_room": z.pinned != nil] as [String: Any]
        } else {
            out["stage_area"] = "none (anyone in the picture can be followed)"
        }
        if let b = c.operatingBounds {
            out["operating_bounds"] = [
                "pan_degrees": [Int((Double(b.panMin) / Visca.unitsPerDegree).rounded()), Int((Double(b.panMax) / Visca.unitsPerDegree).rounded())],
                "tilt_degrees": [Int((Double(b.tiltMin) / Visca.unitsPerDegree).rounded()), Int((Double(b.tiltMax) / Visca.unitsPerDegree).rounded())],
                "zoom_percent": [Int((Double(b.zoomMin) / Double(Visca.zoomMax) * 100).rounded()), Int((Double(b.zoomMax) / Double(Visca.zoomMax) * 100).rounded())],
            ] as [String: Any]
        }
        if let m = c.learnedMotion {
            out["learned_motion"] = [
                "on_air_max_speed": m.onAirMaxSpeed,
                "off_air_max_speed": m.relaxedMaxSpeed,
                "glide_speed": m.glideSpeed,
                "speed_zones": m.speedZones.count,
                "has_action_spot": m.actionPan != nil,
            ] as [String: Any]
        }
        return out
    }

    private func switcherSettings() -> [String: Any] {
        let s = settings.switcher
        var repair: [String: Any] = ["on": s.keyRepair.enabled, "key": s.keyRepair.key]
        var out: [String: Any] = [:]
        switch s.make {
        case .ross:
            out["tally_port"] = s.tallyPort
            repair["blend"] = s.keyRepair.blend.rawValue
            repair["lyrics_input"] = s.keyRepair.input ?? 0
            repair["recording_bank"] = s.keyRepair.controlBank
            repair["recording_number"] = s.keyRepair.controlNumber ?? 0
        case .atem:
            repair["remembered_look"] = s.keyRepair.atemLook.map(describe) ?? "nothing yet (use remember_now once lyrics look right)"
            repair["look_now"] = lyricsLookNow(key: s.keyRepair.key).map(describe) ?? "not known"
            repair["warning"] = lyricsWarning ?? NSNull()
            out["connected"] = atem?.connected ?? false
            out["model"] = atem?.model ?? ""
            out["keys_it_has"] = (atem?.keys ?? []).map { ["key": $0, "name": s.make.keyName($0)] as [String: Any] }
            out["sources_for_buttons"] = (atem?.choices ?? []).map { ["source": $0.source, "name": $0.name] }
        }
        out.merge(["switcher_make": s.make.rawValue, "on": s.enabled, "address": s.host, "control_port": s.port,
                "program_me": s.me, "smooth_mix": s.smoothTakes, "mix_seconds": Double(s.transitionFrames) / 30,
                "slower_mix_in_worship_and_prayer": s.modeBasedTransitions,
                "auto_switch_worship": s.autoSwitchWorship, "auto_switch_invitation": s.autoSwitchInvitation,
                "hold_cameras_while_input_live": s.holdCamerasOnInput ?? 0, "lower_third_key": s.lowerThirdKey ?? 0,
                "extra_buttons": s.extraSources.map { ["name": $0.name, "source": $0.source] },
                "key_buttons": s.extraKeys.map { ["name": $0.name, "key": $0.keyNumber] as [String: Any] },
                "lyrics_repair": repair,
                "problem": switcherTrouble ?? NSNull()]) { $1 }
        return out
    }

    private func serviceSettings() -> [String: Any] {
        let c = settings.cueSync
        let backups: [String: String] = Dictionary(uniqueKeysWithValues: ServiceMode.serviceModes.filter { $0 != .manual }.map { m in
            guard let r = settings.recoveryShots[m.rawValue], let cam = camera(r.cameraID),
                  let shot = cam.shots.first(where: { $0.id == r.shotID }) else { return (m.rawValue, "none") }
            return (m.rawValue, "\(cam.name): \(shot.name)")
        })
        return [
            "worship_hold_seconds": settings.worshipHoldSeconds,
            "backup_shots": backups,
            "propresenter_address": proPresenterAddress,
            "change_moment_from_slides": c.enabled,
            "moment_keywords": ["worship": c.worshipKeywords, "preaching": c.preachingKeywords,
                                "announcements": c.announcementsKeywords, "prayer": c.prayerKeywords,
                                "invitation": c.invitationKeywords],
            "worship_lyrics_key": c.worshipKeyer ?? 0,
            "program_feed": ["on": settings.programFeed.enabled, "input": settings.programFeed.input,
                             "format": settings.programFeed.format] as [String: Any],
            "monthly_claude_limit_dollars": settings.ai.monthlyCapDollars,
            "claude_spent_this_month_dollars": (settings.ai.spent() * 100).rounded() / 100,
            "remote_control_on": settings.remoteControl.enabled,
            "remote_control_port": settings.remoteControl.port,
            "learned_switching": settings.directorPreferences.map {
                ["cameras_weighted": $0.cameraWeights.count, "transitions": $0.transitionWeights.count, "mode_holds": $0.modeHoldSeconds] as [String: Any]
            } ?? "none",
        ]
    }

    private func cueInfo(_ cue: ServiceCue) -> [String: Any] {
        var out: [String: Any] = ["title": cue.title]
        if let m = cue.mode { out["moment"] = m.rawValue }
        if let r = cue.shot, let cam = camera(r.cameraID) {
            out["camera"] = cam.name
            out["shot"] = cam.shots.first { $0.id == r.shotID }?.name ?? "a deleted shot"
        }
        if let r = cue.move, let cam = camera(r.cameraID) {
            out["camera"] = cam.name
            out["move"] = cam.moves.first { $0.id == r.moveID }?.name ?? "a deleted move"
        }
        if let slide = cue.slide { out["runs_on_slide"] = "\(cue.presentation) slide \(slide + 1)" }
        return out
    }

    func describe(_ j: CameraJob, on c: CameraConfig) -> String {
        func shotName(_ id: UUID?) -> String { c.shots.first { $0.id == id }?.name ?? "wherever it is" }
        switch j {
        case .follow(let size): return "Follow a person (\(size.label))"
        case .holdShot(let id): return "Hold the shot “\(shotName(id))”"
        case .rotate(let ids, let s): return "Rotate through \(ids.map { "“\(shotName($0))”" }.joined(separator: ", ")) every \(Int(s)) s"
        case .move(let id, let start):
            let name = c.moves.first { $0.id == id }?.name ?? "no move chosen"
            return "Play the move “\(name)” \(start == .whenLive ? "when it goes live" : "right away")"
        case .stayPut: return "Stay still"
        }
    }

    // MARK: Finding things by name

    func findCameraForClaude(_ v: Any?) -> CameraConfig? {
        if let n = (v as? NSNumber)?.intValue ?? (v as? String).flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }),
           n >= 1, n <= settings.cameras.count {
            return settings.cameras[n - 1]
        }
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return settings.cameras.first { $0.name.caseInsensitiveCompare(s) == .orderedSame || $0.id.uuidString == s }
    }

    func shot(named v: Any?, on c: CameraConfig) -> SavedShot? {
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return camera(c.id)?.shots.first { $0.name.caseInsensitiveCompare(s) == .orderedSame }
    }

    func move(named v: Any?, on c: CameraConfig) -> SavedMove? {
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return camera(c.id)?.moves.first { $0.name.caseInsensitiveCompare(s) == .orderedSame }
    }

    func noSuch(_ what: String, _ v: Any?, _ names: [String]) -> String {
        "There's no \(what) called “\((v as? String) ?? "")”." + (names.isEmpty ? " This camera has none yet." : " It has: \(names.joined(separator: ", ")).")
    }
}
