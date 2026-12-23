import SpotterCore
import SwiftUI

struct SetupView: View {
    /// For checking a page's layout: SPOTTER_TEST_SETUP_TAB=Switcher starts on it.
    @State private var tab = ProcessInfo.processInfo.environment["SPOTTER_TEST_SETUP_TAB"] ?? "Cameras"

    var body: some View {
        TabView(selection: $tab) {
            CamerasSetup().tabItem { Label("Cameras", systemImage: "video") }.tag("Cameras")
            JobsSetup().tabItem { Label("Camera jobs", systemImage: "list.bullet.rectangle") }.tag("Camera jobs")
            RoomSetup().tabItem { Label("Room", systemImage: "map") }.tag("Room")
            SwitcherSetup().tabItem { Label("Switcher", systemImage: "rectangle.split.3x1") }.tag("Switcher")
            RecordingSetup().tabItem { Label("Recording", systemImage: "record.circle") }.tag("Recording")
            VoiceSetup().tabItem { Label("Director's voice", systemImage: "waveform") }.tag("Voice")
            AutomationSetup().tabItem { Label("Automation", systemImage: "bolt.horizontal") }.tag("Automation")
            PhoneSetup().tabItem { Label("Phone", systemImage: "iphone") }.tag("Phone")
            HelpPage().tabItem { Label("Help", systemImage: "questionmark.circle") }.tag("Help")
        }
        .padding()
        .background(Palette.background)
    }
}

// MARK: - Cameras

struct CamerasSetup: View {
    @Environment(AppModel.self) private var model
    @State private var selection: UUID?

    var body: some View {
        HSplitView {
            VStack(alignment: .leading) {
                List(selection: $selection) {
                    ForEach(model.settings.cameras) { c in
                        Label(c.name, systemImage: c.kind == .practice ? "laptopcomputer" : "video").tag(c.id)
                    }
                }
                HStack {
                    Menu("Add camera") {
                        Button("A camera on the network") { model.addCamera(practice: false); selection = model.settings.cameras.last?.id }
                        Button("Practice camera (this Mac's own camera)") { model.addCamera(practice: true); selection = model.settings.cameras.last?.id }
                    }
                    .fixedSize()
                    Spacer()
                }
                .padding(.horizontal, 8)

                FindDevicesPanel(selection: $selection)
                    .padding(8)
            }
            .frame(minWidth: 220, maxWidth: 320)

            Group {
                if let id = selection, let c = model.camera(id) {
                    // Shots can also be added from Room and by Claude: start a fresh editor then,
                    // so its copy of the camera never saves over them.
                    CameraEditor(camera: c).id("\(id) \(c.shots.count)")
                } else {
                    ContentUnavailableView("Pick a camera", systemImage: "video",
                                           description: Text("Choose a camera on the left to set it up."))
                }
            }
            .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { if selection == nil { selection = model.settings.cameras.first?.id } }
    }
}

/// Auto-find: a button to look around the network and a short list of what turned up.
struct FindDevicesPanel: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: UUID?

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack {
                Button {
                    Task { await model.findDevices() }
                } label: {
                    Label(model.scanningNetwork ? "Looking…" : "Find devices", systemImage: "dot.radiowaves.left.and.right")
                }
                .disabled(model.scanningNetwork)
                if model.scanningNetwork { ProgressView().controlSize(.small) }
                Spacer()
            }
            if let note = model.lastScanNote {
                Text(note).font(.caption).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(model.discoveredDevices) { d in
                HStack(spacing: 6) {
                    Image(systemName: d.kind == .camera ? "video" : d.kind == .recorder ? "record.circle" : d.kind == .encoder ? "dot.radiowaves.left.and.right" : "rectangle.connected.to.line.below")
                        .foregroundStyle(Palette.muted)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(d.kind == .camera ? d.make.flatMap { $0 == .marshall ? nil : "\($0.shortName) camera" } ?? "Camera" : d.kind == .recorder ? "Recorder" : d.kind == .encoder ? "Streaming" : "Switcher")
                            .font(.caption).bold()
                        Text(d.host).font(.caption2).foregroundStyle(Palette.muted)
                    }
                    Spacer()
                    if model.alreadyAdded(d) {
                        Text("Added").font(.caption2).foregroundStyle(Palette.muted)
                    } else {
                        Button("Add") {
                            _ = model.addFoundDevice(d)
                            if d.kind == .camera { selection = model.settings.cameras.last?.id }
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 2)
            }
            Toggle("Look each time Spotter starts", isOn: Binding(
                get: { model.settings.discovery.scanOnLaunch },
                set: { model.setScanOnLaunch($0) }))
                .font(.caption).toggleStyle(.checkbox)
        }
    }
}

