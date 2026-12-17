import SpotterCore
import SwiftUI

/// Color, brightness, saved looks and matching, behind a lock so nobody changes them by accident.
struct CameraPicturePanel: View {
    @Environment(AppModel.self) private var model
    let camera: CameraConfig
    let others: [CameraConfig]
    @Binding var comparing: UUID?
    /// Waiting for someone to click something white in the picture.
    @Binding var picking: Bool

    private var desk: PictureDesk { model.pictures[camera.id] ?? PictureDesk() }

    var body: some View {
        let refusal = model.pictureRefusal(camera.id)
        let off = desk.state == nil || !desk.isUnlocked || refusal != nil || desk.busy != nil
        lockRow(refusal)
        if camera.expectsVideo { ColorGraphs(camera: camera, other: others.first { $0.id == comparing }, locked: off)
            .onChange(of: off || model.isLive(camera.id)) { _, no in if no { picking = false } }
            .onDisappear { picking = false }
        }
        if let state = desk.state {
            color(state).disabled(off)
            brightness(state).disabled(off)
            if camera.expectsVideo { MatchSection(camera: camera, others: others, comparing: $comparing, locked: !desk.isUnlocked || refusal != nil) }
            looks.disabled(off)
        } else if desk.problem == nil {
            HStack { ProgressView().controlSize(.small); Text("Asking the camera…").foregroundStyle(Palette.muted) }
        }
    }

    private func lockRow(_ refusal: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(desk.isUnlocked ? "Unlocked" : "Locked", systemImage: desk.isUnlocked ? "lock.open.fill" : "lock.fill")
                    .font(.headline)
                Spacer()
                Button(desk.isUnlocked ? "Lock" : "Unlock picture") {
                    if desk.isUnlocked { model.lockPicture(camera.id) } else { model.unlockPicture(camera.id) }
                }
                .disabled(desk.state == nil)
            }
            if !desk.isUnlocked {
                Text("Color and brightness are locked so nobody changes them by accident.").font(.caption).foregroundStyle(Palette.muted)
            }
            if let refusal { warning(refusal) }
            if model.isLive(camera.id) { warning("This camera is live. Everyone sees what you change.") }
            if let problem = desk.problem { warning(problem) }
            if let busy = desk.busy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(busy).font(.callout)
                    Spacer()
                    if model.canStopMatching(camera.id) { Button("Stop") { model.stopMatching(camera.id) }.controlSize(.small) }
                }
            } else if let note = desk.note {
                Text(note).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if desk.isUnlocked, desk.busy == nil, let now = desk.state?.settings {
                HStack {
                    if let before = desk.before, before != now {
                        Button("Undo") { putBack(before) }.help("Back to how it was before the last match, look or copy")
                    }
                    if let original = desk.original, original != now {
                        Button("Put the picture back") { putBack(original) }.help("Back to how it was when you opened this page")
                    }
                }
                .disabled(refusal != nil)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(desk.isUnlocked ? Palette.accent.opacity(0.6) : .clear))
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Palette.accent)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func putBack(_ s: PictureSettings) { Task { await model.putPictureBack(camera.id, to: s) } }

    private func color(_ state: PictureState) -> some View {
        PageSection("Color") {
            if let w = state.settings.whiteBalance, !state.options.whiteBalances.isEmpty {
                Picker("White balance", selection: Binding(get: { w }, set: { model.changePicture(camera.id, .whiteBalance($0)) })) {
                    ForEach(state.options.whiteBalances, id: \.self) { Text($0.title).tag($0) }
                    if !state.options.whiteBalances.contains(w) { Text(w.title).tag(w) }
                }
            }
            HStack {
                if state.options.scale(.red) != nil && state.options.scale(.blue) != nil && camera.expectsVideo {
                    Button(picking ? "Click the picture…" : "Pick something white") { picking.toggle() }
                        .help("Click something white or gray in the picture, like a shirt or a sheet of paper. Spotter adjusts red and blue until it has no tint.")
                }
                if state.options.canSetWhite {
                    Button("Set white now") { Task { await model.setWhiteNow(camera.id) } }
                        .help("Fill the picture with something white under the stage lights (a sheet of paper works), then press this")
                }
            }
            .disabled(model.isLive(camera.id))
            ForEach([PictureValue.warmth, .tint, .red, .blue, .colorStrength], id: \.self) { PictureSlider(camera: camera.id, value: $0, state: state) }
            if state.settings.red != nil, !state.canChange(.red) {
                Text("To change red and blue, set white balance to “By hand”.").font(.caption).foregroundStyle(Palette.muted)
            }
        }
    }

    private func brightness(_ state: PictureState) -> some View {
        PageSection("Brightness") {
            if let e = state.settings.exposure, !state.options.exposures.isEmpty {
                Picker("Mode", selection: Binding(get: { e }, set: { model.changePicture(camera.id, .exposure($0)) })) {
                    ForEach(state.options.exposures, id: \.self) { Text($0.title).tag($0) }
                    if !state.options.exposures.contains(e) { Text(e.title).tag(e) }
                }
            }
            ForEach([PictureValue.brightness, .iris, .shutter, .gain], id: \.self) { v in
                if state.canChange(v) || state.options.blocked[v] != nil && state.settings[v] != nil { PictureSlider(camera: camera.id, value: v, state: state) }
            }
            if let on = state.settings.backlight {
                Toggle("Bright light behind people", isOn: Binding(get: { on }, set: { model.changePicture(camera.id, .backlight($0)) }))
                    .disabled(state.settings.exposure != .auto)
                    .help("Brightens people standing in front of a bright wall or screen. Works in automatic.")
            }
        }
    }

    private var looks: some View {
        PageSection("Saved looks") {
            if camera.looks.isEmpty {
                Text("Save how the picture is set now, like “Sunday morning” or “Evening”, and bring it back with one press.")
                    .font(.callout).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(camera.looks) { look in
                HStack {
                    Button(look.name) { Task { await model.useLook(camera.id, look) } }
                        .disabled(model.isLive(camera.id))
                    if others.contains(where: { $0.looks.contains { $0.name.caseInsensitiveCompare(look.name) == .orderedSame } }) {
                        Button("On every camera") {
                            Task {
                                let said = await model.useLookEverywhere(name: look.name)
                                model.pictures[camera.id]?.note = said
                            }
                        }
                        .help("Change every camera that has “\(look.name)”. Live ones are left alone.")
                    }
                    Spacer()
                    Button { model.deleteLook(camera.id, look) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless).help("Delete “\(look.name)” from this camera")
                }
            }
            HStack {
                NameButton(title: "Save this look", prompt: "e.g. Sunday morning") { name in
                    Task { await model.saveLook(camera.id, name: name) }
                }
                if !others.isEmpty {
                    NameButton(title: "Save on every camera", prompt: "e.g. Sunday morning") { name in
                        guard !name.isEmpty else { return }
                        Task {
                            let said = await model.saveLookEverywhere(name: name)
                            model.pictures[camera.id]?.note = said
                        }
                    }
                }
            }
        }
    }
}

