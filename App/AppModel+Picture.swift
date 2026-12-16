import CoreGraphics
import CoreVideo
import Foundation
import SpotterCore

/// What the single-camera page knows about a camera's color, brightness and focus.
struct PictureDesk {
    var state: PictureState?
    /// Why the camera's settings can't be shown or changed.
    var problem: String?
    /// How the last thing went ("Matched Camera 2").
    var note: String?
    /// What's being done right now ("Matching the color…").
    var busy: String?
    /// How the picture was when the page was opened.
    var original: PictureSettings?
    /// How it was before the last match, look or copy.
    var before: PictureSettings?
    /// When someone last unlocked or changed it. nil = locked.
    var unlockedAt: Date?

    var isUnlocked: Bool { unlockedAt != nil }
}

/// A camera picture on its way to another thread.
private struct FrameBox: @unchecked Sendable { let frame: CVPixelBuffer }

/// Color, brightness, focus, saved looks and matching cameras.
extension AppModel {
    /// The picture locks itself again after this long without a change.
    static let pictureLockAfter = 15.0 * 60

    private func pictureControl(_ id: UUID) -> PictureControlling? { operators[id]?.ptz as? PictureControlling }

    func isLive(_ id: UUID) -> Bool { snapshots[id]?.onAir == true }

    /// Why this camera's picture or focus can't be changed right now.
    func pictureRefusal(_ id: UUID) -> String? {
        guard let c = camera(id) else { return "That camera is gone." }
        if rehearsal && c.kind == .network { return "Rehearsal is on, so real cameras are left alone." }
        if operators[id] == nil { return "\(c.name) isn't connected." }
        return nil
    }

    // MARK: The page

    /// Keeps a camera's settings fresh while its page is open. Runs until it's cancelled.
    func watchPicture(_ id: UUID) async {
        var desk = PictureDesk()
        desk.busy = pictures[id]?.busy
        desk.before = pictures[id]?.before
        pictures[id] = desk
        while !Task.isCancelled {
            await readPicture(id)
            if let at = pictures[id]?.unlockedAt, -at.timeIntervalSinceNow > Self.pictureLockAfter { lockPicture(id) }
            try? await Task.sleep(for: .seconds(pictures[id]?.state == nil ? 6 : 3))
        }
        // The page is closed. Anything still being done finishes, but the lock goes back on.
        pictures[id]?.unlockedAt = nil
    }

    func readPicture(_ id: UUID) async {
        guard let control = pictureControl(id), pictureIsQuiet(id) else { return }
        do {
            let state = try await control.readPicture()
            let focus = try? await control.readFocus()
            // Someone may have changed something while the camera was answering.
            guard pictureIsQuiet(id) else { return }
            pictures[id, default: PictureDesk()].state = state
            if pictures[id]?.original == nil { pictures[id]?.original = state.settings }
            pictures[id]?.problem = nil
            if let focus { noteFocus(id, focus) }
        } catch {
            guard pictureIsQuiet(id), !Task.isCancelled else { return }
            pictures[id, default: PictureDesk()].problem = error.localizedDescription
        }
    }

    private func pictureIsQuiet(_ id: UUID) -> Bool {
        !pictureSending.contains(id) && pictureQueue[id, default: []].isEmpty && matchTasks[id] == nil
    }

    func unlockPicture(_ id: UUID) { pictures[id, default: PictureDesk()].unlockedAt = Date() }
    func lockPicture(_ id: UUID) { pictures[id]?.unlockedAt = nil }

    // MARK: Changing the picture

