import CoreGraphics
import Foundation
import SpotterCore

/// The Claude connector's tools for color, brightness, focus, looks and matching. Real cameras
/// follow the same rule as moving them: only while no camera is live (`refusal`).
extension AppModel {
    /// The calls that are about every camera. nil when this one isn't.
    func runPictureToolForAll(_ name: String, _ raw: [String: Any]) async -> ToolResult? {
        let a = ToolArgs(raw)
        switch name {
        case "camera_looks" where !a.has("camera"):
            guard let look = a.string("name"), !look.isEmpty else { return .error("Give the look's name.") }
            switch a.string("action") {
            case "save": return .text(await saveLookEverywhere(name: look))
            case "use":
                if let no = settings.cameras.lazy.compactMap({ self.refusal($0) }).first { return .error(no) }
                return .text(await useLookEverywhere(name: look))
            default: return .error("Say which camera's look to delete.")
            }
        case "match_cameras" where a.string("camera")?.lowercased() == "all":
            guard let to = findCameraForClaude(raw["match_to"]) else { return .error("Say which camera the others should look like.") }
            guard (a.string("by") ?? "pictures") == "pictures" else { return .error("Copy settings to one camera at a time.") }
            if let no = settings.cameras.lazy.filter({ $0.id != to.id }).compactMap({ self.refusal($0) }).first { return .error(no) }
            Task { _ = await matchOthers(to: to.id) }
            return .text("Matching the other cameras to \(to.name), one after another, about a minute each. get_camera_picture on \(to.name) says how it went.")
        default: return nil
        }
    }

    func runPictureTool(_ name: String, _ cam: CameraConfig, _ a: ToolArgs) async -> ToolResult {
        switch name {
        case "get_camera_picture": return await pictureForClaude(cam, a)
        case "change_camera_picture": return await changePictureForClaude(cam, a)
        case "focus_camera":
            if let no = refusal(cam) { return .error(no) }
            let action: FocusAction
            switch a.string("focus") {
            case "automatic": action = .auto
            case "by_hand": action = .manual
            case "once": action = .once
            default: return .error("focus must be automatic, by_hand or once.")
            }
            pictures[cam.id]?.note = nil
            await focus(cam.id, action)?.value
            if let problem = pictures[cam.id]?.note { return .error(problem) }
            return .text("\(cam.name) is focusing \(focusByHand.contains(cam.id) ? "by hand now, so it stays where it is" : "by itself").")
        case "camera_looks": return await looksForClaude(cam, a)
        case "match_cameras": return await matchForClaude(cam, a)
        default: return .error("Unknown tool")
        }
    }

    private func pictureForClaude(_ cam: CameraConfig, _ a: ToolArgs) async -> ToolResult {
        await readPicture(cam.id)
        let desk = pictures[cam.id]
        var out: [String: Any] = ["camera": cam.name, "looks": cam.looks.map(\.name),
                                  "focus": focusByHand.contains(cam.id) ? "by_hand" : "automatic"]
        if let state = desk?.state {
            var now: [String: Any] = [:]
            if let w = state.settings.whiteBalance { now["white_balance"] = w.rawValue }
            if let e = state.settings.exposure { now["brightness_mode"] = e.rawValue }
            if let b = state.settings.backlight { now["backlight"] = b }
            out["white_balance_choices"] = state.options.whiteBalances.map(\.rawValue)
            out["brightness_mode_choices"] = state.options.exposures.map(\.rawValue)
            for v in PictureValue.allCases {
                guard let n = state.settings[v], let scale = state.options.scale(v) else { continue }
                var info: [String: Any] = ["value": n, "shown_as": scale.label(n), "can_change_now": state.canChange(v)]
                // In order from darker or paler to brighter or stronger.
                if scale.labels.isEmpty { info["from"] = scale.values[0]; info["to"] = scale.values[scale.values.count - 1] }
                else { info["choices"] = scale.values.map { ["value": $0, "shown_as": scale.label($0)] as [String: Any] } }
                if let why = state.options.blocked[v] { info["why_not"] = why }
                now[Self.pictureArgument(v)] = info
            }
            out["settings"] = now
        }
        if let colors = await readColors(cam.id) {
            out["picture_shows"] = ["skin": colors.skinWords, "brightness": colors.lightWords,
                                    "can_fix_skin_tone": colors.skinFixRefusal == nil] as [String: Any]
        }
        if let problem = desk?.problem { out["problem"] = problem }
        if let busy = desk?.busy { out["busy"] = busy }
        if let note = desk?.note { out["last_result"] = note }
        if a.has("compare_with") {
            guard let other = findCameraForClaude(a.string("compare_with")), other.id != cam.id else { return .error("Pick another camera to compare with.") }
            if let r = await comparePictures(cam.id, with: other.id) {
                out["compared"] = ["with": other.name, "looks_alike": r.difference.isClose,
                                   "difference": r.difference.words.map { "\(cam.name) is \($0) than \(other.name)" } ?? "no difference worth noticing",
                                   "compared_on": r.onPeople ? "the person in each picture (make sure it's the same one)" : "the middle of both pictures"] as [String: Any]
            } else { out["compared"] = "One of the pictures is missing or too dark to compare." }
        }
        return .json(out)
    }

    private static func pictureArgument(_ v: PictureValue) -> String { v == .colorStrength ? "color_strength" : v.rawValue }

