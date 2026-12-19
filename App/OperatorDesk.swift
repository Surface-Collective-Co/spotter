import SpotterCore
import SwiftUI

enum OperatorWorkspace: String, CaseIterable {
    case guide = "Service Guide", director = "Director", cameras = "Cameras"
}

/// Both desks stage a camera locally. Only the explicit take goes to the switcher.
struct OperatorDesk: View {
    @Environment(AppModel.self) private var model
    let guide: Bool
    @State private var staged: SwitcherButtonConfig?
    @State private var pending: WorkspaceTake?

    private var accent: Color { guide ? Color(red: 0.06, green: 0.35, blue: 0.29) : .cyan }
    private var cameras: [SwitcherButtonConfig] {
        model.settings.cameras.compactMap { camera in
            guard let input = camera.switcherInput, model.switcher.make.inputs.contains(input) else { return nil }
            return SwitcherButtonConfig(id: camera.id, name: camera.name, source: RossTalk.input(input))
        }
    }

    private var live: SwitcherButtonConfig? {
        guard model.workspaceProgram.count == 1 else { return nil }
        return model.switcherButtons.first { button in
            model.switcher.make.tallyNumber(button.source) == model.workspaceProgram.first
        }
    }

    private var choice: WorkspaceTake? {
        let suggestion = guide ? cameras.first { RossTalk.inputNumber($0.source) == model.suggestedInput } : nil
        guard let button = staged ?? suggestion, cameras.contains(button) else { return nil }
        return WorkspaceTake(button: button, program: model.workspaceProgram, mode: model.mode,
                             rehearsal: model.rehearsal, make: model.switcher.make, mix: model.switcher.smoothTakes)
    }