    /// Changes one thing. A slider sends a stream of these, so only the newest of each waits its turn.
    func changePicture(_ id: UUID, _ change: PictureChange) {
        guard pictureRefusal(id) == nil, matchTasks[id] == nil, pictures[id]?.busy == nil else { return }
        pictures[id]?.state?.settings.apply(change)
        pictures[id]?.note = nil
        if pictures[id]?.isUnlocked == true { pictures[id]?.unlockedAt = Date() }
        if case .value(let v, _) = change {
            pictureQueue[id, default: []].removeAll { if case .value(v, _) = $0 { return true } else { return false } }
        }
        pictureQueue[id, default: []].append(change)
        guard pictureSending.insert(id).inserted else { return }
        Task {
            var failure: String?
            while let next = pictureQueue[id]?.first {
                pictureQueue[id]?.removeFirst()
                do { try await pictureControl(id)?.change(next) } catch { failure = error.localizedDescription }
            }
            pictureSending.remove(id)
            await readPicture(id)
            if let failure { pictures[id]?.note = "The camera didn't take that change. \(failure)" }
        }
    }

    /// Does one longer thing to a camera's picture, remembering how it was. Returns what went wrong.
    @discardableResult
    private func withPicture(_ id: UUID, _ doing: String, keepBefore: Bool = true,
                             _ work: (PictureControlling) async throws -> String?) async -> String? {
        if let no = pictureRefusal(id) { pictures[id]?.note = no; return no }
        guard let control = pictureControl(id), matchTasks[id] == nil, pictures[id]?.busy == nil else { return "It's busy with another change." }
        pictures[id, default: PictureDesk()].busy = doing
        pictures[id]?.note = nil
        pictureSending.insert(id)
        var problem: String?
        do {
            let was = try await control.readPicture().settings
            pictures[id]?.note = try await work(control)
            pictures[id]?.before = keepBefore ? was : nil
        } catch {
            problem = error.localizedDescription
            pictures[id]?.note = "That didn't work. \(error.localizedDescription)"
        }
        pictureSending.remove(id)
        pictures[id]?.busy = nil
        if pictures[id]?.isUnlocked == true { pictures[id]?.unlockedAt = Date() }
        await readPicture(id)
        return problem
    }

    private func liveRefusal(_ id: UUID, _ what: String) -> String? {
        isLive(id) ? "\(camera(id)?.name ?? "This camera") is live, and \(what) would jump on the screen. Do it when another camera is live." : nil
    }

    /// Takes what the camera is pointed at as white.
    @discardableResult
    func setWhiteNow(_ id: UUID) async -> String? {
        if let no = liveRefusal(id, "its color") { pictures[id]?.note = no; return no }
        return await withPicture(id, "Setting white…") { control in
            try await control.setWhiteNow()
            try await Task.sleep(for: .seconds(1))
            return "White is set from what the camera saw."
        }
    }

    /// Puts the picture back to how it was before the last match, look or copy, or when the page opened.
    func putPictureBack(_ id: UUID, to was: PictureSettings) async {
        await withPicture(id, "Putting the picture back…", keepBefore: false) { control in
            try await control.putBack(was)
            return "The picture is back how it was."
        }
    }

    // MARK: Focus

    private func noteFocus(_ id: UUID, _ f: FocusState) {
        if f.isAuto { focusByHand.remove(id) } else { focusByHand.insert(id) }
    }

    /// Sends focus changes in order, so a "let go" always comes last.
    @discardableResult
    func focus(_ id: UUID, _ action: FocusAction) -> Task<Void, Never>? {
        // Letting go is always allowed.
        guard action == .stop || pictureRefusal(id) == nil, let control = pictureControl(id) else { return nil }
        let previous = focusChain[id]
        let task = Task {
            await previous?.value
            do {
                try await control.focus(action)
                switch action {
                case .auto, .manual, .once: noteFocus(id, try await control.readFocus())
                default: break
                }
            } catch {
                pictures[id]?.note = "The camera didn't take that focus change. \(error.localizedDescription)"
            }
        }
        focusChain[id] = task
        return task
    }

    /// Now and then, asks every camera whether it's focusing by itself, so one left on manual
    /// (and slowly going soft) is noticed.
    func checkFocus() {
        for c in settings.cameras where snapshots[c.id]?.controlProblem == nil {
            guard let control = pictureControl(c.id) else { continue }
            Task { if let f = try? await control.readFocus(), camera(c.id) != nil { noteFocus(c.id, f) } }
        }
    }

