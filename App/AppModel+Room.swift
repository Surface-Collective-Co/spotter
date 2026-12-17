import Foundation
import SpotterCore

/// Learning the room: noting where each camera stops and stays, offering those places as saved
/// shots, and asking Claude what each one shows. Nothing here moves a camera.
extension AppModel {
    /// Learning stops by itself after this long, so it can't fill the disk if left on.
    static let roomLearningLimit: TimeInterval = 4 * 3600

    var isLearningRoom: Bool { roomLearningSince != nil }

    func setRoomLearning(_ on: Bool) {
        roomTask?.cancel()
        roomTask = nil
        guard on else {
            if roomLearningSince != nil { record("Stopped learning the room") }
            roomLearningSince = nil
            return
        }
        let since = Date()
        roomLearningSince = since
        roomReadings = 0
        roomPictureCount = 0
        record("Learning the room (noting where each camera stays; no camera is moved)")
        roomTask = Task { [weak self] in
            var lastPicture = 0.0
            while !Task.isCancelled {
                guard let self else { return }
                if Date().timeIntervalSince(since) > Self.roomLearningLimit {
                    self.setRoomLearning(false)
                    self.roomStatus = "Learning stopped by itself after 4 hours. Press Find places to see what it found."
                    return
                }
                let now = Date().timeIntervalSince1970
                let picture = now - lastPicture >= 15
                if picture { lastPicture = now }
                for camera in self.settings.cameras where camera.turns {
                    // A camera the survey is steering isn't showing where people point it.
                    guard let op = self.operators[camera.id], self.surveyJobs[camera.id] == nil else { continue }
                    // Asking where a camera points doesn't move it.
                    if let p = await op.freshPosition() {
                        self.roomLog.add(RoomSample(t: now, position: p), camera: camera.id)
                        self.roomReadings += 1
                    }
                    if picture, let jpeg = self.roomPictures.jpeg(for: camera.id, frame: op.snapshot().frame) {
                        self.roomLog.addPicture(jpeg, camera: camera.id, at: now)
                        self.roomPictureCount += 1
                    }
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// Offers the places each camera stayed on, then has Claude name them if it can.
    func findPlaces() {
        let found = settings.cameras.filter(\.turns).flatMap { roomLog.proposals(for: $0) }
        placeProposals = found
        guard !found.isEmpty else {
            roomStatus = "No places yet. Leave learning on while the cameras are used (a service or a rehearsal), then look again."
            return
        }
        roomStatus = "Found \(found.count) places."
        if claudeReady { Task { await namePlaces() } }
    }

    /// Asks Claude what each unnamed place shows. Stops at the monthly limit.
    func namePlaces() async {
        guard !namingPlaces else { return }
        guard let credential = ClaudeKey.credential() else {
            roomStatus = ClaudeError.noKey.localizedDescription
            return
        }
        namingPlaces = true
        defer { namingPlaces = false }
        let client = ClaudeClient(credential: credential)
        var named = 0
        for id in placeProposals.filter({ !$0.named && $0.picture != nil }).map(\.id) {
            guard settings.ai.canSpend() else {
                roomStatus = ClaudeError.overBudget(settings.ai.monthlyCapDollars).localizedDescription
                return
            }
            guard let p = placeProposals.first(where: { $0.id == id }), let picture = p.picture else { continue }
            let cameraName = p.cameraID.flatMap(camera)?.name ?? "a camera"
            do {
                let (answer, usage) = try await RoomNamer.ask(picture, camera: cameraName, client: client)
                changeSettings { $0.ai.add(usage.dollars()) }
                if let i = placeProposals.firstIndex(where: { $0.id == id }) {
                    RoomNamer.apply(answer, to: &placeProposals[i])
                    named += 1
                }
            } catch {
                roomStatus = error.localizedDescription
                return
            }
        }
        if named > 0 { roomStatus = "Claude named \(named) places. Check them, then keep the ones you want." }
    }

    /// Saves a place as a shot on its camera.
    func keepPlace(_ p: PlaceProposal) {
        guard let id = p.cameraID, var c = camera(id) else { return }
        let name = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
        c.shots.append(SavedShot(name: name.isEmpty ? "Shot \(c.shots.count + 1)" : name, position: p.position, place: p.place))
        updateCamera(c, restart: false)
        placeProposals.removeAll { $0.id == p.id }
        record("Saved “\(name)” on \(c.name) from what Spotter learned about the room")
    }

    func keepAllPlaces() {
        for p in placeProposals where p.cameraID != nil { keepPlace(p) }
    }

    func skipPlace(_ id: UUID) { placeProposals.removeAll { $0.id == id } }

    func updatePlace(_ p: PlaceProposal) {
        guard let i = placeProposals.firstIndex(where: { $0.id == p.id }) else { return }
        placeProposals[i] = p
    }

    /// Places from a file (made on another Mac, or from a recording). Cameras are found by address.
    func importPlaces(from url: URL) {
        do {
            let file = try JSONDecoder().decode(PlacesFile.self, from: Data(contentsOf: url))
            let places = file.matched(to: settings.cameras).filter { p in
                guard let c = p.cameraID.flatMap(camera) else { return true }
                return !RoomLearner.isSaved(p.position, among: c.shots.map(\.position))
            }
            placeProposals.removeAll { p in places.contains { $0.id == p.id } }
            placeProposals += places
            let missing = places.filter { $0.cameraID == nil }.count
            var status = "Imported \(places.count) places from “\(file.source)”."
            if places.count < file.places.count { status += " \(file.places.count - places.count) were already saved." }
            if missing > 0 { status += " \(missing) are for cameras not set up here (matched by address)." }
            roomStatus = status
        } catch {
            roomStatus = "Couldn't read that file as places."
        }
    }

    func clearRoomLearning() {
        roomLog.clear()
        roomReadings = 0
        roomPictureCount = 0
        roomStatus = "Cleared what Spotter learned about the room."
    }

    // MARK: - Claude key and spending

    func setClaudeKey(_ key: String?) {
        ClaudeKey.setKey(key)
        claudeReady = ClaudeKey.credential() != nil
    }

    func setClaudeMonthlyCap(_ dollars: Double) { changeSettings { $0.ai.monthlyCapDollars = max(0, dollars) } }
}
