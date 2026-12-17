import AppKit
import CoreVideo
import SpotterCore
import SwiftUI

/// Shows a decoded camera picture by handing its IOSurface straight to Core Animation.
struct VideoLayerView: NSViewRepresentable {
    let frame: CVPixelBuffer?

    /// Lets clicks pass through to the SwiftUI button or overlay on top.
    final class PassThroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView {
        let v = PassThroughView()
        v.wantsLayer = true
        v.layer?.contentsGravity = .resizeAspect
        v.layer?.backgroundColor = NSColor.black.cgColor
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        guard let frame, let surface = CVPixelBufferGetIOSurface(frame)?.takeUnretainedValue() else {
            v.layer?.contents = nil
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        v.layer?.contents = surface
        CATransaction.commit()
    }
}

struct CameraTile: View {
    @Environment(AppModel.self) private var model
    let camera: CameraConfig
    /// Open this camera's own page.
    var open: () -> Void = {}
    @State private var showNudge = false
    @State private var showGuides = false

    /// Height of everything in a tile apart from the picture, used to size tiles to the window.
    static let chrome: Double = 132

    var body: some View {
        let snap = model.snapshots[camera.id]
        let job = model.job(mode: model.mode, camera: camera)
        let onAir = snap?.onAir == true
        let next = !onAir && camera.switcherInput.map { model.isOnPreview(RossTalk.input($0)) } == true
        let suggested = !onAir && !next && camera.switcherInput.map { $0 == model.suggestedInput } == true
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(camera.name).font(.headline)
                if onAir { CameraBadge("ON AIR", Palette.onAir) }
                else if next { CameraBadge("NEXT", Palette.preview) }
                else if suggested { CameraBadge("SUGGESTED", Palette.accent, textColor: .black) }
                Spacer(minLength: 4)
                Text(camera.turns ? camera.label(for: job) : "Pointed by hand").font(.caption).foregroundStyle(Palette.muted).lineLimit(1)
                Button {
                    showGuides.toggle()
                } label: {
                    Image(systemName: showGuides ? "grid.circle.fill" : "grid.circle")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(showGuides ? Palette.accent : Palette.muted)
                .help("Show or hide framing guides")
                if model.focusByHand.contains(camera.id), camera.turns {
                    Button(action: open) { Label("Manual focus", systemImage: "scope").font(.caption) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(Palette.accent)
                        .help("This camera isn't focusing by itself, so the picture can go soft when people move. Click to change it.")
                }
                Button(action: open) { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.borderless)
                    .help("Open \(camera.name): moving, focus, color, brightness, saved shots and more")
            }
            .frame(height: 22)
            picture(snap)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(snap?.onAir == true ? Palette.onAir : Color.white.opacity(0.08), lineWidth: snap?.onAir == true ? 4 : 1))
            CameraStatusLine(snap: snap)
                .frame(height: 34, alignment: .top)
            Group {
                if camera.turns { controls(snap, job: job) } else { Button("Color, brightness and focus", action: open) }
            }
                .frame(height: 24)
        }
        .padding(12)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private func picture(_ snap: OperatorSnapshot?) -> some View {
        ZStack {
            Color.black
            if let frame = snap?.frame {
                VideoLayerView(frame: frame)
                if showGuides {
                    FramingGuidesOverlay(stageZone: camera.stageZone, cameraAt: snap?.recentPosition ?? snap?.position,
                                         lens: camera.lens ?? .marshallGuess)
                }
                PeopleOverlay(tracks: snap?.tracks ?? [], targetID: snap?.status.targetID, locked: snap?.lockedTargetID) { id in
                    model.follow(camera.id, trackID: id)
                }
            } else {
                NoPicture(camera: camera)
            }
        }
    }

    private func controls(_ snap: OperatorSnapshot?, job: CameraJob) -> some View {
        let paused = snap?.paused ?? false
        // Long labels when there's room, short ones when the tile is narrow.
        return ViewThatFits(in: .horizontal) {
            controlRow(paused: paused, job: job, short: false)
            controlRow(paused: paused, job: job, short: true)
        }
    }