    private var notice: String? {
        if !model.switcher.enabled { return "Set up a switcher in Setup to show a camera on air." }
        if cameras.isEmpty { return "Assign switcher inputs to your cameras in Setup." }
        if model.autoArmed { return "Auto-switch is armed. Disarm it to take a shot here." }
        if model.rehearsal { return "Rehearsal · Simulated takes appear in the Service timeline." }
        if model.workspaceProgram.count != 1 {
            return "Waiting for one confirmed on-air source. Check tally in Service."
        }
        return nil
    }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 980 || geo.size.height < 570
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let notice {
                        HStack {
                            Label(notice, systemImage: "info.circle")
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
                            ScrollView { plan }.frame(width: compact ? 170 : 230, height: max(325, geo.size.height - 64))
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
                                .frame(height: max(175, geo.size.height - 205))
                                actions
                            }
                        }
                    } else {
                        HStack(spacing: 14) {
                            monitor("Preview · Local", button: choice?.button, program: false)
                            program
                        }
                        .frame(height: max(130, geo.size.height - 292))
                        ScrollView(.horizontal) { sources(vertical: false) }
                        actions
                        ModeBar(compact: true, director: true)
                    }
                }
                .padding(compact ? 12 : 20)
                .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .topLeading)
            }
        }
        .background(guide ? Color(red: 0.98, green: 0.975, blue: 0.95) : Color(red: 0.04, green: 0.07, blue: 0.11),
                    in: RoundedRectangle(cornerRadius: 14))
        .environment(\.colorScheme, guide ? .light : .dark)
        .tint(accent)
        .onChange(of: model.mode) { staged = nil }
        .onChange(of: model.rehearsal) { staged = nil }
        .onChange(of: cameras) { staged = nil }
        .onChange(of: model.workspaceProgram) {
            if staged == live { staged = nil }
        }
        .onChange(of: choice) { pending = nil }
        .alert("Take this camera live?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { take in
            Button("Take \(take.button.name) anyway") { model.takeFromWorkspace(take) }
            Button("Cancel", role: .cancel) {}
        } message: { take in
            Text(model.takeWarning(for: take.button.source) ?? "Confirm that the picture is ready.")
        }
    }

    private var plan: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !model.settings.cues.isEmpty {
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Run of show").font(.headline)
                            ForEach(model.settings.cues) { cue in
                                let next = cue.id == model.nextCue?.id
                                Label(cue.title, systemImage: next ? "arrow.right.circle.fill" :
                                        model.completedCues.contains(cue.id) ? "minus.circle" : "circle")
                                    .fontWeight(next ? .bold : .regular)
                                    .foregroundStyle(next ? accent : .secondary)
                                    .accessibilityLabel(next ? "Next cue: \(cue.title)" : cue.title)
                                    .id(cue.id)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 155)
                    .onChange(of: model.nextCue?.id, initial: true) {
                        if let id = model.nextCue?.id { reader.scrollTo(id, anchor: .center) }
                    }
                }
                Divider()
            } else {
                Text("Add cues or import a plan in Service.").foregroundStyle(.secondary)
            }
            Text("Service moments").font(.headline)
            ForEach(Array(ServiceMode.serviceModes.enumerated()), id: \.element.id) { index, mode in
                Button { model.setMode(mode) } label: {
                    Label(mode.title, systemImage: mode.symbol)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(9)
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

    private var program: some View {
        monitor(model.programWatcher == nil ? "Program · Source" : "Program · Feed",
                button: live, program: true)
    }

    private func monitor(_ title: String, button: SwitcherButtonConfig?, program: Bool) -> some View {
        let output = program && model.programWatcher != nil
        let frame = output ? model.programFrame : button.flatMap { model.snapshots[$0.id]?.frame }
        let edge: Color = button == nil ? .secondary : program ? Palette.onAir : Palette.preview
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title.uppercased()).font(.system(.caption, design: .monospaced).bold())
                Spacer()
                Text(button?.name ?? (program ? "Unconfirmed" : "Select a camera")).bold()
            }.lineLimit(1)
            ZStack {
                Color.black
                if let frame {
                    VideoLayerView(frame: frame)
                } else {
                    Text(output ? model.programFeedStatus ?? "Waiting for program feed" :
                            button == nil ? (program ? "No confirmed source" : "Choose a shot below") : "No camera picture")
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
            ForEach(cameras.filter { !vertical || $0 != live }) { camera in
                let onAir = model.workspaceProgram.contains(RossTalk.inputNumber(camera.source) ?? -1)
                let selected = choice?.button == camera
                Button { staged = camera } label: {
                    ZStack(alignment: .bottomLeading) {
                        Color.black
                        if let frame = model.snapshots[camera.id]?.frame {
                            VideoLayerView(frame: frame)
                        } else { Image(systemName: "video.slash").frame(maxWidth: .infinity, maxHeight: .infinity) }
                        Text((onAir ? "On air · " : selected ? "Next · " : "") + camera.name)
                            .font(.caption.bold()).lineLimit(1).padding(5).background(.black.opacity(0.8))
                    }
                    .foregroundStyle(.white)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .frame(width: vertical ? nil : 140)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(
                        onAir ? Palette.onAir : selected ? Palette.preview : .clear, lineWidth: 3))
                }
                .buttonStyle(.plain).disabled(onAir && !model.rehearsal)
                .help("Inspect \(camera.name) locally without changing the switcher")
            }
        }
    }

    private var actions: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(staged != nil ? "Your choice" : guide ? "Spotter’s suggestion" : "Local preview").bold()
                Text(staged?.name ?? (guide ? model.directorReason ?? "Choose a camera to prepare a shot." :
                     "Select a camera to check its shot before taking it."))
                    .foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            if staged != nil { Button("Cancel") { staged = nil } }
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
                    if model.takeWarning(for: take.button.source) != nil { pending = take }
                    else { model.takeFromWorkspace(take) }
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!model.switcher.enabled || model.isSendingSwitcherCommand || model.autoArmed ||
                          !take.isAvailable(buttons: cameras, program: model.workspaceProgram))
            }
        }
        .padding(12)
        .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
    }
}
