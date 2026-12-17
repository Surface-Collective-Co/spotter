import AVFoundation
import CoreImage
import Foundation
import Network
import SpotterCore

// spotter-sim: pretend hardware for testing Spotter without the church's cameras.
//
//   spotter-sim camera   --visca-port 52381 --rtsp rtsp://127.0.0.1:8554/cam1 [--video clip.mp4]
//       A pretend Marshall camera: answers VISCA over IP and publishes video (through
//       ffmpeg to an RTSP server such as mediamtx). The picture is a crop of a wide
//       virtual stage, so pan/tilt/zoom really changes what you see.
//       Other makes: --make avipas, --make avipas2000, or --make canon [--control-port 8080]
//       [--login name:password]. `watch` takes the same options.
//   spotter-sim switcher --port 7788 --tally-to 127.0.0.1:5727 [--inputs 4]
//       A pretend Ross Carbonite: accepts RossTalk and sends TSL 3.1 tally.
//   spotter-sim atem --port 9910 [--inputs 4] [--lyrics-key 1] [--lose-every 5]
//       A pretend Blackmagic ATEM. --panel-spoils 10 changes the lyrics settings after 10 seconds, the
//       way someone at its panel might; --panel-lyrics 12 turns lyrics on and --panel-lyrics-off 20 off.
//       It records and streams too (--no-recorder for one that can't): --minutes 120, --speed 60, --no-disk,
//       --panel-stops 30, --stream-drops 30 and --stream-back 60.
//       --silent 20 mutes its sound after 20 seconds, --sound-back 40 brings it back; --no-levels never tells its levels.
//   spotter-sim hyperdeck --port 9993 [--minutes 120,60] [--speed 60]
//       A pretend Blackmagic HyperDeck with room for that many minutes on each disk, filling up that many
//       times faster than real. What can go wrong: --no-disk, --remote-off, --full, --ignores-record, and
//       after so many seconds --panel-stops, --no-picture, --disk-out or --unplug.
//   spotter-sim encoder --port 9977
//       A pretend Blackmagic Web Presenter that streams nowhere. --ignores-start, and after so many seconds
//       --panel-ends, --stream-drops, --stream-back or --slow-internet.
//   spotter-sim blackmagic --port 8081
//       A pretend Blackmagic studio camera: color, brightness and focus, and no picture. --cinema, --older,
//       --manual-lens, --off (its web media manager).
//   spotter-sim watch    --rtsp URL --visca-port N [--seconds 20]
//       Runs Spotter's own follow logic headless against a camera and prints how well it framed.
//   spotter-sim detect   image.jpg
//       Prints the people Spotter finds in a picture.
//   spotter-sim play-move --host IP --from pan,tilt,zoom --to pan,tilt,zoom --seconds 10
//       Plays one Move on a real camera and prints planned vs actual position, then puts the
//       camera back where it was. Only with nobody using the camera.
//   spotter-sim learn-room --recording DIR --out places.json [--name] [--cap 0.25] [--source TEXT]
//   spotter-sim learn --recording DIR [--moments FILE] [--hold 16] [--show-readings] [--json OUT]
//       Learn mode over a recording: shot styles, advice and both reports. Looks only.
//   spotter-sim survey-find PICTURE.jpg [--model claude-haiku-5-5] [--effort low]
//       Finds the places each camera stayed on in a recording (ptz.jsonl with t/cam/pan/tilt/zoom,
//       and frames/<time>_<camera address>.jpg) and saves them for Setup → Room → Import places.
//       --name asks Claude what each place shows (key from the keychain, ANTHROPIC_API_KEY or
//       ANTHROPIC_AUTH_TOKEN). Looks only; moves nothing.

setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

