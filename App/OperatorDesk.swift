import SpotterCore
import SwiftUI

enum OperatorWorkspace: String, CaseIterable {
    case guide = "Service Guide", director = "Director"
}

/// Both desks stage a camera locally. Only the explicit take goes to the switcher.
struct OperatorDesk: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let guide: Bool
    @State private var staged: SwitcherButtonConfig?
    @State private var inspecting: UUID?
    @State private var pending: WorkspaceTake?

    private var accent: Color { guide ? Color(red: 0.06, green: 0.35, blue: 0.29) : .cyan }
    private var inputs: [SwitcherButtonConfig] {
        WorkspaceTake.sources(model.switcherButtons, make: model.switcher.make)
    }

    private var live: SwitcherButtonConfig? {
        guard model.deskProgram.count == 1 else { return nil }
        return model.switcherButtons.first { button in
            model.switcher.make.tallyNumber(button.source) == model.deskProgram.first
        }
    }

    private var choice: WorkspaceTake? {
        let suggestion = guide ? inputs.first { RossTalk.inputNumber($0.source) == model.suggestedInput } : nil
        guard let button = staged ?? suggestion, inputs.contains(button), button != live else { return nil }
        return WorkspaceTake(button: button, program: model.deskProgram, mode: model.mode,
                             rehearsal: model.rehearsal, make: model.switcher.make, mix: model.switcher.smoothTakes)
    }

    private var physicalProgram: String {
        guard model.workspaceProgram.count == 1, let id = model.workspaceProgram.first else { return "unconfirmed" }
        return inputs.first { RossTalk.inputNumber($0.source) == id }?.name ?? "Input \(id)"
    }

    private var notice: String? {
        if let problem = model.workspaceOutput.problem { return problem }
        if let request = model.workspaceOutput.pending {
            return "Waiting for the switcher to confirm \(request.choice.button.name)…"
        }
        if !model.switcher.enabled { return "Connect a switcher to put shots on air." }
        if inputs.isEmpty { return "Assign switcher inputs to your cameras in Setup." }
        if model.autoArmed { return "Auto-switch is armed. Disarm it to take a shot here." }
        if model.rehearsal { return "Simulated program only · Actual switcher output: \(physicalProgram)" }
        if model.deskProgram.count != 1 {
            return "Waiting for one confirmed on-air source. Check tally in Service."
        }
        return nil
    }

    private var layout: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 980 || geo.size.height < 570
            VStack(spacing: 0) {
                deskTools
                if let inspecting, let camera = model.camera(inspecting) {
                    CameraPage(camera: camera, others: model.settings.cameras.filter { $0.id != inspecting },
                               bigCamera: $inspecting, adjustingOnly: true)
                        .id(inspecting)
                        .padding(12)
                        .background(Palette.background)
                        .environment(\.colorScheme, .dark)
                        .tint(Palette.accent)
                        .background {
                            Button("Return to workspace") { self.inspecting = nil }
                                .keyboardShortcut(.cancelAction).opacity(0)
                        }
                } else {
                    desk(geo: geo, compact: compact)
                }
            }
        }
        .background(guide ? Color(red: 0.98, green: 0.975, blue: 0.95) : Color(red: 0.04, green: 0.07, blue: 0.11),
                    in: RoundedRectangle(cornerRadius: 14))
        .environment(\.colorScheme, guide ? .light : .dark)
        .tint(accent)
    }

    private var showWarning: Binding<Bool> {
        Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
    }

    var body: some View {
        layout
            .onChange(of: guide) { inspecting = nil; pending = nil }
            .onChange(of: model.mode) { staged = nil }
            .onChange(of: model.workspaceOutput.completed) { old, new in
                guard new > old, !guide, let previous = model.workspaceOutput.previous else { return }
                staged = inputs.first { RossTalk.inputNumber($0.source) == previous }
            }
            .onChange(of: model.rehearsal) { staged = nil }
            // The director readied a source by voice (or took one, which clears it).
            .onChange(of: model.voiceStageCount) {
                staged = model.voiceStagedID.flatMap { id in inputs.first { $0.id == id } }
            }
            .onChange(of: inputs) { staged = nil }
            .onChange(of: model.deskProgram) {
                if staged == live || (!model.rehearsal && !model.tallyIsReceiving) { staged = nil }
            }
            .onChange(of: choice) { pending = nil }
            .alert(Text("Take this source live?"),
                   isPresented: showWarning, presenting: pending) { take in
                Button("Take \(take.button.name) anyway") { model.takeFromWorkspace(take) }
                Button("Cancel", role: .cancel) {}
            } message: { take in
                Text(warning(take) ?? "Confirm that the picture is ready.")
            }
    }

    private func warning(_ take: WorkspaceTake) -> String? {
        if take.rehearsal { return nil }
        if let reason = model.takeWarning(for: take.button.source) { return reason }
        if model.snapshots[take.button.id]?.frame == nil {
            return "No local picture for \(take.button.name). Check the switcher monitor before continuing."
        }
        return nil
    }

    private var deskTools: some View {
        HStack(spacing: 12) {
            if let inspecting, model.camera(inspecting) != nil {
                Button("Done") { self.inspecting = nil }
                Label("On air · " + physicalProgram, systemImage: "dot.radiowaves.left.and.right")
                    .lineLimit(1)
            } else if !model.settings.cameras.isEmpty {
                Menu {
                    ForEach(model.settings.cameras) { camera in
                        Button(camera.name) { inspecting = camera.id }
                    }
                } label: {
                    Label("Adjust camera", systemImage: "slider.horizontal.3")
                }.fixedSize().help("Movement, saved shots, picture and following")
            }
            Spacer(minLength: 0)
            DirectorVoiceLine()
            if model.switcher.enabled {
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        AutoSwitchControl().disabled(model.isSendingSwitcherCommand)
                        SwitcherOverlays()
                    }.fixedSize().padding(.vertical, 3)
                }
                .defaultScrollAnchor(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14).frame(height: 40)
        .background(accent.opacity(0.065))
    }

    private func desk(geo: GeometryProxy, compact: Bool) -> some View {
        let height = geo.size.height - 40 - (notice == nil ? 0 : 30)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let notice {
                    HStack {
                        Label(notice, systemImage: "info.circle")
                        if !model.switcher.enabled || inputs.isEmpty {
                            Button("Open Setup") { openWindow(id: "setup") }
                        } else if !model.rehearsal && model.deskProgram.count != 1 && !model.workspaceOutput.blocked {
                            Button("Check tally") { openWindow(id: "service") }
                        }
                        if model.workspaceOutput.problem != nil {
                            Button("I checked Program") { model.acknowledgeTakeProblem() }
                        }
                        if model.autoArmed {
                            Button("Disarm") { model.setAutoArmed(false) }
                        }
                    }
                }
                ForEach([model.switcherTrouble, model.lyricsWarning, model.tallyProblem].compactMap { $0 }, id: \.self) {
                    Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                if guide {
                    HStack(alignment: .top, spacing: 18) {
                        plan(compact: compact, available: height)
                            .frame(width: compact ? 170 : 230)
                        Divider()
                        VStack(alignment: .leading, spacing: 12) {
                            Text(model.mode.title).font(.system(size: compact ? 26 : 34, design: .serif))
                            HStack(alignment: .top, spacing: 10) {
                                program
                                ScrollView {
                                    sources(vertical: true)
                                }
                                .frame(width: compact ? 124 : 196)
                            }
                            .frame(height: max(165, height - (compact ? 151 : 182)))
                            actions
                        }
                    }
                } else {
                    HStack(spacing: 14) {
                        monitor("Preview · Local", button: choice?.button, program: false)
                        program
                    }
                    .frame(height: max(120, height - (compact ? 245 : 264)))
                    ScrollView(.horizontal) { sources(vertical: false) }
                    actions
                    ModeBar(compact: true, director: true)
                }
            }
            .padding(compact ? 12 : 20)
            .frame(maxWidth: .infinity, minHeight: geo.size.height - 40, alignment: .topLeading)
        }
    }

    private func cueRow(_ cue: ServiceCue) -> some View {
        let next = cue.id == model.nextCue?.id
        let progress = model.cueProgress
        let skipped = progress.skipped.contains(cue.id)
        let last = progress.lastRun == cue.id
        let done = progress.completed.contains(cue.id)
        let status = next ? "Next" : skipped ? "Skipped" : last ? "Last run" : done ? "Done" : "Upcoming"
        let icon = next ? "arrow.right.circle.fill" : skipped ? "forward.end" : done ? "checkmark.circle" : "circle"
        return Label {
            VStack(alignment: .leading, spacing: 2) {
                if next || skipped || last {
                    HStack {
                        Text(status.uppercased())
                        if last, let start = model.cueStartedAt {
                            Text(start, style: .timer).monospacedDigit()
                                .help("Elapsed time since this cue ran")
                        }
                    }.font(.caption2.bold())
                }
                Text(cue.title.isEmpty ? "Untitled cue" : cue.title)
                    .fontWeight(next || last ? .semibold : .regular)
            }
        } icon: { Image(systemName: icon) }
        .foregroundStyle(next ? accent : Color.secondary)
        .accessibilityLabel("\(status): \(cue.title)")
    }

    private func plan(compact: Bool, available: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 9) {
            if !model.settings.cues.isEmpty {
                HStack {
                    Text("Run of show").font(.headline)
                    Spacer()
                    let cues = model.settings.cues
                    let processed = cues.filter { model.cueProgress.completed.contains($0.id) }.count
                    Text("\(processed)/\(cues.count)").monospacedDigit().foregroundStyle(.secondary)
                        .help("Cues run or skipped")
                }
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(model.settings.cues) { cue in
                                cueRow(cue)
                                    .id(cue.id)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: min(compact ? 135 : 200, max(68, available - (compact ? 270 : 375))))
                    .onChange(of: model.nextCue?.id, initial: true) {
                        if let id = model.nextCue?.id { reader.scrollTo(id, anchor: .center) }
                    }
                }
                Divider()
            } else {
                Button { openWindow(id: "service") } label: {
                    Label("Plan the service", systemImage: "list.bullet.rectangle")
                }
                .help("Add cues or import a plan in Run of show")
            }
            Text("Service moments").font(.headline)
            ForEach(Array(ServiceMode.serviceModes.enumerated()), id: \.element.id) { index, mode in
                Button { model.setMode(mode) } label: {
                    Label(mode.title, systemImage: mode.symbol)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(compact ? 6 : 9)
                        .foregroundStyle(mode == model.mode ? .white : accent)
                        .background(mode == model.mode ? accent : accent.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [])
                .help(mode.explanation)
            }
        }
    }

    private var programLabel: String {
        if model.rehearsal && model.deskProgram.isEmpty { return "No shot yet" }
        if model.deskProgram.count > 1 { return "Multiple sources" }
        if let input = model.deskProgram.first { return "Input \(input)" }
        return "Unconfirmed"
    }

    private var program: some View {
        monitor(model.rehearsal ? "Program · Simulated" : model.programWatcher == nil ? "Program · Source" : "Program · Feed",
                button: live, program: true)
    }

    private func monitor(_ title: String, button: SwitcherButtonConfig?, program: Bool) -> some View {
        let output = program && !model.rehearsal && model.programWatcher != nil
        let frame = output ? model.programFrame : button.flatMap { model.snapshots[$0.id]?.frame }
        let edge: Color = button == nil ? .secondary : program ? (model.rehearsal ? Palette.accent : Palette.onAir) : Palette.preview
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title.uppercased()).font(.system(.caption, design: .monospaced).bold())
                Spacer()
                Text(button?.name ?? (program ? programLabel : "Select a source")).bold()
            }.lineLimit(1)
            ZStack {
                Color.black
                if let frame {
                    VideoLayerView(frame: frame)
                } else {
                    Text(output ? model.programFeedStatus ?? "Waiting for program feed" :
                            button == nil ? (program ? (model.rehearsal ? "Simulate a shot to see it here" : "Check the switcher monitor") : "Choose a shot below") : "No local picture")
                        .foregroundStyle(.white)
                }
                if output && model.programProblem {
                    Text(model.programDescription ?? "Check program feed").padding(8).background(.red).foregroundStyle(.white)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(edge, lineWidth: 3))
        }.frame(maxWidth: .infinity)
    }

    private func sources(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            ForEach(Array(inputs.enumerated()), id: \.element.id) { index, camera in
                if !vertical || camera != live {
                    let onAir = model.deskProgram.contains(RossTalk.inputNumber(camera.source) ?? -1)
                    let selected = choice?.button == camera
                    let selectionLabel = guide && staged == nil ? "Suggested" : "Local"
                    let prefix = onAir ? (model.rehearsal ? "Simulated · " : "On air · ") : selected ? "\(selectionLabel) · " : ""
                    let tile = ZStack(alignment: .bottomLeading) {
                        Color.black
                        if let frame = model.snapshots[camera.id]?.frame {
                            VideoLayerView(frame: frame)
                        } else {
                            Image(systemName: model.camera(camera.id) == nil ? "rectangle.on.rectangle" : "video.slash")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        Text(prefix + camera.name)
                            .font(.caption.bold()).lineLimit(1).padding(5).background(.black.opacity(0.8))
                    }
                    .foregroundStyle(.white)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .frame(width: vertical ? nil : 140)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(
                        onAir ? (model.rehearsal ? Palette.accent : Palette.onAir) : selected ? Palette.preview : .clear, lineWidth: 3))
                    if onAir {
                        tile
                    } else {
                        Button { staged = camera } label: { tile }
                            .buttonStyle(.plain)
                            .disabled(model.workspaceOutput.pending != nil)
                            .keyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command) : nil)
                            .help("Inspect \(camera.name) locally without changing the switcher")
                            .contextMenu {
                                if model.camera(camera.id) != nil {
                                    Button("Adjust \(camera.name)") { inspecting = camera.id }
                                }
                            }
                    }
                }
            }
        }
    }

    private var actionDetail: String {
        if let staged {
            if model.snapshots[staged.id]?.frame == nil { return "Check \(staged.name) on the switcher." }
            return staged.name + " · Local preview only"
        }
        if guide, choice != nil, let reason = model.directorReason { return reason }
        if inputs.isEmpty { return "Use Adjust camera to check framing." }
        if inputs.count == 1 && live == inputs.first { return "The only available input is already on air." }
        return "Select a source to check its shot before taking it."
    }

    private var actions: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(staged != nil ? "Your choice" : guide ? (choice == nil ? "Choose a shot" : "Spotter’s suggestion") : "Local preview").bold()
                Text(actionDetail)
                    .foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            if staged != nil && model.workspaceOutput.pending == nil {
                Button("Cancel") { staged = nil }
                    .keyboardShortcut(.cancelAction)
            }
            if !guide {
                Picker("Transition", selection: Binding(get: { model.switcher.smoothTakes }, set: { mix in
                    var config = model.switcher
                    config.smoothTakes = mix
                    model.updateSwitcher(config)
                })) {
                    Text("Mix").tag(true)
                    Text("Cut").tag(false)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 125)
            }
            if let take = choice {
                let verb = take.rehearsal ? "Simulate" : guide ? "Show" : take.mix ? "Mix to" : "Cut to"
                Button("\(verb) \(take.button.name)") {
                    if warning(take) != nil { pending = take }
                    else { model.takeFromWorkspace(take) }
                }
                .buttonStyle(DeskTakeStyle(guide: guide, accent: accent))
                .disabled(model.workspaceOutput.blocked || !model.switcher.enabled || model.isSendingSwitcherCommand || model.autoArmed ||
                          !take.isAvailable(buttons: inputs, program: model.deskProgram))
            }
        }
        .padding(12)
        .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct DeskTakeStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    let guide: Bool
    let accent: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).lineLimit(1)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .foregroundStyle(guide ? Color.white : Color.black)
            .background(accent, in: RoundedRectangle(cornerRadius: 8))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}
