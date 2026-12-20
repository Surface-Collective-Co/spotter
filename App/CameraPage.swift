import SpotterCore
import SwiftUI

/// One camera with everything about it: its picture on the left, its controls on the right.
struct CameraPage: View {
    @Environment(AppModel.self) private var model
    let camera: CameraConfig
    let others: [CameraConfig]
    @Binding var bigCamera: UUID?
    var adjustingOnly = false

    enum Part: String, CaseIterable, Identifiable {
        case control, picture, following
        var id: String { rawValue }
        var title: String {
            switch self {
            case .control: return "Control"
            case .picture: return "Picture"
            case .following: return "Following"
            }
        }
    }

    @SceneStorage("cameraPagePart") private var partRaw = Part.control.rawValue
    /// The camera shown next to this one, for matching.
    @State private var comparing: UUID?
    /// The next click on the picture says what's white.
    @State private var picking = false
    @State private var pendingTake: String?

    private var part: Part {
        let p = Part(rawValue: partRaw) ?? .control
        return p == .following && !camera.turns ? .picture : p
    }

    var body: some View {
        GeometryReader { geo in
            // With room to spare, the joystick stays in view next to the other controls.
            let wide = geo.size.width >= 1500
            let panel = min(380, max(316, geo.size.width * 0.3))
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 10) {
                    heading
                    CameraStage(camera: camera, comparing: others.first { $0.id == comparing }, picking: $picking) { comparing = nil }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if !others.isEmpty && geo.size.height >= 430 { strip }
                }
                if wide {
                    column(width: panel) { CameraControlPanel(camera: camera) }
                    VStack(spacing: 8) {
                        if camera.turns { parts([.picture, .following], chosen: part == .control ? .picture : part) }
                        column(width: panel) { content(part == .control ? .picture : part) }
                    }
                } else {
                    VStack(spacing: 8) {
                        parts(camera.turns ? Part.allCases : [.control, .picture], chosen: part)
                        column(width: panel) { content(part) }
                    }
                }
            }
        }
        .task(id: camera.id) { await model.watchPicture(camera.id) }
        .onAppear {
            // For checking the layout: opens this part, compared with the nth camera and unlocked.
            let test = ProcessInfo.processInfo.environment
            if let t = test["SPOTTER_TEST_TAB"], Part(rawValue: t) != nil { partRaw = t }
            if let n = test["SPOTTER_TEST_COMPARE"].flatMap(Int.init), model.settings.cameras.indices.contains(n - 1) {
                let other = model.settings.cameras[n - 1].id
                comparing = other
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    model.unlockPicture(camera.id)
                    if test["SPOTTER_TEST_MATCH"] != nil { await model.matchPicture(camera.id, to: other) }
                }
            }
        }
        .alert("Take this camera live?", isPresented: Binding(get: { pendingTake != nil }, set: { if !$0 { pendingTake = nil } }),
               presenting: pendingTake) { source in
            Button("Take anyway") { model.take(source) }
            Button("Cancel", role: .cancel) {}
        } message: { source in
            Text(model.takeWarning(for: source) ?? "Confirm that the picture is ready.")
        }
    }

    private var heading: some View {
        let snap = model.snapshots[camera.id]
        let live = snap?.onAir == true
        let source = camera.switcherInput.map { RossTalk.input($0) }
        let next = !live && source.map { model.isOnPreview($0) } == true
        return HStack(spacing: 10) {
            Button { bigCamera = nil } label: { Image(systemName: "chevron.left") }
                .help(adjustingOnly ? "Back to the workspace" : "Back to all cameras (Esc)")
            Text(camera.name).font(.title3.weight(.semibold)).lineLimit(1)
            if live { CameraBadge("ON AIR", Palette.onAir) } else if next { CameraBadge("NEXT", Palette.preview) }
            CameraStatusLine(snap: snap).layoutPriority(-1)
            Spacer(minLength: 4)
            if camera.kind == .practice {
                Toggle("Pretend it's on air", isOn: Binding(get: { model.onAir.isPretending(camera.id) },
                                                            set: { model.pretendOnAir(camera.id, $0) }))
                    .toggleStyle(.switch).controlSize(.small).fixedSize()
            }
            if !adjustingOnly, model.switcher.enabled, let source, !live {
                Button("Get ready") { model.preview(source) }
                    .disabled(next || model.isSendingSwitcherCommand)
                    .help("Put \(camera.name) on Next, so it's the one that comes up")
                    .fixedSize()
                Button("Put on screen") {
                    if model.takeWarning(for: source) != nil { pendingTake = source } else { model.take(source) }
                }
                .buttonStyle(.borderedProminent).tint(Palette.onAir)
                .disabled(model.isSendingSwitcherCommand)
                .help("Show \(camera.name) to everyone now")
                .fixedSize()
            }
        }
        .frame(height: 34)
    }

    private var strip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(others) { c in MiniTile(camera: c) { bigCamera = c.id }.frame(width: 148) }
            }
        }
        .scrollIndicators(.automatic)
        .frame(height: 132)
    }

    private func parts(_ list: [Part], chosen: Part) -> some View {
        Picker("", selection: Binding(get: { chosen }, set: { partRaw = $0.rawValue })) {
            ForEach(list) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(height: 34)
    }

    private func column<C: View>(width: Double, @ViewBuilder _ content: () -> C) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 12) { content() }
                .padding(.trailing, 4)
                .frame(width: width)
        }
        .frame(width: width)
        .scrollIndicators(.automatic)
    }

    @ViewBuilder
    private func content(_ part: Part) -> some View {
        switch part {
        case .control: CameraControlPanel(camera: camera)
        case .picture: CameraPicturePanel(camera: camera, others: others, comparing: $comparing, picking: $picking)
        case .following: CameraFollowPanel(camera: camera)
        }
    }
}

