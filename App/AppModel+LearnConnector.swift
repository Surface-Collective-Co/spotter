import Foundation
import SpotterCore

/// The connector's learn mode tools.
extension AppModel {
    /// How Claude names a session: its start, like "2026-12-20 09:15".
    func learnDate(_ s: LearnSessionSummary) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: s.info.started)
    }

    private func learnSession(_ a: ToolArgs) throws -> (LearnSessionSummary, LearnOutcome) {
        let want = a.string("session") ?? "latest"
        let pick = want.isEmpty || want == "latest" ? latestLearn : learnSessions.first { learnDate($0).hasPrefix(want) && $0.outcome != nil }
        guard let s = pick, let o = s.outcome else {
            throw EditProblem(learnSessions.isEmpty ? "There are no learn sessions yet. Start one with learn_mode start before a service."
                              : "No finished session matches “\(want)”. Sessions: " + learnSessions.map(learnDate).joined(separator: ", "))
        }
        return (s, o)
    }

    func learnModeForClaude(_ a: ToolArgs) throws -> ToolResult {
        switch a.string("action") {
        case "start":
            setLearnMode(true)
            return .text("Learn mode is on: Spotter keeps its hands off every camera and the switcher and watches the operators. Stop it after the service (learn_mode stop) and it writes the report.")
        case "stop":
            guard isLearningService else { return .text("Learn mode wasn't on. " + learnLine) }
            setLearnMode(false)
            return .text("Learn mode is off; Spotter is reading the pictures and writing the report (a minute or two). Then use get_learn_report. Spotter is running the cameras again.")
        case "quiet_on": setQuietLearning(true); return .text("Spotter will also learn quietly whenever a camera is run by hand.")
        case "quiet_off": setQuietLearning(false); return .text("Quiet learning is off.")
        case "adopt_on": setAdoptLearned(true); return .text("Spotter will adapt framing, timing, stage bounds, default home shots, movement speeds, and auto-switching by itself from what it learns (each change can be undone).")
        case "adopt_off": setAdoptLearned(false); return .text("Spotter will only report what it learns, without changing settings.")
        case "clear_memory": clearLearnedMemory(); return .text("Forgot cumulative learned bounds, movement speeds, and auto-switching preferences.")
        case "status": return .text(learnLine)
        default: throw EditProblem("action must be start, stop, quiet_on, quiet_off, adopt_on, adopt_off, clear_memory or status.")
        }
    }

    func learnReportForClaude(_ a: ToolArgs) throws -> ToolResult {
        let (s, o) = try learnSession(a)
        var text = "Session \(learnDate(s)) (\(s.info.kind == .service ? "a whole service" : "quiet learning")).\n\n"
        text += a.string("version") == "coaching" ? o.report.coaching : o.report.direct
        if !o.changes.isEmpty {
            text += "\n\nChanges (for undo_learned_change):\n" + o.changes.enumerated().map { i, c in
                "\(i + 1). \(describeLearned(c, in: o))\(c.undone ? " (undone)" : "")"
            }.joined(separator: "\n")
        }
        if !o.result.jobs.isEmpty {
            text += "\n\nSuggested jobs (for use_suggested_job):\n" + o.result.jobs.enumerated().map { i, j in
                "\(i + 1). \(o.result.cameraName(j.camera)) in \(j.mode.title.lowercased()): "
                    + (j.kind == .follow ? "follow (\(j.size?.shortName.lowercased() ?? "medium"))"
                       : "hold “\(o.result.styles.first { $0.id == j.styleID }.map(o.name(of:)) ?? "its main shot")”")
            }.joined(separator: "\n")
        }
        return .text(text)
    }

    func stylesForClaude(_ a: ToolArgs) throws -> ToolResult {
        let (s, o) = try learnSession(a)
        var cams = o.result.info.cameras
        if a.has("camera") {
            guard let c = findCameraForClaude(a.raw["camera"]) else { throw EditProblem("There's no such camera.") }
            cams = cams.filter { $0.key == c.id.uuidString }
        }
        let out: [[String: Any]] = cams.map { cam in
            var entry: [String: Any] = [
                "camera": cam.name,
                "shot_styles": o.result.styles.filter { $0.camera == cam.key }.map { st in
                    ["id": st.id, "name": o.name(of: st), "framing": st.reading.summary,
                     "moments": st.moments.map(\.rawValue), "times_used": st.count, "minutes": Int((st.seconds / 60).rounded()),
                     "shows": o.places[st.id]?.title ?? "not known"] as [String: Any]
                },
                "move_styles": o.result.moveStyles.filter { $0.camera == cam.key }.map { m in
                    ["id": m.id, "name": m.name, "seconds": Int(m.seconds), "times_used": m.count] as [String: Any]
                },
                "action_hotspots": o.result.actionHotspots.filter { $0.camera == cam.key }.map { h in
                    ["pan": h.pan, "tilt": h.tilt, "pan_span": h.panSpan, "roam_body_heights": h.roamBodyHeights,
                     "seconds": Int(h.seconds.rounded()), "modes": h.modes.map(\.rawValue)] as [String: Any]
                },
            ]
            if let b = o.result.bounds[cam.key] {
                entry["bounds"] = ["pan": [b.workingPanMin, b.workingPanMax], "tilt": [b.workingTiltMin, b.workingTiltMax],
                                   "zoom": [b.workingZoomMin, b.workingZoomMax], "has_inferred_stage": b.inferredStage != nil] as [String: Any]
            }
            if let def = o.result.defaults.first(where: { $0.camera == cam.key && $0.mode == nil }) {
                entry["default_return"] = ["pan": def.position.pan, "tilt": def.position.tilt, "zoom": def.position.zoom,
                                           "visits": def.visits, "confidence": def.confidence] as [String: Any]
            }
            if let mp = o.result.motionProfiles[cam.key] {
                entry["motion_profile"] = [
                    "on_air_widths_per_sec": mp.onAir?.medianWidthsPerSecond as Any,
                    "off_air_widths_per_sec": mp.offAir?.medianWidthsPerSecond as Any,
                    "speed_points": mp.atPoints.map { ["pan": $0.pan, "tilt": $0.tilt, "widths_per_sec": $0.medianWidthsPerSecond, "moves": $0.moveCount] as [String: Any] },
                ] as [String: Any]
            }
            return entry
        }
        return .json(["session": learnDate(s), "cameras": out])
    }

    func saveStyleForClaude(_ a: ToolArgs) throws -> ToolResult {
        let (_, o) = try learnSession(a)
        let want = a.string("style") ?? ""
        if let st = o.result.styles.first(where: { $0.id == want || o.name(of: $0).caseInsensitiveCompare(want) == .orderedSame }) {
            guard let shot = saveStyleAsShot(st, outcome: o, name: a.string("name")) else { throw EditProblem("That camera is gone.") }
            return .text("Saved “\(shot.name)” on \(o.result.cameraName(st.camera)) (\(st.reading.summary.lowercased())).")
        }
        if let m = o.result.moveStyles.first(where: { $0.id == want || $0.name.caseInsensitiveCompare(want) == .orderedSame }) {
            guard let move = saveMoveStyle(m, name: a.string("name")) else { throw EditProblem("That camera is gone.") }
            return .text("Saved the move “\(move.name)” on \(o.result.cameraName(m.camera)) (\(Int(move.seconds)) seconds). Use try_move to see it.")
        }
        throw EditProblem("There's no style “\(want)”. Use list_shot_styles to see them.")
    }

    func undoLearnedForClaude(_ a: ToolArgs) throws -> ToolResult {
        let (s, o) = try learnSession(a)
        guard let n = a.int("change"), n >= 1, n <= o.changes.count else { throw EditProblem("change must be a number from get_learn_report (1–\(o.changes.count)).") }
        if let problem = undoLearned(o.changes[n - 1].id, in: s.folder) { throw EditProblem(problem) }
        return .text("Undone: \(describeLearned(o.changes[n - 1], in: o))")
    }

    func useJobForClaude(_ a: ToolArgs) throws -> ToolResult {
        let (_, o) = try learnSession(a)
        guard let n = a.int("job"), n >= 1, n <= o.result.jobs.count else { throw EditProblem("job must be a number from get_learn_report (1–\(o.result.jobs.count)).") }
        let j = o.result.jobs[n - 1]
        if j.mode == mode, let cam = settings.cameras.first(where: { $0.id.uuidString == j.camera }),
           snapshots[cam.id]?.paused == false, let no = refusal(cam) {
            throw EditProblem("That would change what \(cam.name) is doing right now. " + no)
        }
        if let problem = useSuggestedJob(j, outcome: o) { throw EditProblem(problem) }
        return .text("\(o.result.cameraName(j.camera)) in \(j.mode.title.lowercased()) now uses the suggested job.")
    }
}
