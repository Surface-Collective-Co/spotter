import Foundation
import SpotterCore

/// `spotter-sim learn`: learn mode run over a recording made outside Spotter (ptz.jsonl and
/// frames/<time>_<address>.jpg), with a moments file ("<unix time> <moment>" per line; "stop"
/// ends it). Prints the shot styles, the advice and both reports. Looks only; moves nothing.
func runLearn() {
    guard let dirPath = option("--recording") else {
        print("usage: spotter-sim learn --recording DIR [--moments FILE] [--hold 16] [--show-readings] [--json OUT]")
        exit(2)
    }
    let dir = URL(fileURLWithPath: dirPath)
    struct Line: Decodable { let t: Double; let cam: String; let pan: Int?; let tilt: Int?; let zoom: Int?; let onAir: Bool? }
    guard let text = try? String(contentsOf: dir.appendingPathComponent("ptz.jsonl"), encoding: .utf8) else {
        print("no ptz.jsonl in \(dirPath)"); exit(1)
    }
    var events: [LearnEvent] = []
    var stop = Double.infinity
    if let m = option("--moments"), let mt = try? String(contentsOfFile: m, encoding: .utf8) {
        for l in mt.split(separator: "\n") {
            let p = l.split(separator: " ")
            guard p.count >= 2, let t = Double(p[0]) else { continue }
            if p[1] == "stop" { stop = t } else if let mode = ServiceMode(rawValue: String(p[1])) {
                events.append(LearnEvent(t: t, kind: .mode, mode: mode))
            }
        }
    }
    var samples: [LearnSample] = []
    for line in text.split(separator: "\n") {
        guard let l = try? JSONDecoder().decode(Line.self, from: Data(line.utf8)),
              let pan = l.pan, let tilt = l.tilt, let zoom = l.zoom, l.t < stop else { continue }
        samples.append(LearnSample(t: l.t, camera: l.cam, position: PTZPosition(pan: pan, tilt: tilt, zoom: zoom), onAir: l.onAir))
    }
    samples.sort { $0.t < $1.t }
    var pictures: [String: [Double]] = [:]
    var files: [String: URL] = [:]
    let frameDir = dir.appendingPathComponent("frames")
    for name in (try? FileManager.default.contentsOfDirectory(atPath: frameDir.path)) ?? [] where name.hasSuffix(".jpg") {
        let parts = name.dropLast(4).split(separator: "_", maxSplits: 1)
        guard parts.count == 2, let t = Double(parts[0]), t < stop else { continue }
        pictures[String(parts[1]), default: []].append(t)
        files[LearnAnalyzer.key(String(parts[1]), t)] = frameDir.appendingPathComponent(name)
    }
    let cameras = Set(samples.map(\.camera)).sorted().map { LearnCamera(key: $0, name: "Camera at \($0)") }
    let info = LearnSessionInfo(kind: .recording, started: Date(timeIntervalSince1970: samples.first?.t ?? 0), cameras: cameras,
                                worshipHoldSeconds: Int(option("--hold") ?? "16") ?? 16)
    let rec = LearnRecording(info: info, samples: samples, events: events, pictures: pictures.mapValues { $0.sorted() })

    let detector = PersonDetector(poseEvery: 1)
    var readings: [String: ShotReading] = [:]
    var peopleReadings: [String: [LearnPerson]] = [:]
    let started = Date()
    for (k, url) in files.sorted(by: { $0.key < $1.key }) {
        guard let data = try? Data(contentsOf: url), let info = ShotReader.inspect(jpeg: data, detector: detector) else { continue }
        readings[k] = info.reading
        if !info.people.isEmpty { peopleReadings[k] = info.people }
        let r = info.reading
        if args.contains("--show-readings") { print(url.lastPathComponent, r.summary, String(format: "cut %.2f head %.3f people %d", r.cutTorsos ?? -1, r.headroom ?? -1, r.people)) }
    }
    print(String(format: "%d samples, %d pictures read in %.1f s", samples.count, readings.count, Date().timeIntervalSince(started)))

    let result = LearnAnalyzer.analyze(rec, readings: readings, peopleReadings: peopleReadings)
    print("\n== Shot styles")
    for s in result.styles {
        print(String(format: "%@  %@  %@  ×%d  %.0f s  pan %d tilt %d zoom %d  moments %@", s.camera, s.name, s.reading.summary,
                     s.count, s.seconds, s.position.pan, s.position.tilt, s.position.zoom, s.moments.map(\.rawValue).joined(separator: ",")))
    }
    print("\n== Move styles")
    for m in result.moveStyles { print("\(m.camera)  \(m.name)  ×\(m.count)  \(Int(m.seconds)) s") }
    print("\n== Action hotspots, bounds, defaults & speeds")
    for cam in result.info.cameras {
        for h in result.actionHotspots.filter({ $0.camera == cam.key }) {
            print(String(format: "  %@ hotspot: pan %d tilt %d zoom %d span %d roam %.1f (%.0f s)",
                         cam.key, h.pan, h.tilt, h.typicalZoom, h.panSpan, h.roamBodyHeights, h.seconds))
        }
        if let b = result.bounds[cam.key] {
            print("  \(cam.key) bounds: pan \(b.workingPanMin)...\(b.workingPanMax), tilt \(b.workingTiltMin)...\(b.workingTiltMax), zoom \(b.workingZoomMin)...\(b.workingZoomMax)"
                  + (b.inferredStage.map { ", stage \($0.panLeft)...\($0.panRight) floor \($0.tiltFloor)" } ?? ""))
        }
        if let d = result.defaults.first(where: { $0.camera == cam.key && $0.mode == nil }) {
            print(String(format: "  %@ default return: pan %d tilt %d zoom %d (%d visits, conf %.2f)",
                         cam.key, d.position.pan, d.position.tilt, d.position.zoom, d.visits, d.confidence))
        }
        if let mp = result.motionProfiles[cam.key] {
            print(String(format: "  %@ speeds: onAir %.2f widths/s, offAir %.2f widths/s, points %d",
                         cam.key, mp.onAir?.medianWidthsPerSecond ?? 0, mp.offAir?.medianWidthsPerSecond ?? 0, mp.atPoints.count))
        }
    }
    print("\n== Moves: \(result.moves.count); peak °/s median by moment")
    for mode in ServiceMode.allCases {
        let ms = result.moves.filter { $0.mode == mode && $0.seconds >= 1.5 }
        guard !ms.isEmpty else { continue }
        let peaks = ms.map(\.peakDegreesPerSecond).sorted(), widths = ms.map(\.peakWidthsPerSecond).sorted()
        print(String(format: "  %@: %d moves, median peak %.1f °/s, %.2f widths/s, eased %d", mode.rawValue, ms.count,
                     peaks[peaks.count / 2], widths[widths.count / 2], ms.filter(\.eased).count))
    }
    print("\n== Framing advice")
    for a in result.framing { print("\(a.camera) \(a.mode.rawValue): \(a.size.shortName) \(a.framing.headroom.rawValue) \(a.framing.placement.rawValue) (\(a.count) shots, \(Int(a.seconds)) s)") }
    print("worship hold: \(result.worshipHold.map(String.init) ?? "unknown")")
    let report = LearnReport.make(result)
    print("\n== Direct report\n" + report.direct)
    print("\n== Coaching report\n" + report.coaching)
    if let out = option("--json") {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? e.encode(result).write(to: URL(fileURLWithPath: out))
    }
}