/// One setting that goes up and down, with its value in words.
private struct PictureSlider: View {
    @Environment(AppModel.self) private var model
    let camera: UUID
    let value: PictureValue
    let state: PictureState

    var body: some View {
        if let now = state.settings[value], let scale = state.options.scale(value) {
            let at = scale.index(of: now)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(value.title).font(.callout)
                    Spacer()
                    Text(scale.label(now)).font(.callout.monospacedDigit()).foregroundStyle(Palette.muted)
                }
                HStack(spacing: 6) {
                    step("minus", at - scale.step, scale)
                    Slider(value: Binding(get: { Double(at) }, set: { set(Int($0.rounded()), scale) }),
                           in: 0...Double(scale.values.count - 1))
                        .tint(value == .red ? .red : value == .blue ? .blue : nil)
                    step("plus", at + scale.step, scale)
                }
                if let why = state.options.blocked[value] { Text(why).font(.caption).foregroundStyle(Palette.muted) }
            }
            .disabled(!state.canChange(value))
            .help(value.help)
        }
    }

    private func step(_ symbol: String, _ index: Int, _ scale: PictureScale) -> some View {
        Button { set(index, scale) } label: { Image(systemName: symbol).frame(width: 12, height: 12) }
            .controlSize(.small)
            .accessibilityLabel(symbol == "plus" ? "More \(value.title)" : "Less \(value.title)")
    }

    private func set(_ index: Int, _ scale: PictureScale) {
        let n = scale.value(at: index)
        if n != state.settings[value] { model.changePicture(camera, .value(value, n)) }
    }
}

/// Makes cameras look alike: by how their pictures look, or by copying settings.
private struct MatchSection: View {
    @Environment(AppModel.self) private var model
    let camera: CameraConfig
    let others: [CameraConfig]
    @Binding var comparing: UUID?
    let locked: Bool
    @State private var difference: PictureDifference?
    @State private var onPeople = false
    @State private var confirmOthers = false