    private func changePictureForClaude(_ cam: CameraConfig, _ a: ToolArgs) async -> ToolResult {
        if let no = refusal(cam) { return .error(no) }
        if a.bool("put_back") == true {
            guard let was = pictures[cam.id]?.before else { return .error("There's nothing to undo on \(cam.name).") }
            await putPictureBack(cam.id, to: was)
            return .text(pictures[cam.id]?.note ?? "Done.")
        }
        if a.bool("set_white_now") == true {
            if let problem = await setWhiteNow(cam.id) { return .error(problem) }
            return .text("\(cam.name) took what it sees as white.")
        }
        if a.bool("fix_skin_tone") == true { return await waitForColor(cam) { await self.fixSkinTone(cam.id) } }
        if a.has("white_x") || a.has("white_y") {
            guard let x = a.number("white_x"), let y = a.number("white_y"), (0...1).contains(x), (0...1).contains(y) else {
                return .error("Give white_x and white_y, both from 0 to 1.")
            }
            return await waitForColor(cam) { await self.pickWhite(cam.id, at: CGPoint(x: x, y: y)) }
        }
        var changes: [PictureChange] = []
        if let s = a.string("white_balance") {
            guard let w = WhiteBalance(rawValue: s), w != .other else { return .error("There's no white balance called “\(s)”.") }
            changes.append(.whiteBalance(w))
        }
        if let s = a.string("brightness_mode") {
            guard let e = ExposureMode(rawValue: s), e != .other else { return .error("There's no brightness mode called “\(s)”.") }
            changes.append(.exposure(e))
        }
        if let b = a.bool("backlight") { changes.append(.backlight(b)) }
        for v in PictureValue.allCases { if let n = a.int(Self.pictureArgument(v)) { changes.append(.value(v, n)) } }
        guard !changes.isEmpty else { return .error("Say what to change.") }
        await readPicture(cam.id)
        guard var state = pictures[cam.id]?.state else { return .error(pictures[cam.id]?.problem ?? "\(cam.name) isn't answering.") }
        // Check everything first, so a wrong value doesn't leave half the changes made.
        for change in changes {
            switch change {
            case .whiteBalance(let w) where !state.options.whiteBalances.contains(w): return .error("\(cam.name) doesn't have that white balance.")
            case .exposure(let e) where !state.options.exposures.contains(e): return .error("\(cam.name) doesn't have that brightness mode.")
            case .value(let v, let n):
                guard let scale = state.options.scale(v) else { return .error("\(cam.name) has no setting for \(v.title.lowercased()).") }
                if let why = state.options.blocked[v] { return .error(why) }
                guard state.settings.listens(to: v) else { return .error("\(v.title) does nothing in the mode \(cam.name) is in. Change white_balance or brightness_mode too.") }
                guard scale.values.contains(n) else { return .error("\(v.title) can't be \(n) on \(cam.name). See get_camera_picture for the values.") }
            default: break
            }
            state.settings.apply(change)
        }
        for change in changes { changePicture(cam.id, change) }
        for _ in 0..<40 where pictureSending.contains(cam.id) { try? await Task.sleep(for: .milliseconds(150)) }
        await readPicture(cam.id)
        if let problem = pictures[cam.id]?.problem { return .error(problem) }
        let now = pictures[cam.id]?.state?.settings ?? state.settings
        let missed = changes.filter { var s = now; s.apply($0); return s != now }
        return missed.isEmpty ? .text("Changed \(cam.name). Look through the camera to see it.")
            : .error("\(cam.name) didn't take every change. get_camera_picture shows how it's set now.")
    }

    /// Runs a color adjustment without holding the connection for all of it.
    private func waitForColor(_ cam: CameraConfig, _ work: @escaping @MainActor () async -> String?) async -> ToolResult {
        var done: String??
        Task { done = .some(await work()) }
        for _ in 0..<80 {
            try? await Task.sleep(for: .milliseconds(250))
            if let done { return done.map { .error($0) } ?? .text("\(cam.name): " + (pictures[cam.id]?.note ?? "done.")) }
        }
        return .text("Still adjusting \(cam.name). get_camera_picture says how it went.")
    }

    private func looksForClaude(_ cam: CameraConfig, _ a: ToolArgs) async -> ToolResult {
        guard let name = a.string("name"), !name.isEmpty else { return .error("Give the look's name.") }
        if a.string("action") == "save" {
            if let problem = await saveLook(cam.id, name: name) { return .error(problem) }
            return .text("Saved how \(cam.name) is set as “\(name)”.")
        }
        guard let look = cam.looks.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            return .error(noSuch("look", name, cam.looks.map(\.name)))
        }
        switch a.string("action") {
        case "use":
            if let no = refusal(cam) { return .error(no) }
            if let problem = await useLook(cam.id, look) { return .error(problem) }
            return .text("\(cam.name): " + (pictures[cam.id]?.note ?? "changed."))
        case "delete":
            deleteLook(cam.id, look)
            return .text("Deleted the look “\(look.name)” from \(cam.name).")
        default: return .error("action must be save, use or delete.")
        }
    }

    private func matchForClaude(_ cam: CameraConfig, _ a: ToolArgs) async -> ToolResult {
        if let no = refusal(cam) { return .error(no) }
        guard let other = findCameraForClaude(a.string("match_to")), other.id != cam.id else { return .error("Say which other camera it should look like.") }
        switch a.string("by") ?? "pictures" {
        case "settings":
            if let problem = await copyPicture(from: other.id, to: cam.id) { return .error(problem) }
            return .text("\(cam.name): " + (pictures[cam.id]?.note ?? "set the same."))
        case "pictures":
            let task = Task { await matchPicture(cam.id, to: other.id) }
            // Don't hold the connection for the whole match.
            for _ in 0..<80 {
                try? await Task.sleep(for: .milliseconds(250))
                if pictures[cam.id]?.busy == nil { return .text(await task.value) }
            }
            return .text("Still matching \(cam.name) to \(other.name). get_camera_picture says how it went.")
        default: return .error("by must be pictures or settings.")
        }
    }
}