switch args.first {
case "camera": runCamera()
case "switcher": runSwitcher()
case "atem": runAtem()
case "hyperdeck": runHyperDeck()
case "encoder": runEncoder()
case "blackmagic": runBlackmagicCamera()
case "watch": runWatch()
case "detect": runDetect()
case "play-move": runPlayMove()
case "learn-room": runLearnRoom()
case "learn": runLearn()
case "survey-find": await runSurveyFind()
case "feed-check": runFeedCheck()
case "feed-input": runFeedInput()
default:
    print("usage: spotter-sim camera|switcher|atem|hyperdeck|encoder|blackmagic|watch|detect … (see the top of main.swift)")
    exit(2)
}

// MARK: - Pretend camera

func runCamera() {
    let viscaPort = UInt16(option("--visca-port") ?? "52381") ?? 52381
    let rtsp = option("--rtsp") ?? "rtsp://127.0.0.1:8554/cam1"
    let fps = Double(option("--fps") ?? "25") ?? 25
    let walk = Double(option("--walk-seconds") ?? "16") ?? 16
    let width = 1280, height = 720

    let head = VirtualPTZ(wideFactor: 2.5, maxZoomFactor: 3, maxPanRate: 0.35)
    let make = CameraMake(rawValue: option("--make") ?? "marshall") ?? .marshall
    let visca = FakeViscaCamera(head: head, make: make)
    let canon = make == .canon ? FakeCanonCamera(head: head, login: option("--login").flatMap {
        let p = $0.split(separator: ":", maxSplits: 1).map(String.init)
        return p.count == 2 ? (p[0], p[1]) : nil
    }) : nil
    if let canon {
        let port = UInt16(option("--control-port") ?? "8080") ?? 8080
        canon.start(port: port)
        print("Canon control on http://127.0.0.1:\(port)")
    } else {
        do { try visca.start(port: viscaPort) } catch { print("can't open VISCA port \(viscaPort): \(error)"); exit(1) }
        print("VISCA listening on UDP \(visca.port)")
    }

    let source = ClipSource(path: option("--video"))
    let canvas = CGRect(x: 0, y: 0, width: Double(width) * 2.5, height: Double(height) * 2.5)
    let cropper = FrameCropper(width: width, height: height)

    let ffmpeg = Process()
    ffmpeg.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
    ffmpeg.arguments = ["-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgra", "-s", "\(width)x\(height)",
                        "-r", "\(Int(fps))", "-i", "-", "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency",
                        "-g", "\(Int(fps))", "-bf", "0", "-pix_fmt", "yuv420p", "-f", "rtsp", "-rtsp_transport", "tcp", rtsp]
    let pipe = Pipe()
    ffmpeg.standardInput = pipe
    do { try ffmpeg.run() } catch { print("can't start ffmpeg: \(error)"); exit(1) }
    print("Publishing video to \(rtsp)")

    let start = Date()
    var lastLog = Date()
    var frame = 0
    while ffmpeg.isRunning {
        let t = Date().timeIntervalSince(start)
        if let canon { canon.advance(1 / fps) } else { head.advance(1 / fps) }
        // The "person" walks slowly across the stage and back.
        let phase = (1 - cos(2 * .pi * t / walk)) / 2
        let person = source.image(at: t)
        let px = phase * (canvas.width - person.extent.width)
        let stage = person.transformed(by: CGAffineTransform(translationX: px, y: (canvas.height - person.extent.height) / 2))
            .composited(over: CIImage(color: CIColor(red: 0.05, green: 0.05, blue: 0.08)).cropped(to: canvas))
        if let out = cropper.crop(head.picture.shown(stage), to: head.cropRect) {
            CVPixelBufferLockBaseAddress(out, .readOnly)
            let base = CVPixelBufferGetBaseAddress(out)!
            let bpr = CVPixelBufferGetBytesPerRow(out)
            var data = Data(capacity: width * height * 4)
            for row in 0..<height { data.append(base.advanced(by: row * bpr).assumingMemoryBound(to: UInt8.self), count: width * 4) }
            CVPixelBufferUnlockBaseAddress(out, .readOnly)
            pipe.fileHandleForWriting.write(data)
        }
        frame += 1
        if Date().timeIntervalSince(lastLog) > 2 {
            lastLog = Date()
            let p = head.position
            let personCenter = (px + person.extent.width / 2) / canvas.width
            print(String(format: "t=%5.1fs head pan=%6d tilt=%5d zoom=%5d  person at %.2f of stage  view %.2f…%.2f",
                         t, p.pan, p.tilt, p.zoom, personCenter, head.cropRect.minX, head.cropRect.maxX))
        }
        let next = start.addingTimeInterval(Double(frame) / fps)
        let wait = next.timeIntervalSinceNow
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
    }
}