    var body: some View {
        PageSection("Match another camera") {
            if others.isEmpty {
                Text("Add another camera to match this one to it.").font(.callout).foregroundStyle(Palette.muted)
            } else {
                Picker("Compare with", selection: $comparing) {
                    Text("None").tag(UUID?.none)
                    ForEach(others) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                if let other = others.first(where: { $0.id == comparing }) {
                    compared(other)
                } else {
                    Text("Pick a camera to see both pictures side by side.").font(.caption).foregroundStyle(Palette.muted)
                }
                Divider()
                Button("Match the other cameras to this one…") { confirmOthers = true }
                    .disabled(locked || busy)
                    .confirmationDialog("Match every other camera to \(camera.name)?", isPresented: $confirmOthers) {
                        Button("Match them") { Task { _ = await model.matchOthers(to: camera.id) } }
                    } message: {
                        Text("Point all the cameras at the same person or thing first. Spotter changes the color and brightness of one camera after another, about a minute each. Live cameras are left alone.")
                    }
            }
        }
        .task(id: comparing) { await compare() }
    }

    private var busy: Bool { model.pictures[camera.id]?.busy != nil }

    @ViewBuilder
    private func compared(_ other: CameraConfig) -> some View {
        if let difference {
            Label(difference.words.map { "\(camera.name) is \($0) than \(other.name)." } ?? "They look alike.",
                  systemImage: difference.isClose ? "checkmark.circle.fill" : "circle.lefthalf.filled")
                .foregroundStyle(difference.isClose ? Palette.preview : .white)
                .fixedSize(horizontal: false, vertical: true)
            Text(onPeople ? "Comparing the person in each picture. Make sure it's the same person."
                          : "Comparing the middle of both pictures. Point both cameras at the same person or thing.")
                .font(.caption).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("One of the pictures is missing or too dark to compare.").font(.callout).foregroundStyle(Palette.muted)
        }
        Button("Make \(camera.name) look like \(other.name)") { Task { await model.matchPicture(camera.id, to: other.id) } }
            .buttonStyle(MainActionStyle())
            .disabled(locked || busy || difference == nil || model.isLive(camera.id))
            .help("Spotter adjusts this camera's color and brightness, watching both pictures, until they look alike")
        if camera.make == other.make && camera.kind == other.kind {
            Button("Copy \(other.name)'s settings") { Task { await model.copyPicture(from: other.id, to: camera.id) } }
                .disabled(locked || busy || model.isLive(camera.id))
                .help("Sets this camera's color and brightness to the same numbers. A good start when both are the same model.")
        }
        if let mine = model.pictures[camera.id]?.state, let theirs = model.pictures[other.id]?.state { table(mine, theirs, other) }
    }

    /// The settings that differ, next to each other.
    @ViewBuilder
    private func table(_ mine: PictureState, _ theirs: PictureState, _ other: CameraConfig) -> some View {
        let rows = rows(mine, theirs)
        if rows.isEmpty {
            Text("Both are set the same.").font(.caption).foregroundStyle(Palette.muted)
        } else {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow { Text("Set differently"); Text(camera.name).lineLimit(1); Text(other.name).lineLimit(1) }
                    .foregroundStyle(Palette.muted)
                ForEach(rows, id: \.0) { r in GridRow { Text(r.0); Text(r.1); Text(r.2) } }
            }
            .font(.caption)
        }
    }

    private func rows(_ a: PictureState, _ b: PictureState) -> [(String, String, String)] {
        var out: [(String, String, String)] = []
        func add(_ name: String, _ x: String?, _ y: String?) {
            if x != y, x != nil || y != nil { out.append((name, x ?? "–", y ?? "–")) }
        }
        add("White balance", a.settings.whiteBalance?.title, b.settings.whiteBalance?.title)
        add("Brightness mode", a.settings.exposure?.title, b.settings.exposure?.title)
        func text(_ s: PictureState, _ v: PictureValue) -> String? {
            guard s.canChange(v), let n = s.settings[v] else { return nil }
            return s.options.scale(v)?.label(n)
        }
        for v in PictureValue.allCases { add(v.title, text(a, v), text(b, v)) }
        return out
    }

    private func compare() async {
        difference = nil
        guard let other = comparing else { return }
        var n = 0
        while !Task.isCancelled {
            if let r = await model.comparePictures(camera.id, with: other) {
                difference = r.difference; onPeople = r.onPeople
            } else { difference = nil }
            if n % 5 == 0 { await model.readPicture(other) }
            n += 1
            try? await Task.sleep(for: .seconds(1))
        }
    }
}

/// The one thing to press in a section: solid, and readable when the window isn't in front.
private struct MainActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.callout.weight(.semibold)).lineLimit(2).foregroundStyle(.black)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Palette.accent.opacity(configuration.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 8))
            .opacity(enabled ? 1 : 0.4)
    }
}
