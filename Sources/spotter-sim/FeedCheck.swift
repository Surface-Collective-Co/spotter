import CoreImage
import Foundation
import SpotterCore

/// spotter-sim feed-check FRAMES_DIR
/// Checks the program-feed matcher on a recording's camera pictures (frames/<time>_<camera>.jpg):
/// each picture plays the program feed, with lyrics drawn over its bottom third and its colour
/// changed a little, and the matcher has to say which camera it came from. Looks only.
func runFeedCheck() {
    guard args.count >= 2 else { print("usage: spotter-sim feed-check FRAMES_DIR"); exit(2) }
    let dir = URL(fileURLWithPath: args[1])
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".jpg") }.sorted()
    var byCamera: [String: [(t: Double, thumb: Thumb, image: CIImage)]] = [:]
    for n in names {
        let parts = n.dropLast(4).split(separator: "_", maxSplits: 1)
        guard parts.count == 2, let t = Double(parts[0]), let img = CIImage(contentsOf: dir.appendingPathComponent(n)),
              let th = Thumb(img) else { continue }
        byCamera[String(parts[1]), default: []].append((t, th, img))
    }
    let cams = byCamera.keys.sorted()
    let ids = Dictionary(uniqueKeysWithValues: cams.map { ($0, UUID()) })
    print("cameras: \(cams.map { "\($0) (\(byCamera[$0]!.count))" }.joined(separator: ", "))")

    // The program feed's version of a picture: lyrics over the bottom third, a little brighter and flatter.
    func programVersion(_ img: CIImage) -> Thumb? {
        let e = img.extent
        let band = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.6))
            .cropped(to: CGRect(x: e.minX, y: e.minY + e.height * 0.05, width: e.width, height: e.height * 0.28))
        var text = CIImage.empty()
        for line in 0..<2 {
            for word in 0..<7 {
                let r = CGRect(x: e.minX + e.width * (0.12 + Double(word) * 0.11), y: e.minY + e.height * (0.1 + Double(line) * 0.1),
                               width: e.width * 0.08, height: e.height * 0.05)
                text = CIImage(color: .white).cropped(to: r).composited(over: text)
            }
        }
        let graded = img.applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: 0.04, kCIInputContrastKey: 0.9])
        return Thumb(text.composited(over: band.composited(over: graded)).cropped(to: e))
    }

    let env = ProcessInfo.processInfo.environment
    for (label, gap) in [("same moment", 0), ("15 s later (camera may have moved)", 1)] {
        var right = 0, wrong = 0, unsure = 0, other = 0
        var rightScores: [Double] = [], wrongScores: [Double] = []
        for cam in cams {
            let shots = byCamera[cam]!
            for i in 0..<(shots.count - gap) {
                let t = shots[i].t
                guard let prog = programVersion(shots[i + gap].image) else { continue }
                var m = ProgramMatcher()
                if let v = env["RANK"].flatMap(Double.init) { m.cellRank = v }
                if let v = env["MATCH"].flatMap(Double.init) { m.matchScore = v }
                if let v = env["OTHER"].flatMap(Double.init) { m.otherScore = v }
                if let v = env["MARGIN"].flatMap(Double.init) { m.margin = v }
                for c in cams {
                    // Each camera's picture nearest this moment.
                    guard let near = byCamera[c]!.min(by: { abs($0.t - t) < abs($1.t - t) }), abs(near.t - t) < 10 else { continue }
                    m.addCamera(ids[c]!, near.thumb, at: 0)
                }
                m.judge(program: prog, at: 0)
                let r = m.lastReading
                if r == .camera(ids[cam]!) { right += 1 } else if case .camera = r { wrong += 1 } else if r == .unsure { unsure += 1 } else { other += 1 }
                for (id, s) in m.scores { if id == ids[cam]! { rightScores.append(s) } else { wrongScores.append(s) } }
            }
        }
        func pct(_ v: [Double], _ p: Double) -> String { v.isEmpty ? "-" : String(format: "%.2f", v.sorted()[min(v.count - 1, Int(Double(v.count) * p))]) }
        print("\(label): right \(right), WRONG \(wrong), unsure \(unsure), said other \(other)")
        print("  right camera's score: 10% \(pct(rightScores, 0.1)), median \(pct(rightScores, 0.5)); other cameras': median \(pct(wrongScores, 0.5)), 90% \(pct(wrongScores, 0.9)), 99% \(pct(wrongScores, 0.99))")
    }

    // Slides: words on a plain dark background, and words on an unrelated photo (a picture from
    // another moment, flipped). None of the cameras should be named.
    var said: [String: Int] = [:]
    for cam in cams {
        for (i, shot) in byCamera[cam]!.enumerated() where i % 3 == 0 {
            var m = ProgramMatcher()
            for c in cams {
                guard let near = byCamera[c]!.min(by: { abs($0.t - shot.t) < abs($1.t - shot.t) }) else { continue }
                m.addCamera(ids[c]!, near.thumb, at: 0)
            }
            let e = shot.image.extent
            let other = byCamera[cam]![(i + byCamera[cam]!.count / 2) % byCamera[cam]!.count].image
            let photo = other.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -e.width, y: 0))
                .applyingGaussianBlur(sigma: 8).cropped(to: e)
            for background in [CIImage(color: CIColor(red: 0.08, green: 0.1, blue: 0.25)).cropped(to: e), photo] {
                var words = CIImage.empty()
                for line in 0..<4 {
                    for word in 0..<5 {
                        let r = CGRect(x: e.width * (0.2 + Double(word) * 0.13), y: e.height * (0.3 + Double(line) * 0.12),
                                       width: e.width * 0.1, height: e.height * 0.06)
                        words = CIImage(color: .white).cropped(to: r).composited(over: words)
                    }
                }
                guard let th = Thumb(words.composited(over: background)) else { continue }
                m.judge(program: th, at: 0)
                let key: String
                switch m.lastReading {
                case .camera: key = "WRONG (named a camera)"
                case .other: key = "other"
                case .unsure: key = "unsure"
                case .black: key = "black"
                }
                said[key, default: 0] += 1
            }
        }
    }
    print("slides: \(said.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
}