    private func controlRow(paused: Bool, job: CameraJob, short: Bool) -> some View {
        HStack(spacing: 8) {
            Button(paused ? (short ? "Let it drive" : "Let Spotter drive") : (short ? "Pause" : "Pause this camera")) {
                model.setPaused(camera.id, !paused)
            }
            .help(paused ? "Let Spotter move this camera again" : "Stop Spotter moving this camera")
            if case .follow = job {
                Button(short ? "Someone else" : "Follow someone else") { model.follow(camera.id, trackID: nil) }
                    .help("Forget the current person and pick again. Tip: click a person in the picture to follow them.")
            }
            if !camera.shots.isEmpty {
                Menu(short ? "Shots" : "Go to shot") {
                    ForEach(camera.shots) { shot in
                        Button(shot.name) { model.goToShot(camera.id, shot: shot) }
                    }
                }
                .fixedSize()
                .help("Send this camera to a saved shot (pauses Spotter)")
            }
            if !camera.moves.isEmpty {
                Menu(short ? "Moves" : "Play a move") {
                    ForEach(camera.moves) { move in
                        Button {
                            model.playMove(camera.id, move: move)
                        } label: {
                            Label(move.name, systemImage: model.isPlayingMove(camera.id, move: move) ? "play.fill" : "play")
                        }
                    }
                    if model.playingMoves[camera.id] != nil {
                        Divider()
                        Button("Stop") { model.stopCamera(camera.id) }
                    }
                }
                .fixedSize()
                .help("Play a saved move on this camera. If it's live, the move plays smoothly from where the camera is. Pause or “Let Spotter drive” ends it.")
            }
            Button(short ? "Aim" : "Nudge") { showNudge.toggle() }
                .popover(isPresented: $showNudge) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Aim \(camera.name)").font(.headline)
                        JoystickPad(cameraID: camera.id)
                        if case .follow = job {
                            Divider()
                            Text("Follow framing").font(.subheadline.weight(.semibold))
                            FollowFramingButtons(camera: camera)
                        }
                    }
                    .padding()
                }
                .help("Move this camera by hand or fine-tune follow framing")
            Spacer(minLength: 0)
            if camera.kind == .practice {
                Toggle(short ? "On air" : "Pretend it's on air", isOn: Binding(
                    get: { model.onAir.isPretending(camera.id) },
                    set: { model.pretendOnAir(camera.id, $0) }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("Pretend this practice camera is on the screen, to see the gentler on-air moves")
            }
        }
        .controlSize(.regular)
        .fixedSize(horizontal: false, vertical: true)
    }

}

/// Why a camera has no picture, and a way to try again.
struct NoPicture: View {
    @Environment(AppModel.self) private var model
    let camera: CameraConfig

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "video.slash").font(.largeTitle).foregroundStyle(Palette.muted)
            Text(why).multilineTextAlignment(.center).font(.callout).foregroundStyle(Palette.muted)
                .padding(.horizontal)
            if camera.kind == .network && !camera.host.isEmpty && !camera.streamURL.isEmpty {
                Button("Reconnect video") { model.reconnectVideo(camera.id) }
                    .controlSize(.small)
            }
        }
    }

    private var why: String {
        if camera.kind == .network && camera.host.isEmpty { return "Add this camera's address in Setup." }
        if !camera.expectsVideo { return "A person points this camera, and it doesn't send Spotter a picture." }
        if camera.kind == .network && camera.streamURL.isEmpty {
            return model.findResults[camera.id] ?? "Looking for this camera's video…"
        }
        return model.snapshots[camera.id]?.videoStatus ?? "Starting…"
    }
}

/// ON AIR, NEXT or SUGGESTED next to a camera's name.
struct CameraBadge: View {
    let text: String, color: Color
    var textColor: Color = .white

    init(_ text: String, _ color: Color, textColor: Color = .white) { self.text = text; self.color = color; self.textColor = textColor }

    var body: some View {
        Text(text).font(.caption.weight(.heavy)).padding(.horizontal, 7).padding(.vertical, 2)
            .background(color, in: Capsule()).foregroundStyle(textColor).fixedSize()
    }
}

extension CameraConfig {
    /// A job in a few words, with this camera's shot and move names.
    func label(for job: CameraJob) -> String {
        switch job {
        case .follow(let s): return "Follow: \(s.label)"
        case .holdShot(let id): return id.flatMap { id in shots.first { $0.id == id }?.name }.map { "Hold: \($0)" } ?? "Hold still"
        case .rotate(let ids, _): return "Rotate: \(ids.count) shots"
        case .move(let id, _): return id.flatMap { id in moves.first { $0.id == id }?.name }.map { "Move: \($0)" } ?? "Hold still"
        case .stayPut: return "Stay still"
        }
    }
}

/// Fine-tunes how this camera frames whoever it follows.
struct FollowFramingButtons: View {
    @Environment(AppModel.self) private var model
    let camera: CameraConfig

    var body: some View {
        HStack {
            Text("Headroom").frame(width: 72, alignment: .leading).foregroundStyle(Palette.muted)
            Button("Less") { adjust(vertical: -0.02) }
            Button("More") { adjust(vertical: 0.02) }
        }
        HStack {
            Text("Shot size").frame(width: 72, alignment: .leading).foregroundStyle(Palette.muted)
            Button("Wider") { adjust(size: -0.05) }
            Button("Tighter") { adjust(size: 0.05) }
        }
        if camera.framingVerticalOffset != 0 || camera.framingSizeOffset != 0 {
            Button("Reset framing") {
                var c = camera
                c.framingVerticalOffset = 0
                c.framingSizeOffset = 0
                model.updateCamera(c, restart: false)
            }
            .font(.caption)
        }
    }

    private func adjust(vertical: Double = 0, size: Double = 0) {
        var c = camera
        c.framingVerticalOffset = max(-0.15, min(0.15, c.framingVerticalOffset + vertical))
        c.framingSizeOffset = max(-0.2, min(0.2, c.framingSizeOffset + size))
        model.updateCamera(c, restart: false)
    }
}

/// What a camera is doing right now, with a colored dot.
struct CameraStatusLine: View {
    let snap: OperatorSnapshot?