struct CameraEditor: View {
    @Environment(AppModel.self) private var model
    @State var camera: CameraConfig
    @State private var password = ""
    @State private var controlCheck: String?
    @State private var newShotName = ""
    @State private var confirmRemove = false
    @State private var pinProblem: String?

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $camera.name)
                    .onSubmit { model.updateCamera(camera, restart: false) }
                if camera.kind == .network {
                    TextField("Address", text: $camera.host, prompt: Text("for example 192.168.1.101"))
                        .onSubmit { if camera.make.sendsVideo { camera.streamURL = "" }; model.updateCamera(camera, restart: true); model.findStream(for: camera.id) }
                    Picker("Make", selection: Binding(
                        get: { camera.make },
                        set: { make in
                            controlCheck = nil
                            model.updateCamera(camera, restart: false)
                            model.chooseMake(make, for: camera.id)
                        })) {
                        ForEach(CameraMake.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("Switcher input", selection: $camera.switcherInput) {
                        Text("Not on the switcher").tag(Int?.none)
                        ForEach(model.switcher.make.inputs, id: \.self) { n in Text("Input \(n)").tag(Int?.some(n)) }
                    }
                    .onChange(of: camera.switcherInput) { model.updateCamera(camera, restart: true) }
                } else {
                    Text("Uses this Mac's own camera with a pretend pan, tilt and zoom, so you can try following by walking around in front of it.")
                        .foregroundStyle(Palette.muted)
                }
            } header: { Text("Camera") }

            if camera.kind == .network {
                Section {
                    HStack {
                        Button("Find the video") {
                            model.updateCamera(camera, restart: false)
                            model.findStream(for: camera.id)
                        }
                        .disabled(camera.host.isEmpty || model.findingStream.contains(camera.id) || !camera.make.sendsVideo)
                        Button("Check camera control") {
                            model.updateCamera(camera, restart: false)
                            Task { controlCheck = await model.checkControl(camera.id) }
                        }
                        .disabled(camera.host.isEmpty)
                        if model.findingStream.contains(camera.id) { ProgressView().controlSize(.small) }
                    }
                    if let r = model.findResults[camera.id] { Text(r).foregroundStyle(Palette.muted) }
                    if let controlCheck { Text(controlCheck).foregroundStyle(Palette.muted) }
                    TextField("Camera login name", text: $camera.username, prompt: Text(camera.make.loginHint))
                        .onSubmit { model.updateCamera(camera, restart: true) }
                    SecureField("Camera password", text: $password)
                        .onSubmit {
                            model.updateCamera(camera, restart: false)
                            model.setPassword(password, for: camera.id)
                            if camera.streamURL.isEmpty { model.findStream(for: camera.id) }
                        }
                    if model.isOnFactoryPassword(camera.id) {
                        Label("Still on the factory password. It works, but anyone on the network can reach this camera until the church changes it on the camera and types the new one here.",
                              systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                } header: { Text("Connection") } footer: {
                    Text(camera.make.connectionHelp)
                }

                Section("Advanced") {
                    TextField("Video address", text: $camera.streamURL, prompt: Text(camera.make.sendsVideo ? "found automatically" : "none"))
                        .onSubmit { model.updateCamera(camera, restart: true) }
                    TextField("Control port", value: $camera.viscaPort, format: .number.grouping(.never))
                        .onSubmit { model.updateCamera(camera, restart: true) }
                    if camera.make != .canon && camera.turns {
                        Picker("Control message style", selection: $camera.framing) {
                            Text("Marshall / Sony (normal)").tag(ViscaFraming.sonyHeader)
                            Text("Bare VISCA").tag(ViscaFraming.raw)
                        }
                        .onChange(of: camera.framing) { model.updateCamera(camera, restart: true) }
                    }
                    if camera.turns {
                    Stepper("Fastest pan speed: \(camera.maxPanSpeed)", value: $camera.maxPanSpeed, in: 4...24)
                        .onChange(of: camera.maxPanSpeed) { model.updateCamera(camera, restart: true) }
                    Stepper("Fastest tilt speed: \(camera.maxTiltSpeed)", value: $camera.maxTiltSpeed, in: 4...24)
                        .onChange(of: camera.maxTiltSpeed) { model.updateCamera(camera, restart: true) }
                    Toggle("Camera is mounted upside down / turns the wrong way", isOn: Binding(
                        get: { camera.invertPan },
                        set: { camera.invertPan = $0; camera.invertTilt = $0; model.updateCamera(camera, restart: true) }))
                    }
                }
            }
            if camera.kind == .network && camera.turns {
                Section {
                    Toggle("Ignore people outside the stage area", isOn: Binding(
                        get: { camera.stageZone != nil },
                        set: { on in
                            camera.stageZone = on ? StageZone() : nil
                            model.updateCamera(camera, restart: false)
                        }))
                    if let z = camera.stageZone {
                        HStack {
                            Text("Left edge: \(Int(z.minX * 100))%").frame(width: 120, alignment: .leading)
                            Slider(value: Binding(
                                get: { z.minX },
                                set: { var nz = z; nz.minX = min($0, nz.maxX - 0.1); nz.pinned = nil; camera.stageZone = nz; model.updateCamera(camera, restart: false) }),
                                in: 0...0.8)
                        }
                        HStack {
                            Text("Right edge: \(Int(z.maxX * 100))%").frame(width: 120, alignment: .leading)
                            Slider(value: Binding(
                                get: { z.maxX },
                                set: { var nz = z; nz.maxX = max($0, nz.minX + 0.1); nz.pinned = nil; camera.stageZone = nz; model.updateCamera(camera, restart: false) }),
                                in: 0.2...1.0)
                        }
                        HStack {
                            Text("Bottom cutoff: \(Int(z.maxY * 100))%").frame(width: 120, alignment: .leading)
                            Slider(value: Binding(
                                get: { z.maxY },
                                set: { var nz = z; nz.maxY = max(0.2, $0); nz.pinned = nil; camera.stageZone = nz; model.updateCamera(camera, restart: false) }),
                                in: 0.2...1.0)
                        }
                        HStack {
                            Button(z.pinned == nil ? "Pin the stage to the room" : "Pin again from this view") {
                                Task {
                                    if await model.pinStage(camera.id, draft: z), let c = model.camera(camera.id) {
                                        camera.stageZone = c.stageZone
                                        pinProblem = nil
                                    } else {
                                        pinProblem = "Couldn't read where the camera is pointing. Check it's connected, then try again."
                                    }
                                }
                            }
                            Spacer()
                            if z.pinned != nil {
                                Label("Pinned: stays on the stage however the camera moves", systemImage: "pin.fill")
                                    .font(.caption).foregroundStyle(Palette.accent)
                            } else {
                                Text("Not pinned yet: the area moves with the camera").font(.caption).foregroundStyle(Palette.muted)
                            }
                        }
                        if let pinProblem { Text(pinProblem).font(.caption).foregroundStyle(.orange) }
                    }
                    Picker("When nobody is on the stage", selection: Binding(
                        get: { camera.idleShotID },
                        set: { camera.idleShotID = $0; model.updateCamera(camera, restart: false) })) {
                        Text("Stay where it is").tag(UUID?.none)
                        ForEach(camera.shots) { Text("Go to “\($0.name)”").tag(UUID?.some($0.id)) }
                    }
                } header: { Text("Stage area") } footer: {
                    Text("Spotter only picks up people standing on the stage, and someone new has to stand there a couple of seconds first, so people walking past can't steal the shot. A person you tap is followed anywhere. To set it up: point the camera so the whole stage is in the picture, turn on the grid icon on the camera tile, drag the edges to the ends of the stage and its front edge, then press Pin. When the person being followed is gone for 20 seconds, the camera goes to the shot chosen above (only while it's off the screen).")
                }
            }

            if camera.turns {
            Section {
                JoystickPad(cameraID: camera.id)
                HStack {
                    TextField("Name for this shot", text: $newShotName, prompt: Text("e.g. Band wide, Pulpit, Room"))
                    Button("Save this view") {
                        let name = newShotName
                        Task {
                            if await model.saveShot(camera.id, name: name), let c = model.camera(camera.id) {
                                camera.shots = c.shots
                                newShotName = ""
                            }
                        }
                    }
                }
                ForEach(camera.shots) { shot in
                    HStack {
                        TextField("Shot name", text: Binding(
                            get: { shot.name },
                            set: { model.renameShot(camera.id, shot: shot, to: $0) }))
                        .textFieldStyle(.plain)
                        Spacer()
                        Picker("Shows", selection: Binding(
                            get: { shot.place },
                            set: { place in
                                model.setShotPlace(camera.id, shot: shot, to: place)
                                if let i = camera.shots.firstIndex(where: { $0.id == shot.id }) { camera.shots[i].place = place }
                            })) {
                            Text("Not said").tag(PlaceKind?.none)
                            ForEach(PlaceKind.allCases) { Text($0.title).tag(PlaceKind?.some($0)) }
                        }
                        .labelsHidden()
                        .frame(width: 190)
                        .help("What this shot shows. Shots of the congregation stay off the screen during the Invitation.")
                        Button("Go there") { model.goToShot(camera.id, shot: shot) }
                        Button("Update") {
                            Task {
                                if await model.updateShotPosition(camera.id, shot: shot), let c = model.camera(camera.id) {
                                    camera.shots = c.shots
                                }
                            }
                        }
                        .help("Save the camera's current view into “\(shot.name)”")
                        Button(role: .destructive) {
                            model.deleteShot(camera.id, shot: shot)
                            camera.shots.removeAll { $0.id == shot.id }
                        } label: { Image(systemName: "trash") }
                    }
                }
                if camera.shots.isEmpty {
                    Text("No saved shots yet. Point the camera with the arrows, then save the view.").foregroundStyle(Palette.muted)
                }
            } header: { Text("Saved shots") } footer: {
                Text("Using the arrows pauses Spotter on this camera. Press “Let Spotter drive” on the main screen when you're done.")
            }

            MovesEditor(cameraID: camera.id)
            }

            Section {
                Button("Remove this camera", role: .destructive) { confirmRemove = true }
            }
        }
        .formStyle(.grouped)
        .onAppear { password = model.password(for: camera.id) }
        .onChange(of: model.camera(camera.id)) { old, updated in
            guard let updated else { return }
            // Choosing a make, or Spotter working it out, changes how the camera is reached.
            if let old, old.make != updated.make {
                camera.make = updated.make
                camera.viscaPort = updated.viscaPort
                camera.framing = updated.framing
                camera.streamURL = updated.streamURL
            }
            if camera.streamURL.isEmpty && !updated.streamURL.isEmpty { camera.streamURL = updated.streamURL }
            if camera.username.isEmpty && !updated.username.isEmpty { camera.username = updated.username }
            camera.shots = updated.shots
            camera.moves = updated.moves
        }
        .onDisappear {
            guard let saved = model.camera(camera.id) else { return }
            camera.shots = saved.shots
            camera.moves = saved.moves
            if camera.streamURL.isEmpty && !saved.streamURL.isEmpty { camera.streamURL = saved.streamURL }
            if camera.username.isEmpty && !saved.username.isEmpty { camera.username = saved.username }
            let changed = saved.host != camera.host || saved.streamURL != camera.streamURL
                || saved.username != camera.username || saved.viscaPort != camera.viscaPort
            if saved.host != camera.host { camera.streamURL = "" }
            model.updateCamera(camera, restart: changed)
            if saved.host != camera.host { model.findStream(for: camera.id) }
        }
        .confirmationDialog("Remove \(camera.name)?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { model.removeCamera(camera.id) }
        }
    }
}