/// spotter-sim feed-input [INPUT_NAME] [SECONDS] [FORMAT]
/// Watches one of this Mac's video inputs the way the program feed does and prints what happened,
/// so a DeckLink that gives no picture can be looked into without the app. FORMAT ("1080i59.94")
/// asks for exactly that format. With SPOTTER_DECKLINK_FRAMEWORK set to a pretend driver built by
/// scripts/fake-decklink.sh, it tests the direct DeckLink connection on a Mac with no card.
func runFeedInput() {
    let args = Array(CommandLine.arguments.dropFirst())
    if let fake = ProcessInfo.processInfo.environment["SPOTTER_DECKLINK_FRAMEWORK"] { ProgramFeedSource.useDeckLinkDriver(at: fake) }
    guard args.count >= 2 else {
        print("usage: spotter-sim feed-input INPUT_NAME [SECONDS] [FORMAT]\ninputs: \(ProgramFeedSource.availableInputs().joined(separator: ", "))")
        exit(2)
    }
    let seconds = args.count >= 3 ? Double(args[2]) ?? 20 : 20
    let format = args.count >= 4 ? args[3] : ""
    print("formats: \(ProgramFeedSource.formatChoices(for: args[1]).joined(separator: ", "))")
    let source = ProgramFeedSource(inputName: args[1], format: format)
    var frames = 0
    var size = ""
    source.onFrame = { pb in frames += 1; size = "\(CVPixelBufferGetWidth(pb))x\(CVPixelBufferGetHeight(pb))" }
    source.start()
    var printed = 0, lastStatus = ""
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let d = source.details
        for line in d.dropFirst(printed) { print("  \(line)") }
        printed = d.count
        if source.status != lastStatus { lastStatus = source.status; print("status: \(lastStatus)") }
    }
    source.stop()
    print("pictures: \(frames)\(size.isEmpty ? "" : " at \(size)")")
    exit(frames > 0 ? 0 : 1)
}
