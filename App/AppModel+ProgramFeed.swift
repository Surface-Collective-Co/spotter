import CoreVideo
import Foundation
import SpotterCore

/// Watching the switcher's program output (Setup → Switcher → Program feed): which camera is
/// on the screen when the switcher sends no tally, a warning if the feed goes black or freezes,
/// and a log of cuts to learn from.
extension AppModel {
    var programFeed: ProgramFeedConfig { settings.programFeed }

    func restartProgramFeed() {
        programSource?.stop()
        programSource = nil
        programWatcher = nil
        programFrame = nil
        programReading = .unsure
        programFrozen = false
        onAir.clearFeed()
        let c = settings.programFeed
        if Self.testProgram != nil {
            // Testing: the program feed is played by the cameras themselves, in turn.
            programWatcher = ProgramWatcher()
            programFeedStatus = "Test program feed"
            return
        }
        guard c.enabled, !c.input.isEmpty else {
            programFeedStatus = nil
            return
        }
        let watcher = ProgramWatcher()
        let source = ProgramFeedSource(inputName: c.input, format: c.format)
        source.onFrame = { [weak watcher] frame in watcher?.setProgram(frame) }
        programWatcher = watcher
        programSource = source
        programFeedStatus = "Starting \(c.input)…"
        programFeedDetails = []
        programStartedAt = Date()
        source.start()
        record("Watching the program feed on \(c.input)\(c.format.isEmpty ? "" : " as \(c.format)")")
    }

    /// Four times a second, from the refresh.
    func tickProgramFeed() {
        guard let watcher = programWatcher else { return }
        if let source = programSource {
            let details = source.details
            if details != programFeedDetails {
                for line in details where !programFeedDetails.contains(line) { record("Program feed: \(line)") }
                programFeedDetails = details
            }
            let status = source.status
            if status != programFeedStatus {
                programFeedStatus = status
                // Problems go in the log, so they can be looked at after a service.
                if !source.isLive && !status.hasPrefix("Starting") && status != "Not started" { record("Program feed: \(status)") }
                if source.isLive { record("Program feed: picture coming in") }
            }
        } else if let test = Self.testProgram {
            // Each named camera's picture is the program for `seconds`, then the next; "-" is slides.
            let slot = Int(Date().timeIntervalSince1970 / test.seconds) % test.names.count
            let name = test.names[slot]
            if let cam = settings.cameras.first(where: { $0.name == name }), let f = snapshots[cam.id]?.frame {
                watcher.setProgram(f)
            } else if let f = Self.testSlide {
                watcher.setProgram(f)
            }
        }
        programFrame = watcher.programFrame
        var frames: [UUID: CVPixelBuffer] = [:]
        for c in settings.cameras { if let f = snapshots[c.id]?.frame { frames[c.id] = f } }
        watcher.tick(cameras: frames) { [weak self] result in
            MainActor.assumeIsolated { self?.programResult(result) }
        }
    }

    private func programResult(_ r: ProgramWatcher.Result) {
        guard programWatcher != nil else { return }
        if Self.testProgram != nil {
            let scores = r.scores.map { "\(camera($0.key)?.name ?? "?") \(String(format: "%.2f", $0.value))" }.sorted().joined(separator: ", ")
            FileHandle.standardError.write(Data("program: \(r.onAir) brightness \(String(format: "%.2f", r.brightness)) scores \(scores)\n".utf8))
        }
        let before = programReading
        programReading = r.onAir
        switch r.onAir {
        case .camera(let id): onAir.setFeed(known: true, input: camera(id)?.switcherInput)
        case .other, .black: onAir.setFeed(known: true, input: nil)
        case .unsure: onAir.clearFeed()
        }
        // (Not in its first seconds: a feed often starts with a few black pictures.)
        if r.onAir == .black && before != .black && Date().timeIntervalSince(programStartedAt) > 5 {
            record("The program feed went black")
        }
        if r.frozen && !programFrozen { record("The program feed seems frozen: the picture stopped changing") }
        programFrozen = r.frozen
        logProgram(cut: r.onAir != before)
    }

    /// Cuts as they happen, and while a camera stays live, where it's pointed whenever that has
    /// changed (at most every 5 seconds). Nothing while the screen stays the same.
    private func logProgram(cut: Bool) {
        let now = Date().timeIntervalSince1970
        let mode = settings.mode.rawValue
        var entry: ProgramLogEntry
        switch programReading {
        case .camera(let id):
            let p = snapshots[id]?.position
            guard cut || (now - programLogAt >= 5 && p != nil && p != programLoggedPosition) else { return }
            programLoggedPosition = p
            entry = ProgramLogEntry(t: now, onAir: "camera", camera: camera(id)?.name, mode: mode, position: p, cut: cut)
        case .other, .black, .unsure:
            guard cut else { return }
            programLoggedPosition = nil
            entry = ProgramLogEntry(t: now, onAir: programReading == .other ? "other" : programReading == .black ? "black" : "unsure",
                                    mode: mode, cut: true)
        }
        programLogAt = now
        programLog.add(entry)
    }

    /// Plain words for what the program feed shows ("Camera 2", "something else (slides, video)").
    var programDescription: String? {
        guard programWatcher != nil else { return nil }
        if programFrozen { return "the program feed seems frozen" }
        switch programReading {
        case .camera(let id): return camera(id)?.name ?? "a camera"
        case .other: return "something else (slides, video)"
        case .black: return "black"
        case .unsure: return programFrame == nil ? (programFeedStatus ?? "no program picture") : "can't tell"
        }
    }

    var programProblem: Bool { programFrozen || programReading == .black }

    /// SPOTTER_TEST_PROGRAM="Camera 1,Camera 2,-@6": the program feed shows each camera (or "-",
    /// a plain slide) for 6 seconds in turn. For testing without a switcher.
    static let testProgram: (names: [String], seconds: Double)? = {
        guard let v = ProcessInfo.processInfo.environment["SPOTTER_TEST_PROGRAM"], !v.isEmpty else { return nil }
        let parts = v.split(separator: "@")
        let names = parts[0].split(separator: ",").map { String($0) }
        return names.isEmpty ? nil : (names, parts.count > 1 ? Double(parts[1]) ?? 6 : 6)
    }()

    static let testSlide: CVPixelBuffer? = {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &pb)
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        if let base = CVPixelBufferGetBaseAddress(pb) {
            let row = CVPixelBufferGetBytesPerRow(pb)
            let p = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<360 {
                for x in 0..<640 {
                    // Dark blue with a few white "words".
                    let word = (y / 30) % 3 == 1 && (x / 40) % 2 == 0 && x > 80 && x < 560 && y > 60 && y < 300
                    let o = y * row + x * 4
                    p[o] = word ? 255 : 90; p[o + 1] = word ? 255 : 30; p[o + 2] = word ? 255 : 20; p[o + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        return pb
    }()
}