/// Frames from a video file (looped), or a plain placeholder if none is given.
final class ClipSource {
    private var frames: [CIImage] = []
    private var fps = 25.0

    init(path: String?) {
        guard let path else { return }
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let sem = DispatchSemaphore(value: 0)
        var track: AVAssetTrack?
        Task {
            track = try? await asset.loadTracks(withMediaType: .video).first
            if let t = track, let r = try? await t.load(.nominalFrameRate), r > 0 { fps = Double(r) }
            sem.signal()
        }
        sem.wait()
        guard let track, let reader = try? AVAssetReader(asset: asset) else { print("can't read \(path)"); return }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(out)
        reader.startReading()
        // Keep it light: every second frame, at most 20 seconds.
        var i = 0
        while let s = out.copyNextSampleBuffer(), frames.count < Int(fps * 10) {
            defer { i += 1 }
            guard i % 2 == 0, let pb = CMSampleBufferGetImageBuffer(s) else { continue }
            // Copy into a CGImage-backed CIImage so the buffer can be released.
            let img = CIImage(cvPixelBuffer: pb)
            if let cg = CIContext().createCGImage(img, from: img.extent) { frames.append(CIImage(cgImage: cg)) }
        }
        fps /= 2
        print("Loaded \(frames.count) frames from \(path)")
    }

    func image(at t: Double) -> CIImage {
        guard !frames.isEmpty else {
            return CIImage(color: CIColor(red: 0.8, green: 0.6, blue: 0.4)).cropped(to: CGRect(x: 0, y: 0, width: 300, height: 700))
        }
        return frames[Int(t * fps) % frames.count]
    }
}

// MARK: - Pretend switcher