/// Press-and-hold arrows and zoom buttons, for pointing a camera while setting up shots.
/// Setup → camera → Moves: build a move from two framings, set its time and ending, try it.
struct MovesEditor: View {
    @Environment(AppModel.self) private var model
    let cameraID: UUID
    @State private var newMoveName = ""
    @State private var expanded: Set<UUID> = []

    private var camera: CameraConfig? { model.camera(cameraID) }
    private var isLive: Bool { model.snapshots[cameraID]?.onAir == true }

    var body: some View {
        Section {
            HStack {
                TextField("Name for a new move", text: $newMoveName, prompt: Text("e.g. Push in on pulpit, Pan across band"))
                Button("New move from this view") {
                    let name = newMoveName
                    Task {
                        if let move = await model.addMove(cameraID, name: name) {
                            newMoveName = ""
                            expanded.insert(move.id)
                        }
                    }
                }
            }
            ForEach(camera?.moves ?? []) { move in
                DisclosureGroup(isExpanded: Binding(
                    get: { expanded.contains(move.id) },
                    set: { if $0 { expanded.insert(move.id) } else { expanded.remove(move.id) } })) {
                    editor(move)
                } label: {
                    HStack {
                        Text(move.name)
                        Spacer()
                        Text(summary(move)).foregroundStyle(Palette.muted).font(.callout)
                    }
                }
            }
            if camera?.moves.isEmpty ?? true {
                Text("No moves yet. Aim the camera where a move should start, then press “New move from this view”.")
                    .foregroundStyle(Palette.muted)
            }
        } header: { Text("Moves") } footer: {
            Text("A move glides slowly from its start framing to its end framing, easing in and out. Play it from the camera's Moves menu on the main screen, a Stream Deck button, a run-of-show cue, or a mode's camera job.")
        }
    }

    private func summary(_ move: SavedMove) -> String {
        move.start.isNear(move.end) ? "Set the end framing" : "\(Int(move.seconds.rounded())) s · \(move.ending.title)"
    }

    @ViewBuilder
    private func editor(_ move: SavedMove) -> some View {
        let range = model.moveDurationRange(cameraID, move: move)
        let seconds = max(range.lowerBound, min(range.upperBound, move.seconds))
        let shots = camera?.shots ?? []
        TextField("Move name", text: Binding(
            get: { move.name },
            set: { var m = move; m.name = $0; model.updateMove(cameraID, m) }))
        framingRow("Start", move: move, end: false, shots: shots)
        framingRow("End", move: move, end: true, shots: shots)
        if move.start.isNear(move.end) {
            Text("Start and end are the same framing. Aim the camera where the move should finish, then press “Use this view” next to End.")
                .foregroundStyle(Palette.muted).font(.callout)
        } else {
            HStack {
                Text("Takes \(Int(seconds.rounded())) s").frame(width: 90, alignment: .leading)
                if range.upperBound - range.lowerBound >= 1 {
                    Slider(value: Binding(
                        get: { seconds },
                        set: { var m = move; m.seconds = $0.rounded(); model.updateMove(cameraID, m) }),
                        in: range)
                }
            }
            Text(rangeNote(range)).foregroundStyle(Palette.muted).font(.callout)
        }
        Picker("At the end", selection: Binding(
            get: { move.ending },
            set: { var m = move; m.ending = $0; model.updateMove(cameraID, m) })) {
            ForEach(SavedMove.Ending.allCases) { Text($0.title).tag($0) }
        }
        HStack {
            if model.isPlayingMove(cameraID, move: move) {
                Button("Stop") { model.stopCamera(cameraID) }
            } else {
                Button("Try it") { model.playMove(cameraID, move: move) }
                    .disabled(isLive || move.start.isNear(move.end))
            }
            if isLive { Text("This camera is live. Try moves while it's off air.").foregroundStyle(Palette.muted).font(.callout) }
            Spacer()
            Button(role: .destructive) { model.deleteMove(cameraID, move: move) } label: { Image(systemName: "trash") }
                .help("Delete “\(move.name)”")
        }
    }

    private func rangeNote(_ range: ClosedRange<Double>) -> String {
        let lo = Int(range.lowerBound.rounded(.up)), hi = Int(range.upperBound.rounded(.down))
        if hi <= lo { return "This camera can only do this move in about \(lo) s. A bigger move can go slower." }
        return "This camera can do this move in \(lo) to \(hi) s. Its slowest speed sets the longest time, so a bigger move can take longer."
    }

