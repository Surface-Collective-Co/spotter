import Foundation
import SpotterCore

/// `spotter-sim learn-room`: the room learner run over a recording made outside Spotter.
func runLearnRoom() {
    guard let dirPath = option("--recording"), let outPath = option("--out") else {
        print("usage: spotter-sim learn-room --recording DIR --out places.json [--name] [--cap 0.25] [--source TEXT]")
        exit(2)
    }
    let dir = URL(fileURLWithPath: dirPath)
    let cap = Double(option("--cap") ?? "0.25") ?? 0.25
    let source = option("--source") ?? dir.lastPathComponent

    struct Line: Decodable { let t: Double; let cam: String; let pan: Int; let tilt: Int; let zoom: Int }
    guard let text = try? String(contentsOf: dir.appendingPathComponent("ptz.jsonl"), encoding: .utf8) else {
        print("no ptz.jsonl in \(dirPath)"); exit(1)
    }
    var samples: [String: [RoomSample]] = [:]
    for line in text.split(separator: "\n") {
        guard let l = try? JSONDecoder().decode(Line.self, from: Data(line.utf8)) else { continue }
        samples[l.cam, default: []].append(RoomSample(t: l.t, position: PTZPosition(pan: l.pan, tilt: l.tilt, zoom: l.zoom)))
    }
    // frames/<time>_<address>.jpg
    var frames: [String: [Double: URL]] = [:]
    let frameDir = dir.appendingPathComponent("frames")
    for name in (try? FileManager.default.contentsOfDirectory(atPath: frameDir.path)) ?? [] where name.hasSuffix(".jpg") {
        let parts = name.dropLast(4).split(separator: "_", maxSplits: 1)
        guard parts.count == 2, let t = Double(parts[0]) else { continue }
        frames[String(parts[1]), default: [:]][t] = frameDir.appendingPathComponent(name)
    }

    var proposals: [PlaceProposal] = []
    for address in samples.keys.sorted() {
        let camera = CameraConfig(name: "Camera at \(address)", host: address)
        let times = (frames[address] ?? [:]).keys.sorted()
        let found = RoomLearner.places(from: RoomLearner.stays(samples[address] ?? []))
        print("\(address): \(samples[address]?.count ?? 0) readings, \(times.count) pictures, \(found.count) places")
        for (i, p) in found.enumerated() {
            let pictureTime = RoomLearner.pictureTime(for: p.longest, among: times)
            let url = pictureTime.flatMap { frames[address]?[$0] }
            var proposal = PlaceProposal(cameraAddress: address, position: p.position, seconds: p.seconds, visits: p.visits,
                                         name: "\(camera.name) place \(i + 1)", picture: url.flatMap { try? Data(contentsOf: $0) })
            proposal.cameraID = nil
            print(String(format: "  #%d  pan %6d tilt %5d zoom %5d  %@  picture %@", i + 1, p.position.pan, p.position.tilt,
                         p.position.zoom, proposal.timeDescription, url?.lastPathComponent ?? "none"))
            proposals.append(proposal)
        }
    }

    if args.contains("--name") {
        guard let credential = ClaudeKey.credential() else { print("no Claude key or sign-in token"); exit(1) }
        let client = ClaudeClient(credential: credential)
        var spent = 0.0
        let done = DispatchSemaphore(value: 0)
        Task {
            for i in proposals.indices {
                guard let picture = proposals[i].picture else { continue }
                guard spent < cap else { print("stopping: spent $\(spent), cap $\(cap)"); break }
                do {
                    let (answer, usage) = try await RoomNamer.ask(picture, camera: "camera at \(proposals[i].cameraAddress)", client: client)
                    spent += usage.dollars()
                    RoomNamer.apply(answer, to: &proposals[i])
                    print(String(format: "  %@ #%d → %@ (%@)%@  $%.4f", proposals[i].cameraAddress, i + 1, proposals[i].name,
                                 proposals[i].place?.rawValue ?? "-", answer.facesInSeats ? ", faces in the seats" : ", seats: \(answer.seats)", usage.dollars()))
                } catch {
                    print("  \(proposals[i].cameraAddress) #\(i + 1): \(error.localizedDescription)")
                }
            }
            print(String(format: "Claude cost $%.4f", spent))
            done.signal()
        }
        done.wait()
    }

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
        try encoder.encode(PlacesFile(source: source, places: proposals)).write(to: URL(fileURLWithPath: outPath))
        print("saved \(proposals.count) places to \(outPath)")
    } catch {
        print("couldn't save: \(error.localizedDescription)"); exit(1)
    }
}
