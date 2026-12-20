import SpotterCore
import SwiftUI

enum Palette {
    static let background = Color(red: 0.07, green: 0.075, blue: 0.09)
    static let panel = Color(red: 0.11, green: 0.115, blue: 0.135)
    static let raised = Color(red: 0.16, green: 0.165, blue: 0.19)
    static let accent = Color(red: 0.96, green: 0.70, blue: 0.29)
    static let onAir = Color(red: 0.90, green: 0.25, blue: 0.27)
    static let preview = Color(red: 0.22, green: 0.70, blue: 0.43)
    static let muted = Color.white.opacity(0.55)
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(Updates.self) private var updates
    @Environment(\.openWindow) private var openWindow
    /// The camera whose page is open, or empty for all cameras.
    @SceneStorage("bigCamera") private var bigCameraRaw = ""
    @SceneStorage("operatorWorkspace") private var workspace = OperatorWorkspace.guide
    @SceneStorage("showCameraConsole") private var console = false
    @State private var confirmInstall = false

    private var bigCamera: Binding<UUID?> {
        Binding(get: {
            guard let id = UUID(uuidString: bigCameraRaw), model.camera(id) != nil else { return nil }
            return id
        }, set: { bigCameraRaw = $0?.uuidString ?? "" })
    }

    /// For checking the layout: SPOTTER_TEST_BIG=2 opens the second camera's page (SPOTTER_TEST_TAB=picture
    /// or following opens that part of it).
    private func applyTestBigCamera() {
        guard let n = ProcessInfo.processInfo.environment["SPOTTER_TEST_BIG"].flatMap(Int.init),
              model.settings.cameras.indices.contains(n - 1) else { return }
        console = true
        bigCameraRaw = model.settings.cameras[n - 1].id.uuidString
    }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 800 || geo.size.width < 1100
            VStack(spacing: 0) {
                header(compact: compact, narrow: geo.size.width < 1000)
                if console {
                    ModeBar(compact: compact).padding(.horizontal, 20).padding(.bottom, 8)
                }
                ServiceControls().padding(.horizontal, 20).padding(.bottom, 4)
                RecordingBar().padding(.horizontal, 20).padding(.bottom, 8)
                if console {
                    CameraArea(bigCamera: bigCamera)
                        .padding(.horizontal, 20)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if model.switcher.enabled {
                        SwitcherStrip(compact: compact).padding(.horizontal, 20).padding(.top, 10)
                    }
                } else {
                    OperatorDesk(guide: workspace == .guide)
                        .id(workspace)
                        .padding(.horizontal, 16)
                }
            }
            .padding(.bottom, compact ? 12 : 16)
        }
        // The header shares the top strip with the window's close/minimise buttons.
        .ignoresSafeArea(.container, edges: .top)
        .background(Palette.background)
        .task {
            try? await Task.sleep(for: .seconds(1))
            applyTestBigCamera()
            model.startTestSurveyIfAsked()
            // For checking a window's layout: SPOTTER_TEST_OPEN=learn (or service, setup) opens it.
            if let id = ProcessInfo.processInfo.environment["SPOTTER_TEST_OPEN"], ["learn", "service", "setup"].contains(id) {
                openWindow(id: id)
            }
        }
        .background {
            // Esc goes back to showing every camera the same size.
            if console {
                Button("") {
                    if bigCamera.wrappedValue == nil { console = false }
                    else { bigCamera.wrappedValue = nil }
                }
                .keyboardShortcut(.cancelAction).opacity(0)
            }
        }
    }

    private func header(compact: Bool, narrow: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Spotter")
                .font(.system(size: compact ? 18 : 22, weight: .bold, design: .rounded))
                .fixedSize()
                .padding(.leading, 66) // room for the window's close/minimise buttons
            if console {
                Button { console = false } label: {
                    Label(workspace.rawValue, systemImage: "chevron.left")
                }
                if model.settings.cameras.count > 1 {
                    viewPicker.pickerStyle(.menu).frame(maxWidth: 160)
                }
            } else {
                Picker("Workspace", selection: $workspace) {
                    ForEach(OperatorWorkspace.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Button { console = true } label: {
                    Label("Cameras", systemImage: "square.grid.2x2")
                }.help("All cameras, direct switching and hardware controls")
            }
            if !narrow {
                ViewThatFits(in: .horizontal) {
                    Text(model.mode.explanation).fixedSize()
                    EmptyView()
                }.font(.callout).foregroundStyle(Palette.muted).layoutPriority(-1)
            }
            Spacer(minLength: 8)
            if let pp = model.proPresenterStatus {
                Label(pp, systemImage: "play.rectangle")
                    .font(.caption)
                    .foregroundStyle(model.cueConnection == "ProPresenter connected" ? Palette.preview : Palette.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(pp)
            }
            if let v = updates.readyVersion {
                Label("Update \(v) is ready", systemImage: "arrow.down.circle")
                    .font(.caption)
                    .foregroundStyle(Palette.preview)
                    .lineLimit(1)
                    .help("A new version of Spotter has downloaded. It installs by itself next time Spotter is quit, or now with Install now.")
                Button("Install now") { confirmInstall = true }
                    .controlSize(.small)
                    .disabled(model.cameraIsLive)
                    .help(model.cameraIsLive
                          ? "A camera is live on the screen. Install the update when nothing is live, or it installs when Spotter quits."
                          : "Close Spotter, install \(v) and open it again (about 10 seconds).")
                    .confirmationDialog("Install \(v) now?", isPresented: $confirmInstall) {
                        Button("Install and reopen Spotter") {
                            if !model.cameraIsLive { updates.installNow() }
                        }
                        Button("Not now", role: .cancel) {}
                    } message: {
                        Text("Spotter closes, updates and opens again by itself in about 10 seconds. Cameras hold still meanwhile, and phones reconnect on their own.")
                    }
            }
            Group {
                Button { openWindow(id: "service") } label: { Label("Service", systemImage: "checklist") }
                Button { openWindow(id: "learn") } label: {
                    Label(model.isLearningService ? "Learning" : "Learn", systemImage: model.isLearningService ? "eye.fill" : "eye")
                }
                .tint(model.isLearningService ? Palette.accent : nil)
                Button {
                    openWindow(id: "setup")
                } label: {
                    Label("Setup", systemImage: "gearshape")
                }
            }
            .modifier(IconsWhenNarrow(narrow: narrow))
            .controlSize(compact ? .regular : .large)
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, compact ? 8 : 12)
    }

    /// Keep the camera picker compact beside the workspace selector.
    private var viewPicker: some View {
        Picker("Show", selection: bigCamera) {
            Text("All cameras").tag(UUID?.none)
            ForEach(model.settings.cameras) { c in Text(c.name).tag(UUID?.some(c.id)) }
        }
        .labelsHidden()
        .help("Show every camera the same size, or one camera's page with all its controls (Esc goes back to all)")
    }
}

/// Leaves the words off buttons when the window is too narrow for them.
private struct IconsWhenNarrow: ViewModifier {
    let narrow: Bool
    func body(content: Content) -> some View {
        if narrow { content.labelStyle(.iconOnly) } else { content.labelStyle(.titleAndIcon) }
    }
}

/// The big buttons for the moments of the service.
struct ModeBar: View {
    @Environment(AppModel.self) private var model
    var compact = false
    var director = false

    var body: some View {
        HStack(spacing: compact ? 8 : 10) {
            ForEach(ServiceMode.serviceModes) { m in
                let selected = model.mode == m
                let number = ServiceMode.serviceModes.firstIndex(of: m)! + 1
                Button {
                    model.setMode(m)
                } label: {
                    VStack(spacing: compact ? 3 : 6) {
                        if !director { Image(systemName: m.symbol).font(.system(size: compact ? 17 : 22, weight: .semibold)) }
                        Text(m.title).font(.system(size: compact ? 14 : 17, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: director ? 34 : compact ? 50 : 72)
                    .foregroundStyle(selected ? Color.black : Color.white)
                    .background(selected ? (m == .manual ? Color.white : director ? Color.cyan : Palette.accent) : Palette.raised,
                                in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(selected ? 0 : 0.08)))
                    .contentShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: [])
                .help("\(m.explanation) (key \(number))")
            }
        }
    }
}

/// The middle of the window: every camera sized to fit, or one camera's own page.
struct CameraArea: View {
    @Environment(AppModel.self) private var model
    @Binding var bigCamera: UUID?

    var body: some View {
        let cams = model.settings.cameras
        if cams.isEmpty {
            ContentUnavailableView("No cameras yet", systemImage: "video.slash",
                                   description: Text("Open Setup to add your cameras or the practice camera."))
        } else if let id = bigCamera, let big = cams.first(where: { $0.id == id }) {
            CameraPage(camera: big, others: cams.filter { $0.id != id }, bigCamera: $bigCamera)
                .id(id)
        } else {
            FitGrid(cameras: cams, bigCamera: $bigCamera)
        }
    }
}

/// All cameras the same size, as big as the window allows. Scrolls if the window is too small.
struct FitGrid: View {
    let cameras: [CameraConfig]
    @Binding var bigCamera: UUID?
    private let spacing = 14.0

    var body: some View {
        GeometryReader { geo in
            let plan = GridPlan.best(count: cameras.count, width: geo.size.width, height: geo.size.height,
                                     spacing: spacing, chrome: CameraTile.chrome)
            let rows = stride(from: 0, to: cameras.count, by: plan.columns).map {
                Array(cameras[$0..<min($0 + plan.columns, cameras.count)])
            }
            let grid = VStack(spacing: spacing) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: spacing) {
                        ForEach(row) { c in
                            CameraTile(camera: c) { bigCamera = c.id }
                                .frame(width: plan.tileWidth)
                        }
                    }
                }
            }
            if plan.fits {
                grid.frame(width: geo.size.width, height: geo.size.height)
            } else {
                ScrollView(.vertical) {
                    grid.frame(width: geo.size.width)
                }
                .scrollIndicators(.visible)
            }
        }
    }
}