    private func framingRow(_ title: String, move: SavedMove, end: Bool, shots: [SavedShot]) -> some View {
        HStack {
            Text(title).frame(width: 40, alignment: .leading)
            Button("Use this view") { Task { _ = await model.setMoveFramingFromCamera(cameraID, move: move, end: end) } }
                .help("Save where the camera is pointing now as the \(title.lowercased()) of “\(move.name)”")
            if !shots.isEmpty {
                Menu("Copy a shot") {
                    ForEach(shots) { shot in
                        Button(shot.name) {
                            var m = move
                            if end { m.end = shot.position } else { m.start = shot.position }
                            model.updateMove(cameraID, m)
                        }
                    }
                }
                .fixedSize()
            }
            Button("Go there") { model.goToFraming(cameraID, end ? move.end : move.start) }
                .disabled(isLive)
        }
    }
}

struct JoystickPad: View {
    @Environment(AppModel.self) private var model
    let cameraID: UUID

    var body: some View {
        HStack(spacing: 24) {
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                GridRow { Color.clear.frame(width: 44, height: 44); hold("arrow.up", 0, 0.5, 0); Color.clear.frame(width: 44, height: 44) }
                GridRow { hold("arrow.left", -0.5, 0, 0); hold("stop.fill", 0, 0, 0); hold("arrow.right", 0.5, 0, 0) }
                GridRow { Color.clear.frame(width: 44, height: 44); hold("arrow.down", 0, -0.5, 0); Color.clear.frame(width: 44, height: 44) }
            }
            VStack(spacing: 6) {
                hold("plus.magnifyingglass", 0, 0, 0.5)
                hold("minus.magnifyingglass", 0, 0, -0.5)
            }
            Text("Hold a button to move. Let go to stop.").foregroundStyle(Palette.muted).font(.callout)
        }
        .padding(.vertical, 4)
    }

    private func hold(_ symbol: String, _ pan: Double, _ tilt: Double, _ zoom: Double) -> some View {
        Image(systemName: symbol)
            .font(.title3)
            .frame(width: 44, height: 44)
            .background(Palette.raised, in: RoundedRectangle(cornerRadius: 8))
            .onLongPressGesture(minimumDuration: 0, maximumDistance: 60, perform: {}, onPressingChanged: { pressing in
                if pressing { model.nudge(cameraID, pan: pan, tilt: tilt, zoom: zoom) }
                else { model.nudge(cameraID, pan: 0, tilt: 0, zoom: 0) }
            })
    }
}

// MARK: - Jobs

struct JobsSetup: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("What each camera does in each part of the service. Changes take effect straight away.")
                    .foregroundStyle(Palette.muted)
                ForEach(ServiceMode.serviceModes.filter { $0 != .manual }) { mode in
                    VStack(alignment: .leading, spacing: 8) {
                        Label(mode.title, systemImage: mode.symbol).font(.title3.weight(.semibold))
                        ForEach(model.settings.cameras.filter(\.turns)) { cam in
                            JobRow(mode: mode, camera: cam)
                        }
                    }
                    .padding(14)
                    .background(Palette.panel, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding()
        }
    }
}

struct JobRow: View {
    @Environment(AppModel.self) private var model
    let mode: ServiceMode
    let camera: CameraConfig
    /// One thing under another, named after the moment instead of the camera (for a camera's own page).
    var stacked = false

    var body: some View {
        let job = model.job(mode: mode, camera: camera)
        if stacked {
            VStack(alignment: .leading, spacing: 6) {
                Label(mode.title, systemImage: mode.symbol).font(.callout.weight(.semibold))
                    .foregroundStyle(model.mode == mode ? Palette.accent : .white)
                kindPicker(job)
                details(job)
            }
        } else {
            row(job)
        }
    }

    private func kindPicker(_ job: CameraJob) -> some View {
        Picker("", selection: Binding(get: { job.kind }, set: { set(kind: $0, from: job) })) {
            ForEach(CameraJob.Kind.allCases) { Text($0.title).tag($0) }
        }
        .labelsHidden()
    }