func runSwitcher() {
    setvbuf(stdout, nil, _IOLBF, 0)  // each line straight away, also into a file
    let port = UInt16(option("--port") ?? "7788") ?? 7788
    let inputs = Int(option("--inputs") ?? "4") ?? 4
    let tallyTo = (option("--tally-to") ?? "127.0.0.1:5727").split(separator: ":")
    let tally = NWConnection(host: NWEndpoint.Host(String(tallyTo[0])), port: NWEndpoint.Port(String(tallyTo[1]))!, using: .udp)
    tally.start(queue: .global())
    var program = 1, preview = 2
    // Key 1 starts out wrong, the way a volunteer might leave it.
    let lyrics = Int(option("--lyrics-input") ?? "4") ?? 4
    var keySource = lyrics, keyMode = "ADDITIVE", keyOn = false
    let lock = NSLock()

    func sendTally() {
        let (pgm, pvw, key) = lock.withLock { (program, preview, keyOn ? keySource : 0) }
        for i in 1...inputs {
            let e = TallyEntry(address: i, program: i == pgm || i == key, preview: i == pvw, label: "IN \(i)")
            tally.send(content: Data(TSL31.encode(e)), completion: .contentProcessed { _ in })
        }
    }

    func handle(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        lock.withLock {
            switch parts.first {
            case "XPT":
                let f = parts.count > 1 ? parts[1].split(separator: ":").map(String.init) : []
                if f.count >= 5, f[3] == "IN", let n = Int(f[4]) {
                    if f[2] == "PST" { preview = n } else if f[2] == "PGM" { program = n }
                }
                if f.count == 6, f[2] == "KEY", f[3] == "1", f[4] == "IN", let n = Int(f[5]) {
                    if n != keySource { keyMode = "NORMAL" }
                    keySource = n
                }
            case "KEYMODE":
                let f = (parts.count > 1 ? parts[1] : "").split(separator: ":").map(String.init)
                if f.count == 4, f[2] == "1" { keyMode = f[3] }
            case "KEYAUTOON" where parts.last?.hasSuffix(":1") == true: keyOn = true
            case "KEYAUTOOFF" where parts.last?.hasSuffix(":1") == true: keyOn = false
            case "MECUT", "MEAUTO":
                swap(&program, &preview)
            default: break
            }
            print("RossTalk: \(line)   → program IN:\(program), preview IN:\(preview), key 1 \(keyOn ? "ON" : "off") IN:\(keySource) \(keyMode)")
        }
        sendTally()
    }

    let listener = try! NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
    listener.newConnectionHandler = { c in
        c.start(queue: .global())
        var buffer = ""
        func read() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, done, _ in
                if let data { buffer += String(decoding: data, as: UTF8.self) }
                while let r = buffer.range(of: "\r\n") {
                    handle(String(buffer[..<r.lowerBound]))
                    buffer.removeSubrange(..<r.upperBound)
                }
                if !done { read() }
            }
        }
        read()
    }
    listener.start(queue: .global())
    print("Pretend Ross switcher: RossTalk on TCP \(port), tally to \(tallyTo.joined(separator: ":"))")
    Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in sendTally() }
    // --panel-lyrics 10: after 10 seconds someone at the panel turns lyrics on, with the wrong blend.
    if let wait = option("--panel-lyrics").flatMap(Double.init) {
        Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { _ in
            lock.withLock { keyMode = "ADDITIVE"; keyOn = true }
            print("Panel: lyrics on, key 1 ADDITIVE")
            sendTally()
        }
    }
    RunLoop.main.run()
}

// MARK: - Headless follow check

func runWatch() {
    guard let rtsp = option("--rtsp"), let url = RTSPURL(rtsp) else { print("need --rtsp"); exit(2) }
    let viscaPort = UInt16(option("--visca-port") ?? "52381") ?? 52381
    let seconds = Double(option("--seconds") ?? "20") ?? 20
    let video = RTSPVideoSource(url: url)
    var cfg = CameraConfig(name: "Sim", host: url.host == "localhost" ? "127.0.0.1" : url.host)
    cfg.use(CameraMake(rawValue: option("--make") ?? "marshall") ?? .marshall)
    cfg.viscaPort = cfg.make == .canon ? Int(option("--control-port") ?? "8080") ?? 8080 : Int(viscaPort)
    let login = (option("--login") ?? "").split(separator: ":", maxSplits: 1).map(String.init)
    cfg.username = login.first ?? ""
    let ptz = cfg.makePTZ(password: login.count == 2 ? login[1] : "")
    let op = CameraOperator(config: cfg, ptz: ptz, video: video)
    op.setJob(.follow(ShotSize(rawValue: option("--size") ?? "medium") ?? .medium))
    var frames = 0
    let counter = NSLock()
    let original = video.onFrame
    video.onFrame = { pb in counter.withLock { frames += 1 }; original?(pb) }
    op.start()
    let begin = Date()
    var samples: [Double] = []
    var seenPerson = 0, checks = 0
    while Date().timeIntervalSince(begin) < seconds {
        Thread.sleep(forTimeInterval: 1)
        let s = op.snapshot()
        checks += 1
        let target = s.tracks.first { $0.id == s.status.targetID }
        if let target {
            seenPerson += 1
            if Date().timeIntervalSince(begin) > 5 { samples.append(abs(target.box.midX - 0.5)) }
        }
        let pos = s.position.map { "pan \($0.pan) zoom \($0.zoom)" } ?? "position ?"
        print(String(format: "%4.0fs  video: %@  frames: %d  people: %d  %@  [%@]",
                     Date().timeIntervalSince(begin), s.videoStatus, counter.withLock { frames }, s.tracks.count, s.status.text, pos))
    }
    op.stop()
    let avg = samples.isEmpty ? 1 : samples.reduce(0, +) / Double(samples.count)
    print(String(format: "RESULT frames=%d personSeen=%d/%d averageOffCentre=%.3f", frames, seenPerson, checks, avg))
    exit(frames > 0 && seenPerson > checks / 2 && avg < 0.2 ? 0 : 1)
}