    var body: some View {
        let st = snap?.status ?? OperatorStatus("Starting", .idle)
        let color: Color = switch st.tone {
        case .working: Palette.preview
        case .waiting: Palette.accent
        case .idle: Palette.muted
        case .problem: Palette.onAir
        }
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(st.text).font(.callout).lineLimit(1)
            }
            if let p = snap?.controlProblem {
                Text("Camera control: \(p)").font(.caption).foregroundStyle(Palette.onAir).lineLimit(1)
                    .help(p)
            }
        }
    }
}

/// Boxes around the people Spotter sees. Click one to follow that person.
struct PeopleOverlay: View {
    let tracks: [Track]
    let targetID: Int?
    let locked: Int?
    let pick: (Int) -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { location in
                        let p = CGPoint(x: location.x / geo.size.width, y: location.y / geo.size.height)
                        if let t = tracks.min(by: { distance($0, p) < distance($1, p) }), distance(t, p) < 0.25 { pick(t.id) }
                    }
                ForEach(tracks) { t in
                    let r = CGRect(x: t.box.minX * geo.size.width, y: t.box.minY * geo.size.height,
                                   width: t.box.width * geo.size.width, height: t.box.height * geo.size.height)
                    let isTarget = t.id == targetID
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(isTarget ? Palette.accent : Color.white.opacity(0.5), lineWidth: isTarget ? 3 : 1)
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                        .allowsHitTesting(false)
                    if isTarget {
                        Text(t.id == locked ? "Following (picked)" : "Following")
                            .font(.caption2.weight(.bold)).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Palette.accent, in: Capsule()).foregroundStyle(.black)
                            .offset(x: r.minX, y: max(0, r.minY - 18))
                            .allowsHitTesting(false)
                    }
                }
            }
        }
    }

    private func distance(_ t: Track, _ p: CGPoint) -> Double {
        let r = t.box
        if r.contains(p) { return 0 }
        return hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY))
    }
}

/// A small camera picture along the bottom of a camera's page. Click it to open that camera.
struct MiniTile: View {
    @Environment(AppModel.self) private var model
    let camera: CameraConfig
    let open: () -> Void

    var body: some View {
        let snap = model.snapshots[camera.id]
        let onAir = snap?.onAir == true
        let next = !onAir && camera.switcherInput.map { model.isOnPreview(RossTalk.input($0)) } == true
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    Color.black
                    if let frame = snap?.frame {
                        VideoLayerView(frame: frame)
                    } else {
                        Image(systemName: "video.slash").font(.title2).foregroundStyle(Palette.muted)
                    }
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(onAir ? Palette.onAir : next ? Palette.preview : Color.white.opacity(0.08),
                                  lineWidth: onAir || next ? 3 : 1))
                HStack(spacing: 6) {
                    Text(camera.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if onAir { tag("ON AIR", Palette.onAir) } else if next { tag("NEXT", Palette.preview) }
                    Spacer(minLength: 0)
                }
                Text(snap?.status.text ?? "Starting").font(.caption).foregroundStyle(Palette.muted).lineLimit(1)
            }
            .padding(8)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .help("Open \(camera.name)")
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.weight(.heavy)).padding(.horizontal, 5).padding(.vertical, 1)
            .background(color, in: Capsule()).foregroundStyle(.white)
    }
}

/// Rule-of-thirds grid, headroom guide, and optional stage zone outline.
struct FramingGuidesOverlay: View {
    let stageZone: StageZone?
    var cameraAt: PTZPosition?
    var lens: LensCalibration = .marshallGuess

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack(alignment: .topLeading) {
                Path { p in
                    for i in 1...2 {
                        let x = w * Double(i) / 3
                        p.move(to: CGPoint(x: x, y: 0))
                        p.addLine(to: CGPoint(x: x, y: h))
                        let y = h * Double(i) / 3
                        p.move(to: CGPoint(x: 0, y: y))
                        p.addLine(to: CGPoint(x: w, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.28), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                if let z = stageZone, let pinned = z.pinned {
                    if let cameraAt {
                        // The pinned stage, drawn where it is in this picture: its ends and front edge.
                        let o = pinned.outline(cameraAt: cameraAt, lens: lens)
                        let l = max(0, min(1, o.left)) * w, r = max(0, min(1, o.right)) * w
                        let f = max(0, min(1, o.floor)) * h
                        if r > l {
                            Path { p in
                                p.move(to: CGPoint(x: l, y: 0))
                                p.addLine(to: CGPoint(x: l, y: f))
                                p.addLine(to: CGPoint(x: r, y: f))
                                p.addLine(to: CGPoint(x: r, y: 0))
                            }
                            .stroke(Palette.accent.opacity(0.75), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        }
                    }
                } else if let z = stageZone {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Palette.accent.opacity(0.75), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        .frame(width: max(0, (z.maxX - z.minX) * w), height: max(0, (z.maxY - z.minY) * h))
                        .offset(x: z.minX * w, y: z.minY * h)
                }
            }
            .allowsHitTesting(false)
        }
    }
}