    private func row(_ job: CameraJob) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(camera.name).lineLimit(2).frame(minWidth: 100, idealWidth: 170, maxWidth: 170, alignment: .leading).padding(.top, 4)
            kindPicker(job).frame(minWidth: 150, idealWidth: 230, maxWidth: 230)
            details(job)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func details(_ job: CameraJob) -> some View {
        switch job {
        case .follow(let size):
            let f = model.framing(mode: mode, camera: camera.id)
            VStack(alignment: .leading, spacing: 6) {
                Picker("", selection: Binding(get: { size }, set: { model.setJob(.follow($0), mode: mode, camera: camera.id) })) {
                    // Nothing wide enough to take in the room during the invitation.
                    ForEach(ShotSize.allCases.filter { mode != .invitation || InvitationPrivacy.allowedInInvitation($0) }) {
                        Text($0.label).tag($0)
                    }
                }
                .labelsHidden()
                HStack {
                    Picker("", selection: Binding(get: { f.headroom }, set: { var n = f; n.headroom = $0; model.setFraming(n, mode: mode, camera: camera.id) })) {
                        ForEach(Headroom.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    Picker("", selection: Binding(get: { f.placement }, set: { var n = f; n.placement = $0; model.setFraming(n, mode: mode, camera: camera.id) })) {
                        ForEach(Placement.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                }
            }
            .frame(minWidth: 160, idealWidth: 420, maxWidth: 420)
        case .holdShot(let id):
            Picker("", selection: Binding(get: { id }, set: { model.setJob(.holdShot($0), mode: mode, camera: camera.id) })) {
                Text("Wherever it is").tag(UUID?.none)
                ForEach(camera.shots) { Text($0.name).tag(UUID?.some($0.id)) }
            }
            .labelsHidden()
            .frame(minWidth: 150, idealWidth: 200, maxWidth: 200)
        case .rotate(let ids, let seconds):
            VStack(alignment: .leading, spacing: 4) {
                if camera.shots.isEmpty {
                    Text("Save some shots for this camera first (Cameras tab).").foregroundStyle(Palette.muted)
                }
                ForEach(camera.shots) { shot in
                    Toggle(shot.name, isOn: Binding(
                        get: { ids.contains(shot.id) },
                        set: { on in
                            let next = on ? ids + [shot.id] : ids.filter { $0 != shot.id }
                            model.setJob(.rotate(next, seconds: seconds), mode: mode, camera: camera.id)
                        }))
                }
                Stepper("Stay on each for \(Int(seconds)) seconds", value: Binding(
                    get: { seconds },
                    set: { model.setJob(.rotate(ids, seconds: $0), mode: mode, camera: camera.id) }), in: 5...120, step: 5)
            }
        case .move(let id, let start):
            VStack(alignment: .leading, spacing: 4) {
                if camera.moves.isEmpty {
                    Text("Make a move for this camera first (Cameras tab).").foregroundStyle(Palette.muted)
                }
                Picker("Move", selection: Binding(get: { id }, set: { model.setJob(.move($0, start: start), mode: mode, camera: camera.id) })) {
                    Text("None").tag(UUID?.none)
                    ForEach(camera.moves) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                Picker("Starts", selection: Binding(get: { start }, set: { model.setJob(.move(id, start: $0), mode: mode, camera: camera.id) })) {
                    ForEach(MoveStart.allCases) { Text($0.title).tag($0) }
                }
            }
            .frame(minWidth: 200, idealWidth: 280, maxWidth: 280)
        case .stayPut:
            EmptyView()
        }
    }

    private func set(kind: CameraJob.Kind, from old: CameraJob) {
        let new: CameraJob = switch kind {
        case .follow: .follow(.medium)
        case .holdShot: .holdShot(nil)
        case .rotate: .rotate(camera.shots.map(\.id), seconds: 15)
        case .move: .move(camera.moves.first?.id, start: .whenLive)
        case .stayPut: .stayPut
        }
        if new.kind != old.kind { model.setJob(new, mode: mode, camera: camera.id) }
    }
}

// MARK: - Switcher

struct SwitcherSetup: View {
    @Environment(AppModel.self) private var model
    @State private var s = SwitcherConfig()
    /// How things were the last time the other make was chosen here.
    @State private var other: SwitcherConfig?

    var body: some View {
        Form {
            Section {
                Picker("Switcher", selection: Binding(get: { s.make }, set: { make in
                    let now = s
                    s.use(make, before: other)
                    other = now
                })) {
                    ForEach(SwitcherMake.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Use the switcher from Spotter", isOn: $s.enabled)
                TextField("Switcher address", text: $s.host, prompt: Text("the \(s.make == .ross ? "Carbonite" : "ATEM")'s IP address"))
                if s.make == .ross || (model.atem?.mixEffects ?? 1) > 1 || s.me > 1 {
                    Stepper("Program ME: \(s.me)", value: $s.me, in: s.make.mixEffects)
                }
                if s.make == .atem { atemConnection }
            } header: { Text(s.make.title) } footer: {
                if s.make == .ross {
                    Text("Spotter sends simple RossTalk commands (port \(String(s.port))). On a Carbonite Solo the program ME is usually 1.")
                } else {
                    Text("The address is in ATEM Setup, the app from Blackmagic. The ATEM has to be connected by its network port, not only USB. Nobody has tried this on a real ATEM yet. Please try it with no service running, and tell us how it goes on Spotter's GitHub page.")
                }
            }

            Section("When a button is pressed") {
                Picker("Change", selection: $s.smoothTakes) {
                    Text("Smooth mix").tag(true)
                    Text("Straight cut").tag(false)
                }
                .pickerStyle(.segmented)
                Stepper("Mix length: \(String(format: "%.1f", Double(s.transitionFrames) / 30)) seconds",
                        value: $s.transitionFrames, in: 6...90, step: 6)
                Picker("Name/caption button uses keyer", selection: $s.lowerThirdKey) {
                    Text("No caption button").tag(Int?.none)
                    ForEach(keyChoices(s.lowerThirdKey), id: \.self) { Text(s.make.keyName($0)).tag(Int?.some($0)) }
                }
                Toggle("Auto-switch during Worship", isOn: $s.autoSwitchWorship)
                Toggle("Auto-switch during the Invitation (never onto the congregation)", isOn: $s.autoSwitchInvitation)
                Toggle("Adjust mix speed by mode (slow dissolve in Worship/Prayer)", isOn: $s.modeBasedTransitions)
                Picker("Hold cameras still while this input is live", selection: $s.holdCamerasOnInput) {
                    Text("Never").tag(Int?.none)
                    ForEach(s.make.inputs, id: \.self) { Text("Input \($0)").tag(Int?.some($0)) }
                }
            }

            Section {
                ForEach(s.extraKeys) { k in
                    HStack {
                        TextField("Key name", text: Binding(
                            get: { s.extraKeys.first { $0.id == k.id }?.name ?? "" },
                            set: { val in
                                if let idx = s.extraKeys.firstIndex(where: { $0.id == k.id }) { s.extraKeys[idx].name = val }
                            }))
                        Picker("Keyer", selection: Binding(
                            get: { s.extraKeys.first { $0.id == k.id }?.keyNumber ?? 1 },
                            set: { val in
                                if let idx = s.extraKeys.firstIndex(where: { $0.id == k.id }) { s.extraKeys[idx].keyNumber = val }
                            })) {
                            ForEach(keyChoices(k.keyNumber), id: \.self) { Text(s.make.keyName($0)).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: s.make == .ross ? 90 : 170)
                        Button(role: .destructive) { s.extraKeys.removeAll { $0.id == k.id } } label: { Image(systemName: "trash") }
                    }
                }
                Button("Add a keyer button") {
                    let used = Set(s.extraKeys.map(\.keyNumber) + [s.lowerThirdKey].compactMap { $0 })
                    let free = keyChoices(nil).first { !used.contains($0) } ?? 1
                    s.extraKeys.append(SwitcherKeyConfig(name: free == 1 ? "Lyrics" : s.make.keyName(free), keyNumber: free))
                }
            } header: { Text("Extra keyers (Lyrics, Logo…)") } footer: {
                if s.make == .atem {
                    Text("Key 1 to 4 are the ATEM's upstream keys. They borrow the main mix to fade, so a camera change waits for them. Downstream keys fade by themselves, so use one of those for lyrics if you can.")
                }
            }

            KeyRepairSection(s: $s)

            Section {
                // Rows find their button by id, not by position: a name box still being edited
                // when its button is removed must not read past the end of the list (it crashed).
                ForEach(s.extraSources) { src in
                    HStack {
                        TextField("Button name", text: extraSource(src.id, \.name))
                        if s.make == .atem {
                            atemSourceMenu(src)
                        } else {
                            TextField("Ross source", text: extraSource(src.id, \.source), prompt: Text("IN:4"))
                                .frame(width: 120)
                        }
                        Button(role: .destructive) { s.extraSources.removeAll { $0.id == src.id } } label: { Image(systemName: "trash") }
                    }
                }
                HStack {
                    Button("Add a button") { s.extraSources.append(SwitcherButtonConfig(name: "Slides", source: "IN:4")) }
                    Button("Pull input names from switcher") {
                        model.updateSwitcher(s)
                        _ = model.discoverSwitcherInputs()
                        s = model.switcher
                    }
                    .disabled(!model.tallyIsReceiving)
                    .help(s.make == .ross ? "Read the input labels from Carbonite TSL tally" : "Read the input names from the ATEM")
                }
            } header: { Text("Other buttons (slides, video player…)") } footer: {
                Text(s.make == .atem ? "Cameras get a button automatically once their switcher input is set. For the rest, choose from what the ATEM has: its inputs, media players, colors and macros, or a picture to put on one of its outputs." : "Cameras get a button automatically once their switcher input is set. Sources are written the Ross way: IN:4 for input 4, MS:1 for media store 1, CC:1:01 for custom control, MEM:1:01 for a memory, or AUX:1:IN:4 for an aux screen. On a Carbonite Solo the HDMI inputs are IN:7, IN:8 and IN:9.")
            }

            if s.make == .ross {
                Section {
                    TextField("Listen for tally on port", value: $s.tallyPort, format: .number.grouping(.never))
                    if model.tallyIsReceiving {
                        Label("Receiving tally from the switcher", systemImage: "checkmark.circle.fill").foregroundStyle(Palette.preview)
                    } else if let p = model.tallyProblem {
                        Label(p, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Palette.onAir)
                    } else {
                        Label("No tally yet", systemImage: "circle.dashed").foregroundStyle(Palette.muted)
                    }
                    Text("""
                    Tally tells Spotter which camera is on the screen, even when someone uses the switcher's own buttons. \
                    To turn it on, on the Carbonite: MENU → SYSTEM → NEXT → NEXT → Device Config → Add. \
                    Choose an Ethernet slot, Type “SerialTally”, SubType “TSLUMD_1.0”, then set the IP address to this Mac's address, \
                    Port \(s.tallyPort), Transport UDP, and Confirm.
                    """)
                    .font(.callout).foregroundStyle(Palette.muted)
                } header: { Text("Tally (which camera is live)") }
            }

            ProgramFeedSection()

            Section {
                Button("Save switcher settings") { model.updateSwitcher(s) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .onAppear { s = model.switcher; other = nil }
        .onChange(of: model.switcher) { old, new in
            // Claude or a phone changed something while this page is open: don't save over it.
            if s == old {
                s = new
            } else if new.keyRepair.atemLook != old.keyRepair.atemLook, s.make == new.make, s.me == new.me, s.keyRepair.key == new.keyRepair.key {
                s.keyRepair.atemLook = new.keyRepair.atemLook
            }
        }
        .onDisappear { model.updateSwitcher(s) }
    }

    /// The keys to offer: what the connected ATEM really has, plus the one already chosen.
    private func keyChoices(_ chosen: Int?) -> [Int] {
        guard s.make == .atem, let keys = model.atem?.keys, !keys.isEmpty else { return Array(s.make.keys) }
        return Set(keys + [chosen].compactMap { $0 }).sorted()
    }

    @ViewBuilder
    private var atemConnection: some View {
        if model.switcher.make == .atem, let atem = model.atem {
            if atem.connected {
                Label("Connected to \(atem.model)", systemImage: "checkmark.circle.fill").foregroundStyle(Palette.preview)
            } else if let problem = atem.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Palette.onAir)
            } else {
                Label("Connecting…", systemImage: "circle.dashed").foregroundStyle(Palette.muted)
            }
        }
        Button("Save and connect") { model.updateSwitcher(s) }
            .disabled(!s.enabled || s.host.isEmpty || s == model.switcher)
    }

    private func atemSourceMenu(_ src: SwitcherButtonConfig) -> some View {
        let source = extraSource(src.id, \.source)
        let choices = model.atem?.choices ?? []
        return Menu {
            ForEach(choices) { c in Button(c.name) { source.wrappedValue = c.source } }
            if let outputs = model.atem?.outputs, outputs > 0 {
                Divider()
                ForEach(1...outputs, id: \.self) { n in
                    Menu("Put on output \(n)") {
                        ForEach(choices.filter { !$0.source.hasPrefix("MACRO") }) { c in
                            Button(c.name) { source.wrappedValue = "AUX:\(n):\(c.source)" }
                        }
                    }
                }
            }
            if choices.isEmpty {
                ForEach(1...8, id: \.self) { n in Button("Input \(n)") { source.wrappedValue = "IN:\(n)" } }
            }
        } label: {
            if s.make.understands(src.source) {
                Text(model.sourceName(src.source))
            } else {
                Label("Choose a new source", systemImage: "exclamationmark.triangle.fill")
            }
        }
        .frame(width: 230)
    }
}

/// Setup → Switcher → Keep lyrics looking right: what the lyrics key should be set to.
struct KeyRepairSection: View {
    @Environment(AppModel.self) private var model
    @Binding var s: SwitcherConfig

    var body: some View {
        Section {
            Toggle("Put the lyrics key right whenever lyrics come on", isOn: $s.keyRepair.enabled)
            if s.keyRepair.enabled {
                Picker("Lyrics are on", selection: $s.keyRepair.key) {
                    ForEach(keyChoices, id: \.self) { Text(s.make.keyName($0)).tag($0) }
                }
                if s.make == .atem { atemSettings } else { rossSettings }
                if let problem = model.switcherMessage {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Palette.onAir)
                }
            }
        } header: { Text("Keep lyrics looking right") } footer: {
            if s.make == .atem {
                Text("""
                Get the lyrics looking right on the screen once, then press Remember how lyrics look now. From then on Spotter \
                puts the key back that way each time lyrics come on, when Worship starts, and when you press Fix \(s.repairedKeyName). \
                If someone changes it while lyrics are up, Spotter tells you and leaves it to you. Changing the look on purpose? \
                Press Remember again afterwards. Try it with no service running.
                """)
            } else {
                Text("""
                If someone changes the lyrics key by accident on the switcher's panel, Spotter puts it back: each time lyrics \
                come on, when Worship starts, and when you press Fix \(s.repairedKeyName). Choosing the input the lyrics come in \
                on also fixes a wrong source, and (with tally) lets Spotter notice lyrics turned on at the panel. Spotter can't set \
                the key's transparency, clip, gain or mask by itself. A recording on the switcher covers those: see “Keep \
                lyrics looking right” in the install guide. Try it with no service running.
                """)
            }
        }
    }

    private var keyChoices: [Int] {
        guard s.make == .atem, let keys = model.atem?.keys, !keys.isEmpty else { return Array(s.make.keys) }
        return Set(keys + [s.keyRepair.key]).sorted()
    }

    private var tryButton: some View {
        Button("Save and try it now") {
            model.updateSwitcher(s)
            model.fixLyrics()
        }
        .disabled(!s.enabled || s.host.isEmpty || (s.make == .atem && s.keyRepair.atemLook == nil))
    }

    @ViewBuilder
    private var atemSettings: some View {
        LabeledContent("Remembered look", value: s.keyRepair.atemLook.map(model.describe) ?? "Nothing yet")
        if let look = s.keyRepair.atemLook, !look.coversEverything {
            Text("This kind of key has more settings than Spotter can put back. It looks after the source and the mask.")
                .font(.callout).foregroundStyle(Palette.muted)
        }
        Button("Remember how lyrics look now") {
            s.keyRepair.atemLook = model.lyricsLookNow(key: s.keyRepair.key)
            model.updateSwitcher(s)
        }
        .disabled(s.make != model.switcher.make || s.host != model.switcher.host || s.me != model.switcher.me || model.lyricsLookNow(key: s.keyRepair.key) == nil)
        .help("Spotter has to be connected to the ATEM")
        tryButton
    }

    @ViewBuilder
    private var rossSettings: some View {
        Picker("Blend (the key's Mode)", selection: $s.keyRepair.blend) {
            Text("Normal (most churches)").tag(KeyRepairConfig.Blend.normal)
            Text("Additive (adds light, like a blend mode)").tag(KeyRepairConfig.Blend.additive)
            Text("Full (a solid box)").tag(KeyRepairConfig.Blend.full)
            Text("Leave it alone").tag(KeyRepairConfig.Blend.leaveAlone)
        }
        Picker("Lyrics come in on", selection: $s.keyRepair.input) {
            Text("Not set").tag(Int?.none)
            ForEach(KeyRepairConfig.inputs, id: \.self) { Text("Input \($0)").tag(Int?.some($0)) }
        }
        Toggle("Also run a recording made on the switcher", isOn: Binding(
            get: { s.keyRepair.controlNumber != nil },
            set: { s.keyRepair.controlNumber = $0 ? 1 : nil }))
        if let number = s.keyRepair.controlNumber {
            Stepper("Bank \(s.keyRepair.controlBank)", value: $s.keyRepair.controlBank, in: KeyRepairConfig.banks)
            Stepper("Custom control \(number)", value: Binding(
                get: { number }, set: { s.keyRepair.controlNumber = $0 }), in: KeyRepairConfig.controls)
        }
        tryButton
    }
}

/// Setup → Switcher → Program feed: which Mac video input carries the switcher's program output.
struct ProgramFeedSection: View {
    @Environment(AppModel.self) private var model
    @State private var inputs: [String] = []
    @State private var formats: [String] = []

    var body: some View {
        Section {
            Toggle("Watch the program feed", isOn: Binding(
                get: { model.programFeed.enabled },
                set: { on in
                    var c = model.programFeed
                    c.enabled = on
                    if on && c.input.isEmpty { c.input = inputs.first { $0.localizedCaseInsensitiveContains("DeckLink") } ?? inputs.first ?? "" }
                    model.updateProgramFeed(c)
                }))
            Picker("Video input", selection: Binding(
                get: { model.programFeed.input },
                set: {
                    // Another input has its own formats, so start it on Automatic.
                    var c = model.programFeed; c.input = $0; c.format = ""; model.updateProgramFeed(c)
                    formats = ProgramFeedSource.formatChoices(for: $0)
                })) {
                Text("Choose…").tag("")
                ForEach(choices, id: \.self) { Text($0).tag($0) }
            }
            if !model.programFeed.input.isEmpty {
                Picker("Format", selection: Binding(
                    get: { model.programFeed.format },
                    set: { var c = model.programFeed; c.format = $0; model.updateProgramFeed(c) })) {
                    Text("Automatic").tag("")
                    ForEach(formatChoices, id: \.self) { Text($0).tag($0) }
                }
            }
            if model.programFeed.enabled {
                if let d = model.programDescription {
                    Label("On the screen now: \(d)", systemImage: model.programProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(model.programProblem ? Palette.onAir : Palette.preview)
                }
                if let s = model.programFeedStatus, model.programFrame == nil {
                    Text(s).font(.callout).foregroundStyle(Palette.muted)
                }
                if !model.programFeedDetails.isEmpty {
                    DisclosureGroup("What the input said") {
                        Text(model.programFeedDetails.joined(separator: "\n"))
                            .font(.caption.monospaced()).foregroundStyle(Palette.muted).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(model.programFeedDetails.joined(separator: "\n"), forType: .string)
                        }
                    }
                }
            }
            Text("""
            Plug a spare switcher output, or the stream feed, into this Mac (for example a DeckLink input). Spotter compares \
            it with each camera's picture to know which camera is on the screen when the switcher sends no tally, warns if \
            the feed goes black or freezes, and keeps a log of cuts (no pictures) to learn from. Spotter only watches. On \
            Automatic, Spotter works out the format itself. Choose a format (resolution and rate, for example 1080i59.94) to \
            make it ask for exactly what the switcher sends.
            """)
            .font(.callout).foregroundStyle(Palette.muted)
        } header: { Text("Program feed (what viewers see)") }
        .task {
            // Off the main thread: Blackmagic's driver can take a moment to list its inputs the first time.
            let input = model.programFeed.input
            let found = await Task.detached { (ProgramFeedSource.availableInputs(), ProgramFeedSource.formatChoices(for: input)) }.value
            inputs = found.0
            if model.programFeed.input == input { formats = found.1 }
        }
    }

    /// The input's formats, plus the saved one if the input doesn't list it right now.
    private var formatChoices: [String] {
        let saved = model.programFeed.format
        return saved.isEmpty || formats.contains(saved) ? formats : [saved] + formats
    }

    /// The Mac's inputs, plus the saved one if it isn't plugged in right now.
    private var choices: [String] {
        let saved = model.programFeed.input
        return saved.isEmpty || inputs.contains(saved) ? inputs : [saved] + inputs
    }
}

extension SwitcherSetup {
    fileprivate func extraSource(_ id: UUID, _ field: WritableKeyPath<SwitcherButtonConfig, String>) -> Binding<String> {
        Binding(get: { s.extraSource(id, field) }, set: { s.setExtraSource(id, field, to: $0) })
    }
}

// MARK: - Automation

struct AutomationSetup: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var cue = CueSyncConfig()
    @State private var remote = RemoteControlConfig()
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                Toggle("Switch modes automatically from ProPresenter", isOn: $cue.enabled)
                Button("Open Service connection setup") { openWindow(id: "service") }
                Picker("Worship lyrics keyer (optional)", selection: $cue.worshipKeyer) {
                    Text("Don't change keyers").tag(Int?.none)
                    ForEach(model.switcher.make.keys, id: \.self) { Text(model.switcher.make.keyName($0)).tag(Int?.some($0)) }
                }
                if let status = model.proPresenterStatus {
                    Text(status).font(.callout).foregroundStyle(Palette.muted)
                }
            } header: { Text("ProPresenter Cue Sync") } footer: {
                Text("Title matching runs when slide following is off. Configure the shared ProPresenter connection in Service.")
            }

            Section("Presentation title keywords") {
                TextField("Worship", text: $cue.worshipKeywords)
                TextField("Preaching", text: $cue.preachingKeywords)
                TextField("Announcements", text: $cue.announcementsKeywords)
                TextField("Prayer", text: $cue.prayerKeywords)
                TextField("Invitation", text: $cue.invitationKeywords)
            }

            Section {
                Toggle("Allow Stream Deck / Companion control", isOn: $remote.enabled)
                TextField("Listen on port", value: $remote.port, format: .number.grouping(.never))
                if let err = model.remoteControlProblem {
                    Label(err, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Palette.onAir)
                } else if remote.enabled {
                    Text("""
                    Send a web request (GET or POST) from Stream Deck or Companion:
                    • http://127.0.0.1:\(remote.port)/mode/preaching (or worship, announcements, prayer, manual)
                    • http://127.0.0.1:\(remote.port)/camera/1/pause (or resume, release, shot/Pulpit)
                    • http://127.0.0.1:\(remote.port)/camera/1/move/Pan%20band (play a move; camera/1/stop stops it)
                    • http://127.0.0.1:\(remote.port)/switcher/take/IN:1 (or cut, auto, ftb)
                    • http://127.0.0.1:\(remote.port)/key/1/toggle (or on, off)
                    • http://127.0.0.1:\(remote.port)/lyrics/fix (put the lyrics key right)
                    • http://127.0.0.1:\(remote.port)/record/start (or stop: press twice)
                    • http://127.0.0.1:\(remote.port)/stream/start (or stop: press twice each, because it's public)
                    • http://127.0.0.1:\(remote.port)/auto-switch/on (or off)
                    • http://127.0.0.1:\(remote.port)/learn/on (or off): watch the operators
                    • http://127.0.0.1:\(remote.port)/status

                    In a Ross DashBoard CustomPanel button (ogScript):
                    ogScript.asyncHTTPGet("http://127.0.0.1:\(remote.port)/mode/worship", null);
                    """)
                    .font(.caption.monospaced())
                    .foregroundStyle(Palette.muted)
                    .textSelection(.enabled)
                }
            } header: { Text("Stream Deck & Companion") }

            Section {
                Button("Save automation settings") {
                    model.updateCueSync(cue)
                    model.updateRemoteControl(remote)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if !loaded {
                cue = model.cueSync
                remote = model.remoteControl
                loaded = true
            }
        }
        .onDisappear {
            model.updateCueSync(cue)
            model.updateRemoteControl(remote)
        }
    }
}

// MARK: - Help

struct HelpPage: View {
    @Environment(Updates.self) private var updates

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("How Spotter works").font(.title2.weight(.bold))
                help("Pick the moment", "Tap Worship, Preaching, Announcements or Prayer as the service moves along. Each camera does the job set for that moment (Setup → Camera jobs). Number keys 1–5 work too.")
                help("Following people", "A camera set to “Follow a person” keeps whoever is up front nicely framed. It lets small movements go and moves smoothly, like a patient operator. To follow someone in particular, click them in that camera's picture: Spotter then follows them anywhere, even off the stage.")
                help("Staying on the right person", "Spotter remembers what the person it's following is wearing, so someone walking in front of them can't take the shot. If they disappear (behind the pulpit, or someone in the way), it waits up to 20 seconds and picks them up again when they reappear. With a pinned stage area (Setup → Cameras → Stage area), it only picks up people standing on the stage, and someone new has to stand there a couple of seconds first, so people walking in or finding their seats are ignored.")
                help("Shots and framing", "Setup → Camera jobs: for each part of the service, a following camera has a shot (Headshot, Close = chest up, Medium = waist up, Cowboy = mid-thigh up, Full = head to toe, or Wide), a headroom choice and where the person sits. Spotter finds the person's neck, shoulders and hips, so “waist up” really cuts at the waist. Automatic placement leaves room on the side they're facing once they've faced that way for a couple of seconds. Use Close sparingly, for singers and speakers.")
                help("People who move around", "The shot you choose is the tightest Spotter will go. If the person paces or walks across the stage, Spotter widens the shot by one size, or three if they keep roaming, so they stay comfortably in it, then eases back in once they've settled for a while. Every move eases in and out gently, like a good operator on the joystick.")
                help("Learn mode", "Press Learn at the top before a service and turn on “Watch the operators”. Spotter keeps its hands off every camera and the switcher, and notes how the volunteers run them, with pictures. Keep pressing the service moments as usual, so it knows which part of the service each shot belongs to. Turn it off afterwards (it also stops after 4 hours): Spotter writes two reports, a direct one for leaders and a gentle one to share with volunteers, and never names anyone. It learns only from the good choices: with “Let Spotter change framing and timing” on, it updates the shot, headroom and placement of cameras set to follow, and the worship hold time, each with Undo. The shots the operators kept coming back to show as shot styles, with Save as shot or Save as move. “Learn quietly” also learns whenever a camera is run by hand during a normal service.")
                help("Recording and going live", "Setup → Recording: add a HyperDeck, a Web Presenter or a Streaming Encoder, or turn on the ATEM's own recorder and stream. Press Record on the main window when you want to start; Stop and Go live ask first. Spotter never starts or stops them by itself. It warns you if a part of the service is on and nothing is recording, if a recorder or the stream stops, if the disks are filling up, and if it's still recording 10 minutes after you press Hands Off.")
                help("Finding cameras and switchers", "Setup → Cameras → Find devices looks around your network and lists the cameras, the switcher (Ross or ATEM), the HyperDecks and the Web Presenter or Streaming Encoder it finds. Press Add on one and Spotter connects it, trying the makers' factory logins so it works even if no password has been set. If a camera is still on its factory password, Spotter shows an orange note (and tells Claude) so the church knows it can be changed — it keeps working either way. Spotter also has a quiet look each time it starts; you can turn that off. Claude can do all of this too: ask it to find devices and add one.")
                help("When a camera is on air", "If a camera is on the screen, Spotter only makes small, slow corrections and never jumps to another shot. Shot changes wait until the camera is off air.")
                help("Joysticks still work", "If someone moves a camera with the joystick, Spotter notices and leaves that camera alone for a few seconds. “Pause this camera” stops Spotter on it until you press “Let Spotter drive”. The “Hands Off” mode lets go of every camera.")
                help("Seeing the cameras", "The cameras resize to fit the window. To look at one camera big, pick it along the top (next to Setup) or click the arrows in its corner; the others stay small down the side. “All cameras” or Esc goes back.")
                help("The switcher strip", "Tap a picture at the bottom to put it on the screen. Red means it's on the screen now, green means it's next up on the switcher.")
                VStack(alignment: .leading, spacing: 6) {
                    Text("Updates").font(.headline)
                    Text(updates.isOn
                         ? "This is Spotter \(updates.currentVersion) (build \(updates.currentBuild)). New versions download by themselves and install the next time Spotter is closed, so they never interrupt a service."
                         : "This is Spotter \(updates.currentVersion) (build \(updates.currentBuild)). This copy was built from the source, so it doesn't update itself.")
                        .foregroundStyle(Palette.muted)
                    if let v = updates.readyVersion {
                        Label("Version \(v) is ready and will install when Spotter closes.", systemImage: "arrow.down.circle")
                            .foregroundStyle(Palette.preview)
                    }
                    if let p = updates.lastProblem {
                        Label("Last update check: \(p)", systemImage: "exclamationmark.triangle").foregroundStyle(Palette.muted).font(.callout)
                    }
                    if updates.isOn { Button("Check for updates now") { updates.checkNow() } }
                }
                .padding(.bottom, 6)
                help("Practice at home", "Setup → Cameras → Add camera → Practice camera uses this Mac's own camera. Walk around in front of it and watch Spotter follow you. Turn on “Pretend it's on air” to see the gentler on-air behaviour.")
            }
            .padding()
            .frame(maxWidth: 720, alignment: .leading)
        }
    }

    private func help(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(body).foregroundStyle(Palette.muted)
        }
    }
}