/// A titled box on a camera's page.
struct PageSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) { self.title = title; self.content = content }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - The picture

/// The camera's picture as big as it fits, with helpers over it and, for matching, a second camera beside it.
struct CameraStage: View {
    @Environment(AppModel.self) private var model
    let camera: CameraConfig
    let comparing: CameraConfig?
    @Binding var picking: Bool
    let stopComparing: () -> Void

    @AppStorage("pageShowPeople") private var people = true
    @State private var guides = false
    @State private var tooBright = false
    @State private var sharpEdges = false
    @State private var closeUp = false
    /// Where the close-up looks, as a share of the picture.
    @State private var lookAt = UnitPoint.center
    @State private var dragFrom: UnitPoint?
    @State private var helper: CGImage?
    /// How the last pick went, shown where the person is looking.
    @State private var pickResult: String?

    private static let magnification = 3.0

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                let one = min(w, h * 16 / 9)
                let beside = min((w - 8) / 2, h * 16 / 9), above = min(w, (h - 8) / 2 * 16 / 9)
                Group {
                    if let comparing {
                        let size = max(beside, above)
                        let layout = beside >= above ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 8))
                        layout {
                            main.frame(width: size, height: size * 9 / 16).overlay(alignment: .topLeading) { label(camera.name) }
                            plain(comparing).frame(width: size, height: size * 9 / 16)
                                .overlay(alignment: .topLeading) { label(comparing.name) }
                                .overlay(alignment: .topTrailing) {
                                    Button(action: stopComparing) { Image(systemName: "xmark.circle.fill").font(.title3) }
                                        .buttonStyle(.borderless).padding(6).help("Stop comparing")
                                }
                        }
                    } else {
                        main.frame(width: one, height: one * 9 / 16)
                    }
                }
                .frame(width: w, height: h)
            }
            if camera.expectsVideo { tools }
        }
        .task(id: HelperKey(camera: camera.id, bright: tooBright, edges: sharpEdges)) { await drawHelpers() }
    }

    private struct HelperKey: Equatable { var camera: UUID, bright: Bool, edges: Bool }

    private func label(_ text: String) -> some View {
        Text(text).font(.caption.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 3)
            .background(.black.opacity(0.6), in: Capsule()).padding(6)
    }

    private func plain(_ c: CameraConfig) -> some View {
        ZStack {
            Color.black
            if let frame = model.snapshots[c.id]?.frame { VideoLayerView(frame: frame) } else { NoPicture(camera: c) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(border(c.id), lineWidth: model.isLive(c.id) ? 4 : 1))
    }

    private func border(_ id: UUID) -> Color { model.isLive(id) ? Palette.onAir : Color.white.opacity(0.08) }

    private var main: some View {
        let snap = model.snapshots[camera.id]
        return GeometryReader { geo in
            ZStack {
                Color.black
                if let frame = snap?.frame {
                    ZStack {
                        VideoLayerView(frame: frame)
                        if let helper, tooBright || sharpEdges {
                            Image(decorative: helper, scale: 1).resizable().interpolation(.none).allowsHitTesting(false)
                        }
                        if guides {
                            FramingGuidesOverlay(stageZone: camera.stageZone, cameraAt: snap?.recentPosition ?? snap?.position,
                                                 lens: camera.lens ?? .marshallGuess)
                        }
                        if let face = model.colorReadings[camera.id]?.face?.box { faceMark(face, geo.size) }
                        if people && !closeUp && !picking {
                            PeopleOverlay(tracks: snap?.tracks ?? [], targetID: snap?.status.targetID, locked: snap?.lockedTargetID) { id in
                                model.follow(camera.id, trackID: id)
                            }
                        }
                        if picking { WhitePicker(pick: pickWhite) }
                    }
                    .scaleEffect(closeUp ? Self.magnification : 1, anchor: lookAt)
                    if closeUp && !picking {
                        Color.clear.contentShape(Rectangle())
                            .gesture(DragGesture()
                                .onChanged { g in
                                    let from = dragFrom ?? lookAt
                                    dragFrom = from
                                    let reach = Self.magnification - 1
                                    lookAt = UnitPoint(x: max(0, min(1, from.x - g.translation.width / geo.size.width / reach)),
                                                       y: max(0, min(1, from.y - g.translation.height / geo.size.height / reach)))
                                }
                                .onEnded { _ in dragFrom = nil })
                        Text("Close-up. Drag to look around; the camera doesn't move.").font(.caption)
                            .padding(.horizontal, 8).padding(.vertical, 4).background(.black.opacity(0.6), in: Capsule())
                            .frame(maxHeight: .infinity, alignment: .bottom).padding(8)
                    }
                    pickWords
                } else {
                    NoPicture(camera: camera)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(border(camera.id), lineWidth: model.isLive(camera.id) ? 4 : 1))
        }
    }

    private func faceMark(_ box: CGRect, _ size: CGSize) -> some View {
        RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            .frame(width: box.width * size.width, height: box.height * size.height)
            .position(x: box.midX * size.width, y: box.midY * size.height)
            .allowsHitTesting(false)
    }

    private func pickWhite(_ point: CGPoint) {
        picking = false
        Task {
            pickResult = model.pictures[camera.id]?.busy ?? "Looking at that spot…"
            let problem = await model.pickWhite(camera.id, at: point)
            let said = problem ?? model.pictures[camera.id]?.note ?? "White is set."
            pickResult = said
            try? await Task.sleep(for: .seconds(7))
            if pickResult == said { pickResult = nil }
        }
    }

    /// What to do, what's happening, and how it went, on the picture itself.
    @ViewBuilder
    private var pickWords: some View {
        Group {
            if picking {
                HStack(spacing: 10) {
                    Text("Click something white or gray, like a shirt or a sheet of paper.")
                    Button("Cancel") { picking = false }.controlSize(.small)
                }
            } else if let pickResult {
                HStack(spacing: 8) {
                    if let busy = model.pictures[camera.id]?.busy { ProgressView().controlSize(.small); Text(busy) } else { Text(pickResult) }
                }
            }
        }
        .font(.callout).multilineTextAlignment(.center)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(.black.opacity(picking || pickResult != nil ? 0.75 : 0), in: RoundedRectangle(cornerRadius: 10))
        .padding(10).frame(maxHeight: .infinity, alignment: .bottom)
    }

    private var tools: some View {
        ViewThatFits(in: .horizontal) {
            toolRow.labelStyle(.titleAndIcon)
            toolRow.labelStyle(.iconOnly)
        }
        .toggleStyle(.button)
        .controlSize(.small)
        .frame(height: 24)
    }

    private var toolRow: some View {
        HStack(spacing: 6) {
            Toggle(isOn: $people) { Label("People", systemImage: "person.crop.rectangle") }
                .help("Show the people Spotter sees. Click one to follow them.")
            Toggle(isOn: $guides) { Label("Guides", systemImage: "grid") }.help("Show framing guides")
            Toggle(isOn: $tooBright) { Label("Too bright", systemImage: "sun.max.trianglebadge.exclamationmark") }
                .help("Red stripes where the picture is too bright to show any detail")
            Toggle(isOn: $sharpEdges) { Label("In focus", systemImage: "scope") }.help("Yellow edges where the picture is sharp")
            Toggle(isOn: $closeUp) { Label("Close-up", systemImage: "plus.magnifyingglass") }
                .help("Look closer at the picture without moving the camera")
        }
        .fixedSize()
    }

    private func drawHelpers() async {
        helper = nil
        let bright = tooBright, edges = sharpEdges
        guard bright || edges else { return }
        let meter = model.pictureMeter
        while !Task.isCancelled {
            if let frame = model.snapshots[camera.id]?.frame {
                let box = PictureFrame(frame: frame)
                let drawn = await Task.detached(priority: .userInitiated) {
                    HelperImage(image: meter.helpers(box.frame, tooBright: bright, sharpEdges: edges))
                }.value
                if Task.isCancelled { return }
                helper = drawn.image
            } else { helper = nil }
            try? await Task.sleep(for: .milliseconds(120))
        }
    }
}

private struct PictureFrame: @unchecked Sendable { let frame: CVPixelBuffer }
private struct HelperImage: @unchecked Sendable { let image: CGImage? }

// MARK: - Control

struct CameraControlPanel: View {
    @Environment(AppModel.self) private var model
    let camera: CameraConfig
    @State private var deleting: SavedShot?

    var body: some View {
        if camera.turns { turning } else {
            PageSection("Zoom") {
                HStack(spacing: 8) {
                    HoldButton(title: "Wider", symbol: "minus.magnifyingglass", help: "Hold to zoom out") { model.nudge(camera.id, pan: 0, tilt: 0, zoom: $0 ? -0.4 : 0) }
                    HoldButton(title: "Closer", symbol: "plus.magnifyingglass", help: "Hold to zoom in") { model.nudge(camera.id, pan: 0, tilt: 0, zoom: $0 ? 0.4 : 0) }
                }
                .disabled(model.pictureRefusal(camera.id) != nil)
                Text("Only for lenses with a zoom motor. A person points this camera.").font(.caption).foregroundStyle(Palette.muted)
            }
            FocusSection(camera: camera)
        }
    }

    @ViewBuilder
    private var turning: some View {
        let snap = model.snapshots[camera.id]
        PageSection("Move") {
            if model.rehearsal && camera.kind == .network {
                Text("Rehearsal is on, so real cameras hold still.").font(.callout).foregroundStyle(Palette.accent)
            }
            DragJoystick(cameraID: camera.id)
            HStack {
                Text(drivingNote(paused: snap?.paused == true))
                    .font(.caption).foregroundStyle(Palette.muted)
                Spacer(minLength: 4)
                if snap?.paused == true { Button("Let Spotter drive") { model.setPaused(camera.id, false) }.controlSize(.small).fixedSize() }
            }
        }
        FocusSection(camera: camera)
        PageSection("Saved shots") {
            if camera.shots.isEmpty {
                Text("Aim the camera, then save the view. One press brings it back.").font(.callout).foregroundStyle(Palette.muted)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                ForEach(camera.shots) { shot in shotButton(shot, here: snap?.recentPosition?.isNear(shot.position) == true) }
            }
            NameButton(title: "Save this view", prompt: "e.g. Pulpit, Band wide") { name in
                Task { _ = await model.saveShot(camera.id, name: name) }
            }
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { shot in
            Button("Delete", role: .destructive) { model.deleteShot(camera.id, shot: shot) }
        }
        if !camera.moves.isEmpty {
            PageSection("Saved moves") {
                ForEach(camera.moves) { move in
                    let playing = model.isPlayingMove(camera.id, move: move)
                    Button {
                        if playing { model.stopCamera(camera.id) } else { model.playMove(camera.id, move: move) }
                    } label: {
                        HStack {
                            Image(systemName: playing ? "stop.fill" : "play.fill")
                            Text(move.name).lineLimit(1)
                            Spacer()
                            Text("\(Int(move.seconds.rounded())) s").foregroundStyle(Palette.muted)
                        }
                        .padding(.horizontal, 10).frame(height: 34)
                        .background(playing ? Palette.accent.opacity(0.3) : Palette.raised, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Text("Make and change moves in Setup → Cameras.").font(.caption).foregroundStyle(Palette.muted)
            }
        }
    }

    private func drivingNote(paused: Bool) -> String {
        if paused { return "Spotter is paused on this camera." }
        if case .stayPut = model.job(mode: model.mode, camera: camera) { return "Spotter isn't moving this camera in \(model.mode.title)." }
        return "Spotter is driving. Moving it by hand pauses Spotter."
    }

    private func shotButton(_ shot: SavedShot, here: Bool) -> some View {
        Button { model.goToShot(camera.id, shot: shot) } label: {
            VStack(alignment: .leading, spacing: 4) {
                ShotPicture(shot: shot.id, version: model.shotPictureCount)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                Text(shot.name).font(.callout.weight(.medium)).lineLimit(1)
            }
            .padding(6)
            .background(Palette.raised, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(here ? Palette.accent : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Go to “\(shot.name)”. Right-click to change or delete it.")
        .contextMenu {
            Button("Change it to the view now") { Task { _ = await model.updateShotPosition(camera.id, shot: shot) } }
            Button("Delete…", role: .destructive) { deleting = shot }
        }
    }
}

/// The small picture on a saved shot's button.
private struct ShotPicture: View {
    @Environment(AppModel.self) private var model
    let shot: UUID
    let version: Int
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Color.black
            if let image { Image(nsImage: image).resizable().scaledToFill() }
            else { Image(systemName: "viewfinder").font(.title2).foregroundStyle(Palette.muted) }
        }
        .task(id: version) {
            let store = model.shotPictures, id = shot
            let data = await Task.detached { store.data(id) }.value
            image = data.flatMap(NSImage.init(data:))
        }
    }
}

/// A button that asks for a name. It's a little window of its own, so typing a number doesn't
/// press the service buttons, which have number keys.
struct NameButton: View {
    let title: String
    let prompt: String
    var suggestion = ""
    let save: (String) -> Void
    @State private var asking = false
    @State private var name = ""

    var body: some View {
        Button(title) { name = suggestion; asking = true }
            .popover(isPresented: $asking) {
                HStack {
                    TextField("Name", text: $name, prompt: Text(prompt)).frame(width: 200).onSubmit(done)
                    Button("Save", action: done).keyboardShortcut(.defaultAction)
                }
                .padding()
            }
    }

    private func done() {
        guard asking else { return }
        asking = false
        save(name.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Drag anywhere in the circle: further is faster, let go to stop. The bar beside it zooms.
struct DragJoystick: View {
    @Environment(AppModel.self) private var model
    let cameraID: UUID
    @AppStorage("joystickSpeed") private var speed = 0.5
    // Gesture state goes back to nothing by itself however a drag ends, so the camera always stops.
    @GestureState private var stick: CGSize?
    @GestureState private var zoom: Double?
    /// The camera was told to move and not yet to stop.
    @State private var moving = false

    private let size = 168.0

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 22) {
                pad
                zoomBar
            }
            .frame(maxWidth: .infinity)
            HStack(spacing: 8) {
                Image(systemName: "tortoise.fill").foregroundStyle(Palette.muted)
                Slider(value: $speed, in: 0.15...1).help("How fast it goes at the edge of the circle")
                Image(systemName: "hare.fill").foregroundStyle(Palette.muted)
            }
        }
        .onChange(of: stick) { send() }
        .onChange(of: zoom) { send() }
        .onDisappear { if moving { model.nudge(cameraID, pan: 0, tilt: 0, zoom: 0) } }
    }

    private func send() {
        let reach = size / 2 - 24
        let x = (stick?.width ?? 0) / reach, y = -(stick?.height ?? 0) / reach
        func step(_ v: Double) -> Double { abs(v) < 0.08 ? 0 : (v * speed * 20).rounded() / 20 }
        moving = stick != nil || zoom != nil
        model.nudge(cameraID, pan: step(x), tilt: step(y), zoom: step(zoom ?? 0))
    }

    private var pad: some View {
        let reach = size / 2 - 24
        return ZStack {
            Circle().fill(Palette.raised)
            Circle().strokeBorder(Color.white.opacity(0.1))
            ForEach(0..<4) { i in
                Image(systemName: "chevron.up").foregroundStyle(Palette.muted)
                    .offset(y: -size / 2 + 14).rotationEffect(.degrees(Double(i) * 90))
            }
            Circle().fill(stick == nil ? Color.white.opacity(0.75) : Palette.accent).frame(width: 44, height: 44)
                .offset(stick ?? .zero)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0).updating($stick) { g, s, _ in
            let dx = g.location.x - size / 2, dy = g.location.y - size / 2
            let far = max(1, hypot(dx, dy) / reach)
            s = CGSize(width: dx / far, height: dy / far)
        })
        .help("Drag to move the camera. Further is faster. Let go to stop.")
        .accessibilityLabel("Joystick")
    }

    private var zoomBar: some View {
        let reach = size / 2 - 24
        return ZStack {
            Capsule().fill(Palette.raised)
            Capsule().strokeBorder(Color.white.opacity(0.1))
            VStack {
                Image(systemName: "plus.magnifyingglass")
                Spacer()
                Image(systemName: "minus.magnifyingglass")
            }
            .foregroundStyle(Palette.muted).padding(.vertical, 12)
            Circle().fill(zoom == nil ? Color.white.opacity(0.75) : Palette.accent).frame(width: 36, height: 36)
                .offset(y: -(zoom ?? 0) * reach)
        }
        .frame(width: 48, height: size)
        .contentShape(Capsule())
        .gesture(DragGesture(minimumDistance: 0).updating($zoom) { g, s, _ in
            s = max(-1, min(1, (size / 2 - g.location.y) / reach))
        })
        .help("Drag up to zoom in, down to zoom out. Let go to stop.")
        .accessibilityLabel("Zoom")
    }
}

struct FocusSection: View {
    @Environment(AppModel.self) private var model
    let camera: CameraConfig

    var body: some View {
        let byHand = model.focusByHand.contains(camera.id)
        let canOnce = model.pictures[camera.id]?.state?.options.canFocusOnce != false
        let canItself = model.pictures[camera.id]?.state?.options.canFocusByItself ?? camera.turns
        PageSection("Focus") {
            if canItself {
            Picker("", selection: Binding(get: { byHand }, set: { model.focus(camera.id, $0 ? .manual : .auto) })) {
                Text("Automatic").tag(false)
                Text("By hand").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            }
            HStack(spacing: 8) {
                if canOnce {
                    Button("Focus now") { model.focus(camera.id, .once) }
                        .help("Focus on what's in the picture now, then stay there")
                }
                Spacer(minLength: 0)
                HoldButton(title: "Nearer", symbol: "minus") { model.focus(camera.id, $0 ? .nearer(0.35) : .stop) }
                HoldButton(title: "Farther", symbol: "plus") { model.focus(camera.id, $0 ? .farther(0.35) : .stop) }
            }
            .disabled(model.pictureRefusal(camera.id) != nil)
            if byHand && canItself {
                Label("Focus stays where it is, so the picture can go soft when people or the camera move.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(Palette.accent)
            }
        }
    }
}

/// Works while it's held down.
private struct HoldButton: View {
    let title: String
    let symbol: String
    var help: String?
    /// true when pressed, false when let go.
    let hold: (Bool) -> Void
    @GestureState private var held = false
    @State private var working = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.callout)
            .padding(.horizontal, 10).frame(height: 28)
            .background(held ? Palette.accent.opacity(0.4) : Palette.raised, in: RoundedRectangle(cornerRadius: 7))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($held) { _, s, _ in s = true })
            .onChange(of: held) { working = held; hold(held) }
            .onDisappear { if working { hold(false) } }
            .help(help ?? "Hold to focus \(title.lowercased())")
    }
}

// MARK: - Following

struct CameraFollowPanel: View {
    @Environment(AppModel.self) private var model
    let camera: CameraConfig

    var body: some View {
        let snap = model.snapshots[camera.id]
        let paused = snap?.paused == true
        let job = model.job(mode: model.mode, camera: camera)
        PageSection("Right now") {
            CameraStatusLine(snap: snap)
            Text("Job in \(model.mode.title): \(camera.label(for: job))").font(.callout).foregroundStyle(Palette.muted)
            HStack {
                Button(paused ? "Let Spotter drive" : "Pause this camera") { model.setPaused(camera.id, !paused) }
                if case .follow = job { Button("Follow someone else") { model.follow(camera.id, trackID: nil) } }
            }
            Text("Click a person in the picture to follow them.").font(.caption).foregroundStyle(Palette.muted)
        }
        PageSection("Follow framing") { FollowFramingButtons(camera: camera) }
        PageSection("Its job in each part of the service") {
            ForEach(ServiceMode.serviceModes.filter { $0 != .manual }) { mode in
                JobRow(mode: mode, camera: camera, stacked: true)
                if mode != ServiceMode.serviceModes.last { Divider() }
            }
        }
    }
}
