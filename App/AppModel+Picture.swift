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
        if let make = camera(id)?.make, !look.picture.fits(make) {
            let no = "“\(look.name)” was saved from another make of camera, so its numbers don't fit this one. Save it again."
            pictures[id]?.note = no
            return no
        }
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

    // MARK: Graphs, skin tone and picking white

    /// Keeps a camera's graphs up to date while they're on the screen. Runs until it's cancelled.
    func watchColors(_ id: UUID) async {
        while !Task.isCancelled {
            let reading = await readColors(id)
            if Task.isCancelled { break }
            colorReadings[id] = reading
            try? await Task.sleep(for: .milliseconds(250))
        }
        colorReadings[id] = nil
    }

    func readColors(_ id: UUID) async -> ColorReading? {
        guard let snap = snapshots[id], let frame = snap.frame else { return nil }
        let box = FrameBox(frame: frame), meter = pictureMeter, target = targetBox(id)
        return await Task.detached(priority: .userInitiated) { meter.colors(box.frame, target: target) }.value
    }

    private func targetBox(_ id: UUID) -> CGRect? {
        guard let snap = snapshots[id] else { return nil }
        return snap.tracks.first { $0.id == snap.status.targetID }?.box
    }

    /// Adjusts a camera's color, and nothing else, until `look` reads the same on both sides.
    private func adjustColor(_ id: UUID, _ doing: String, lost: String,
                             look: @escaping @Sendable () async -> (this: PictureReading, other: PictureReading)?,
                             stop: @escaping @MainActor () -> PictureMatcher.Stop?) async -> PictureMatcher.Result? {
        // Two quick presses: the first one wins.
        guard let control = pictureControl(id), let c = camera(id), pictureIsQuiet(id), pictures[id]?.busy == nil else { return nil }
        pictures[id, default: PictureDesk()].busy = doing
        pictures[id]?.note = nil
        let matcher = PictureMatcher(camera: control, settle: c.kind == .practice ? 0.5 : 1.6, parts: [.color], lost: lost, look: look,
            shouldStop: { [weak self] in await self?.colorStop(id, stop) },
            progress: { [weak self] text in await self?.noteBusy(id, text) })
        let task = Task { await matcher.run() }
        matchTasks[id] = task
        let result = await task.value
        matchTasks[id] = nil
        pictures[id]?.busy = nil
        if pictures[id]?.isUnlocked == true { pictures[id]?.unlockedAt = Date() }
        return result
    }

    private func colorStop(_ id: UUID, _ stop: @MainActor () -> PictureMatcher.Stop?) -> PictureMatcher.Stop? {
        if isLive(id) { return .leave("\(camera(id)?.name ?? "The camera") went live, so Spotter stopped where it was.") }
        if let no = pictureRefusal(id) { return .leave(no) }
        return stop()
    }

    /// Why this camera's color can't be adjusted for someone right now.
    private func colorRefusal(_ id: UUID) async -> String? {
        if let no = pictureRefusal(id) ?? liveRefusal(id, "its color") { return no }
        let name = camera(id)?.name ?? "The camera"
        guard let control = pictureControl(id), pictureIsQuiet(id), pictures[id]?.busy == nil else { return "\(name) is busy with another change." }
        guard let state = try? await control.readPicture() else { return "\(name) didn't answer questions about its picture." }
        let byHand = state.settings.whiteBalance == .manual || state.options.whiteBalances.contains(.manual)
        guard byHand, state.options.scale(.red) != nil, state.options.scale(.blue) != nil else { return "\(name) can't change its red and blue from here." }
        return state.options.blocked[.red] ?? state.options.blocked[.blue]
    }

    /// Takes one spot in the picture as white or gray, and adjusts red and blue until it has no tint.
    /// `point` is a share of the picture from its top left. nil = it worked; otherwise what went wrong.
    @discardableResult
    func pickWhite(_ id: UUID, at point: CGPoint) async -> String? {
        func say(_ s: String) -> String { pictures[id, default: PictureDesk()].note = s; return s }
        if let no = await colorRefusal(id) { return say(no) }
        guard let snap = snapshots[id], let frame = snap.frame else { return say("There's no picture to pick from.") }
        let name = camera(id)?.name ?? "The camera"
        let meter = pictureMeter
        // Something someone is wearing or holding moves with them.
        let holder = snap.tracks.filter { $0.box.contains(point) }.min { $0.box.width * $0.box.height < $1.box.width * $1.box.height }
        let first = FrameBox(frame: frame)
        let seen = await Task.detached(priority: .userInitiated) { () -> Result<PictureReading, WhiteSpot.Refusal> in
            // The middle of the face only: hair and collars around it can be white.
            if FaceFinder.faces(in: first.frame).contains(where: { $0.insetBy(dx: $0.width * 0.15, dy: $0.height * 0.15).contains(point) }) { return .failure(.skin) }
            return meter.whiteSpot(first.frame, at: point)
        }.value
        let start: PictureReading
        switch seen {
        case .failure(let why): return say(why.localizedDescription)
        case .success(let r): start = r
        }
        let wasAt = snap.recentPosition
        let result = await adjustColor(id, "Taking the tint out…", lost: "Spotter lost sight of that spot. Pick something that stays still.", look: { [weak self] in
            var found: [PictureReading] = []
            for _ in 0..<40 where found.count < 4 && !Task.isCancelled {
                if let r = await self?.readSpot(id, point, holder: holder),
                   // Someone walking in front of it isn't the spot.
                   abs(log2(max(0.01, r.brightness) / max(0.01, start.brightness))) < 0.7 { found.append(r) }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return PictureReading.average(found).map { ($0, $0.with(red: 0, blue: 0)) }
        }, stop: { [weak self] in
            guard holder == nil, let wasAt, let now = self?.snapshots[id]?.recentPosition, !now.isNear(wasAt) else { return nil }
            return .putBack("The camera moved. Hold it still and pick the spot again.")
        })
        guard let result else { return "\(name) is busy with another change." }
        let problem: String?
        switch result.outcome {
        case .matched:
            let already = result.start?.isClose == true
            problem = nil
            _ = say(already ? "That spot already looks white, so nothing changed." : "White is set from the spot you picked, and it stays that way.")
        case .closer(let words):
            problem = "The spot is closer to white, but still \(words)."
        case .noBetter:
            problem = "Spotter couldn't get that spot white, so the color is back how it was. Try another white or gray spot."
        case .stopped(let why, let back):
            problem = why + (back ? " The color is back how it was." : "")
        }
        if let problem { _ = say(problem) }
        keepForUndo(id, result, "\(name) set from a white spot")
        await readPicture(id)
        return problem
    }

    private func readSpot(_ id: UUID, _ point: CGPoint, holder: Track?) async -> PictureReading? {
        guard let snap = snapshots[id], let frame = snap.frame else { return nil }
        var at = point
        if let holder {
            guard let now = snap.tracks.first(where: { $0.id == holder.id })?.box, holder.box.width > 0, holder.box.height > 0 else { return nil }
            at = CGPoint(x: now.minX + (point.x - holder.box.minX) / holder.box.width * now.width,
                         y: now.minY + (point.y - holder.box.minY) / holder.box.height * now.height)
            guard CGRect(x: 0, y: 0, width: 1, height: 1).contains(at) else { return nil }
        }
        let box = FrameBox(frame: frame), meter = pictureMeter, spot = at
        return await Task.detached(priority: .userInitiated) { try? meter.whiteSpot(box.frame, at: spot).get() }.value
    }

    /// Adjusts red and blue until the face in the picture is a natural color.
    /// nil = it worked; otherwise what went wrong.
    @discardableResult
    func fixSkinTone(_ id: UUID) async -> String? {
        func say(_ s: String) -> String { pictures[id, default: PictureDesk()].note = s; return s }
        if let no = await colorRefusal(id) { return say(no) }
        guard let reading = await readColors(id) else { return say("There's no picture to look at.") }
        if let no = reading.skinFixRefusal { return say(no) }
        guard let face = reading.face else { return say(reading.skinWords) }
        let name = camera(id)?.name ?? "The camera", target = face.skin.target
        let result = await adjustColor(id, "Looking at the face…", lost: "Spotter lost sight of the face.", look: { [weak self] in
            guard let found = await self?.readFaces(id, near: face.box) else { return nil }
            return (found, found.with(red: target.red, blue: target.blue))
        }, stop: { nil })
        guard let result else { return "\(name) is busy with another change." }
        let after = await readColors(id)?.face?.skin.verdict
        let problem: String?
        switch result.outcome {
        case .matched, .closer:
            problem = after == nil || after == .natural ? nil : "The skin tone is better, but not quite there. \(after?.words ?? "")"
            if problem == nil { _ = say("The skin tone looks natural now.") }
        case .noBetter:
            problem = "Spotter couldn't make the skin tone better, so the color is back how it was."
        case .stopped(let why, let back):
            problem = why + (back ? " The color is back how it was." : "")
        }
        if let problem { _ = say(problem) }
        keepForUndo(id, result, "\(name) adjusted for skin tone")
        await readPicture(id)
        return problem
    }

    /// A few looks at the same face, waiting a moment when it turns away.
    private func readFaces(_ id: UUID, near first: CGRect) async -> PictureReading? {
        var found: [PictureReading] = [], last = first
        for _ in 0..<40 where found.count < 4 && !Task.isCancelled {
            if let frame = snapshots[id]?.frame {
                let box = FrameBox(frame: frame), meter = pictureMeter, near = last
                if let f = await Task.detached(priority: .userInitiated, operation: { meter.face(box.frame, target: nil, last: near) }).value {
                    last = f.box
                    found.append(PictureReading(brightness: f.brightness, red: f.skin.red, blue: f.skin.blue, strength: 0))
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return PictureReading.average(found)
    }

    /// Keeps the way back when the camera was changed.
    private func keepForUndo(_ id: UUID, _ result: PictureMatcher.Result, _ record: String) {
        switch result.outcome {
        case .matched where result.start?.isClose == true, .noBetter, .stopped(_, putBack: true): return
        default: break
        }
        pictures[id]?.before = result.before
        self.record(record)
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