    // MARK: Saved looks

    /// Saves how this camera's picture is set, replacing a look with the same name.
    @discardableResult
    func saveLook(_ id: UUID, name: String) async -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "Give the look a name." }
        guard let control = pictureControl(id) else { return "The camera isn't connected." }
        do {
            let picture = try await control.readPicture().settings
            guard var c = camera(id) else { return "That camera is gone." }
            if let i = c.looks.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                c.looks[i].picture = picture
            } else {
                c.looks.append(SavedLook(name: name, picture: picture))
            }
            updateCamera(c, restart: false)
            pictures[id]?.note = "Saved “\(name)”."
            return nil
        } catch {
            pictures[id]?.note = "Couldn't save the look. \(error.localizedDescription)"
            return error.localizedDescription
        }
    }

    @discardableResult
    func useLook(_ id: UUID, _ look: SavedLook) async -> String? {
        if let no = liveRefusal(id, "the new look") { pictures[id]?.note = no; return no }
        let problem = await withPicture(id, "Changing to “\(look.name)”…") { control in
            let missed = try await control.use(look.picture)
            return "Changed to “\(look.name)”." + (missed.isEmpty ? "" : " The camera didn't take: \(missed.joined(separator: ", ")).")
        }
        if problem == nil { record("\(camera(id)?.name ?? "A camera") changed to the look “\(look.name)”") }
        return problem
    }

    func deleteLook(_ id: UUID, _ look: SavedLook) {
        guard var c = camera(id) else { return }
        c.looks.removeAll { $0.id == look.id }
        updateCamera(c, restart: false)
    }

    /// Saves this look on every camera at once. Says which ones couldn't.
    func saveLookEverywhere(name: String) async -> String {
        var missed: [String] = []
        for c in settings.cameras { if await saveLook(c.id, name: name) != nil { missed.append(c.name) } }
        return "Saved “\(name)”" + (missed.isEmpty ? " on every camera." : ", but not on \(missed.joined(separator: ", ")).")
    }

    /// Changes every camera that has this look. Live ones are left alone.
    func useLookEverywhere(name: String) async -> String {
        var done: [String] = [], left: [String] = []
        for c in settings.cameras {
            guard let look = c.looks.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { continue }
            if await useLook(c.id, look) == nil { done.append(c.name) } else { left.append(isLive(c.id) ? "\(c.name) (it's live)" : c.name) }
        }
        return (done.isEmpty ? "No camera was changed." : "“\(name)” is on \(done.joined(separator: ", ")).")
            + (left.isEmpty ? "" : " Left alone: \(left.joined(separator: ", ")).")
    }

    // MARK: Matching cameras

    /// Copies one camera's settings to another of the same make.
    @discardableResult
    func copyPicture(from: UUID, to id: UUID) async -> String? {
        guard let a = camera(from), let b = camera(id), let source = pictureControl(from) else { return "That camera isn't connected." }
        guard a.kind == b.kind, a.make == b.make else {
            let no = "\(a.name) and \(b.name) are different makes, so their numbers don't mean the same. Match the pictures instead."
            pictures[id]?.note = no
            return no
        }
        if let no = liveRefusal(id, "its picture") { pictures[id]?.note = no; return no }
        let problem = await withPicture(id, "Copying \(a.name)'s settings…") { control in
            let missed = try await control.use(try await source.readPicture().settings)
            return "Now set like \(a.name)." + (missed.isEmpty ? "" : " The camera didn't take: \(missed.joined(separator: ", ")).")
        }
        if problem == nil { record("\(b.name) set like \(a.name) (color and brightness)") }
        return problem
    }

    private func matchArea(_ id: UUID, _ other: UUID) -> MatchArea {
        let a = snapshots[id], b = snapshots[other]
        return MatchArea.pick(this: a?.tracks ?? [], thisTarget: a?.status.targetID, other: b?.tracks ?? [], otherTarget: b?.status.targetID)
    }

    /// How this camera's picture differs from another's right now.
    func comparePictures(_ id: UUID, with other: UUID) async -> (difference: PictureDifference, onPeople: Bool)? {
        let area = matchArea(id, other)
        guard let r = await readBoth(id, other, area: area) else { return nil }
        return (PictureDifference(r.this, from: r.other), area.onPeople)
    }

    private func readBoth(_ id: UUID, _ other: UUID, area: MatchArea) async -> (this: PictureReading, other: PictureReading)? {
        guard let fa = snapshots[id]?.frame, let fb = snapshots[other]?.frame else { return nil }
        let a = FrameBox(frame: fa), b = FrameBox(frame: fb), meter = pictureMeter
        return await Task.detached(priority: .userInitiated) {
            guard let x = meter.read(a.frame, area: area.this), let y = meter.read(b.frame, area: area.other) else { return nil }
            return (x, y)
        }.value
    }

    /// A few readings close together, so one odd frame doesn't decide. While comparing people it
    /// waits a moment for someone who steps out of sight.
    private func readForMatch(_ id: UUID, _ other: UUID, onPeople: Bool) async -> (this: PictureReading, other: PictureReading)? {
        var a: [PictureReading] = [], b: [PictureReading] = []
        for _ in 0..<40 where a.count < 4 {
            let area = matchArea(id, other)
            if area.onPeople == onPeople || !onPeople, !Task.isCancelled,
               let r = await readBoth(id, other, area: onPeople ? area : MatchArea.middles) {
                a.append(r.this); b.append(r.other)
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let x = PictureReading.average(a), let y = PictureReading.average(b) else { return nil }
        return (x, y)
    }

    private func matchStop(_ id: UUID, _ other: UUID, from start: (PTZPosition?, PTZPosition?), onPeople: Bool) -> PictureMatcher.Stop? {
        let name = camera(id)?.name ?? "The camera"
        if isLive(id) { return .leave("\(name) went live, so matching stopped where it was.") }
        if let no = pictureRefusal(id) { return .leave(no) }
        // Comparing the middle of both pictures only makes sense while both hold still.
        func moved(_ camera: UUID, _ was: PTZPosition?) -> Bool {
            guard let was, let now = snapshots[camera]?.recentPosition else { return false }
            return !now.isNear(was)
        }
        if !onPeople, moved(id, start.0) || moved(other, start.1) {
            return .putBack("A camera moved while matching. Hold both still, pointed at the same thing, and try again.")
        }
        return nil
    }

    /// Adjusts a camera until its picture looks like another's. Says how it went.
    @discardableResult
    func matchPicture(_ id: UUID, to other: UUID) async -> String {
        guard let c = camera(id), let o = camera(other), id != other else { return "Pick another camera to match." }
        func say(_ s: String) -> String { pictures[id, default: PictureDesk()].note = s; return s }
        if let no = pictureRefusal(id) ?? liveRefusal(id, "the changes") { return say(no) }
        guard let control = pictureControl(id), pictureIsQuiet(id), pictures[id]?.busy == nil else { return say("\(c.name) is busy with another change.") }
        guard snapshots[id]?.frame != nil, snapshots[other]?.frame != nil else { return say("Both cameras need a picture to match them.") }
        let onPeople = matchArea(id, other).onPeople
        let start = (snapshots[id]?.recentPosition, snapshots[other]?.recentPosition)
        pictures[id, default: PictureDesk()].busy = "Looking at both pictures…"
        pictures[id]?.note = nil
        let matcher = PictureMatcher(camera: control, settle: c.kind == .practice ? 0.5 : 1.6,
            look: { [weak self] in await self?.readForMatch(id, other, onPeople: onPeople) },
            shouldStop: { [weak self] in await self?.matchStop(id, other, from: start, onPeople: onPeople) },
            progress: { [weak self] text in await self?.noteBusy(id, text) })
        let task = Task { await matcher.run() }
        matchTasks[id] = task
        let result = await task.value
        matchTasks[id] = nil
        pictures[id]?.busy = nil
        if pictures[id]?.isUnlocked == true { pictures[id]?.unlockedAt = Date() }
        var text: String
        var changed = false
        switch result.outcome {
        case .matched:
            changed = result.start?.isClose != true
            text = changed ? "\(c.name) now looks like \(o.name)." : "\(c.name) already looks like \(o.name)."
        case .closer(let words):
            changed = true
            text = "\(c.name) is closer to \(o.name), but still \(words)."
        case .noBetter:
            text = "Spotter couldn't get \(c.name) closer to \(o.name), so it's back how it was. Point both at the same person or thing and try again."
        case .stopped(let why, let back):
            changed = !back
            text = why + (back ? " \(c.name) is back how it was." : "")
        }
        if changed {
            pictures[id]?.before = result.before
            record("\(c.name) matched to \(o.name) (color and brightness)")
            if let s = try? await pictureControl(other)?.readPicture().settings, s.whiteBalance?.drifts == true {
                text += " \(o.name)'s white balance is automatic, so its color can still drift. Setting it by hand keeps them alike."
            }
        }
        await readPicture(id)
        return say(text)
    }

    private func noteBusy(_ id: UUID, _ text: String) { pictures[id]?.busy = text }

    /// Something can be stopped on this camera's page: its own match, or matching the others to it.
    func canStopMatching(_ id: UUID) -> Bool { matchTasks[id] != nil || matchingOthers?.to == id }

    func stopMatching(_ id: UUID) {
        matchTasks[id]?.cancel()
        if let m = matchingOthers, m.to == id {
            matchingOthers = nil
            matchTasks[m.now]?.cancel()
        }
    }

    /// Matches every other camera to this one, one after another. Live ones are left alone.
    func matchOthers(to id: UUID) async -> String {
        guard matchingOthers == nil, pictures[id]?.busy == nil else { return "It's busy with another change." }
        var said: [String] = []
        for c in settings.cameras where c.id != id && snapshots[c.id]?.frame != nil {
            matchingOthers = (id, c.id)
            pictures[id, default: PictureDesk()].busy = "Matching \(c.name)…"
            said.append(await matchPicture(c.id, to: id))
            if matchingOthers == nil { break }  // someone pressed Stop
        }
        matchingOthers = nil
        pictures[id]?.busy = nil
        let text = said.isEmpty ? "There's no other camera with a picture." : said.joined(separator: "\n")
        pictures[id]?.note = text
        return text
    }

    // MARK: Pictures of saved shots

    /// A saved shot that's new or re-aimed needs a new picture; a deleted one, none.
    func noteShotChanges(from old: CameraConfig, to new: CameraConfig) {
        let had = Dictionary(old.shots.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for shot in new.shots where had[shot.id]?.position != shot.position {
            shotPictures.remove(shot.id)
            shotPictureCount += 1
        }
        let kept = Set(new.shots.map(\.id))
        for id in had.keys where !kept.contains(id) { shotPictures.remove(id) }
    }

    /// Takes the picture of a saved shot that has none, once its camera rests on it.
    func pictureShots() {
        for c in settings.cameras {
            guard let snap = snapshots[c.id], let at = snap.recentPosition, let frame = snap.frame else { shotRest[c.id] = nil; continue }
            defer { shotRest[c.id] = at }
            guard shotRest[c.id] == at, let shot = c.shots.first(where: { $0.position.isNear(at) && !shotPictures.has($0.id) }) else { continue }
            let box = FrameBox(frame: frame), store = shotPictures
            Task {
                let saved = await Task.detached(priority: .utility) { store.save(box.frame, for: shot.id) }.value
                // It may have been deleted or re-aimed meanwhile.
                guard saved else { return }
                if camera(c.id)?.shots.contains(where: { $0.id == shot.id && $0.position == shot.position }) == true { shotPictureCount += 1 }
                else { shotPictures.remove(shot.id) }
            }
        }
    }
}