// MARK: - Detection check

func runDetect() {
    guard args.count > 1, let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { print("usage: spotter-sim detect image.jpg"); exit(2) }
    let found = PersonDetector().detect(in: img)
    print("found \(found.count) people")
    for d in found {
        print(String(format: "  box x=%.2f y=%.2f w=%.2f h=%.2f confidence=%.2f",
                     d.box.minX, d.box.minY, d.box.width, d.box.height, d.confidence))
    }
    exit(found.isEmpty ? 1 : 0)
}


// MARK: - Play one move on a real camera

func runPlayMove() {
    func position(_ text: String?) -> PTZPosition? {
        guard let parts = text?.split(separator: ",").compactMap({ Int($0) }), parts.count == 3 else { return nil }
        return PTZPosition(pan: parts[0], tilt: parts[1], zoom: parts[2])
    }
    guard let host = option("--host"), let from = position(option("--from")), let to = position(option("--to")) else {
        print("usage: spotter-sim play-move --host IP --from pan,tilt,zoom --to pan,tilt,zoom [--seconds 10]")
        exit(2)
    }
    let seconds = Double(option("--seconds") ?? "10") ?? 10
    let done = DispatchSemaphore(value: 0)
    Task {
        let ptz = ViscaPTZ(client: ViscaClient(host: host))
        let profile = ptz.profile
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        func read() async -> PTZPosition? { try? await ptz.client.position() }
        func settle(_ target: PTZPosition) async {
            await ptz.move(to: target, speed: 0.6)
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if let p = await read(), p.isNear(target) { return }
            }
        }
        guard let home = await read() else { print("camera didn't answer"); done.signal(); return }
        print("home \(home); going to the start")
        await settle(from)
        let plan = MovePlan(from: from, to: to, seconds: seconds, profile: profile)
        print(String(format: "playing: asked %.1f s, plan %.1f s", seconds, plan.seconds))
        let t0 = now()
        var player = MovePlayer(plan: plan, profile: profile, startedAt: t0)
        var reading: (value: PTZPosition, at: Double)?
        var lastRead = 0.0, lastPrint = -1.0
        var finishedAt: Double?
        var failed = false
        while now() - t0 < plan.seconds + 8 {
            if now() - lastRead >= 0.15 {
                let asked = now()
                if let p = await read() { reading = (p, asked) }
                lastRead = asked
            }
            let t = now()
            switch player.step(now: t, reading: reading) {
            case let .drive(pan, tilt, zoom):
                await ptz.driveLevels(pan: pan, tilt: tilt, zoom: zoom)
                if t - t0 - lastPrint >= 0.5, let r = reading {
                    lastPrint = t - t0
                    let want = plan.planned(at: t - t0).position.map { Int($0) }
                    print(String(format: "%5.1fs", t - t0), "levels", [pan, tilt, zoom], "at", [r.value.pan, r.value.tilt, r.value.zoom], "planned", want)
                }
            case .finished:
                finishedAt = t - t0
            case .failed:
                print("gave up")
                failed = true
            }
            if finishedAt != nil || failed { break }
            try? await Task.sleep(nanoseconds: 66_000_000)
        }
        await ptz.stopAll()
        try? await Task.sleep(nanoseconds: 500_000_000)
        let end = await read()
        print("finished after \(finishedAt.map { String(format: "%.1f s", $0) } ?? "-"), ended at \(end.map { "\($0)" } ?? "?") (target \(to))")
        await settle(home)
        print("back home at \(await read().map { "\($0)" } ?? "?")")
        done.signal()
    }
    done.wait()
}
