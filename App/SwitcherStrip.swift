import SpotterCore
import SwiftUI

/// The easy switcher: tap what should be on the screen. Red = on the screen now, green = next up on the switcher.
struct SwitcherStrip: View {
    @Environment(AppModel.self) private var model
    @State private var pendingTake: SwitcherButtonConfig?
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            HStack {
                Text("On the screen").font(.headline)
                Text(onScreenCaption)
                    .font(.caption).foregroundStyle(captionColor)
                    .lineLimit(1)
                AutoSwitchControl()
                Spacer(minLength: 8)
                DirectorVoiceLine()
                if let msg = model.lyricsWarning {
                    Label(msg, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Palette.accent)
                        .lineLimit(1).help(msg)
                }
                if let msg = model.switcherTrouble {
                    Label(msg, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Palette.onAir)
                        .lineLimit(1).help(msg)
                }
            }
            HStack(spacing: 10) {
                if model.programWatcher != nil {
                    programPicture
                }
                // Slides sideways when there are more buttons than room.
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(Array(model.switcherButtons.enumerated()), id: \.element.id) { idx, b in
                            sourceButton(b, index: idx)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.automatic)
                VStack(alignment: .trailing, spacing: 8) {
                    HStack(spacing: 8) {
                        Picker("", selection: Binding(
                            get: { model.switcher.smoothTakes },
                            set: { var s = model.switcher; s.smoothTakes = $0; model.updateSwitcher(s) })) {
                            Text("Smooth mix").tag(true)
                            Text("Straight cut").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: compact ? 170 : 200)
                        Button(model.switcher.smoothTakes ? "Mix" : "Cut") {
                            if let next = model.nextSwitcherButton, model.takeWarning(for: next.source) != nil {
                                pendingTake = next
                            } else {
                                model.transitionNext()
                            }
                        }
                        .help("Transition whatever is on Next (green) to the screen")
                    }
                    SwitcherOverlays()
                }
                .fixedSize()
            }
        }
        .disabled(model.isSendingSwitcherCommand)
        .padding(compact ? 10 : 14)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 14))
        .alert("Take this camera live?", isPresented: Binding(
            get: { pendingTake != nil },
            set: { if !$0 { pendingTake = nil } }
        ), presenting: pendingTake) { source in
            Button("Take anyway") { model.take(source.source) }
            Button("Cancel", role: .cancel) {}
        } message: { source in
            Text(model.takeWarning(for: source.source) ?? "Confirm that the picture is ready.")
        }
    }

    private var onScreenCaption: String {
        if model.tallyIsReceiving { return "Live from the switcher" }
        if let d = model.programDescription { return "From the program feed: \(d)" }
        if model.switcher.make == .atem { return "Not connected to the ATEM: showing what Spotter last chose" }
        return "Tally not set up: showing what Spotter last chose"
    }

    private var captionColor: Color {
        if model.tallyIsReceiving { return Palette.preview }
        if model.programWatcher != nil { return model.programProblem ? Palette.onAir : Palette.preview }
        return Palette.muted
    }

    /// The switcher's program output, small, so the team sees what viewers see.
    private var programPicture: some View {
        ZStack {
            Color.black
            if let frame = model.programFrame {
                VideoLayerView(frame: frame)
            } else {
                Text(model.programFeedStatus ?? "No program picture").font(.caption2).foregroundStyle(Palette.muted)
                    .multilineTextAlignment(.center).padding(4)
            }
        }
        .frame(width: compact ? 112 : 144, height: compact ? 63 : 81)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(model.programProblem ? Palette.onAir : Palette.muted.opacity(0.4),
                                                           lineWidth: model.programProblem ? 3 : 1))
        .help(model.programDescription ?? "The program feed")
    }

    @ViewBuilder
    private func sourceButton(_ b: SwitcherButtonConfig, index: Int) -> some View {
        let live = model.isOnProgram(b.source)
        let next = !live && model.isOnPreview(b.source)
        let suggested = !live && !next && RossTalk.inputNumber(b.source).map { $0 == model.suggestedInput } == true
        let cameraFrame = model.snapshots[b.id]?.frame
        let btn = Button {
            if NSEvent.modifierFlags.contains(.option) {
                model.preview(b.source)
            } else {
                requestTake(b)
            }
        } label: {
            ZStack(alignment: .bottomLeading) {
                if let cameraFrame {
                    VideoLayerView(frame: cameraFrame)
                } else {
                    Palette.raised
                    Image(systemName: specialIcon(for: b.source))
                        .font(.title).foregroundStyle(Palette.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                HStack(spacing: 4) {
                    Text(b.name)
                        .font(.system(size: 14, weight: .bold))
                        .lineLimit(1)
                    if suggested {
                        Text("NEXT?")
                            .font(.system(size: 10, weight: .heavy))
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Palette.accent, in: Capsule())
                            .foregroundStyle(.black)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                .padding(6)
            }
            .frame(width: compact ? 128 : 168, height: compact ? 72 : 95)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(live ? Palette.onAir : next ? Palette.preview : suggested ? Palette.accent.opacity(0.85) : Color.white.opacity(0.1),
                              lineWidth: live || next ? 4 : suggested ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Put on screen now") { requestTake(b) }
            if !model.switcher.make.runsCommand(b.source) {
                Button("Cue up next (Preview)") { model.preview(b.source) }
            }
        }
        .help(suggested ? model.directorReason ?? "Suggested shot" : live ? "\(b.name) is on the screen now" : "Put \(b.name) on the screen (Option-click to cue next)")

        if index < 9 {
            btn.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
        } else {
            btn
        }
    }

    private func requestTake(_ source: SwitcherButtonConfig) {
        if model.takeWarning(for: source.source) != nil {
            pendingTake = source
        } else {
            model.take(source.source)
        }
    }

    private func specialIcon(for source: String) -> String {
        let upper = source.uppercased()
        if upper.hasPrefix("CC:") || upper.hasPrefix("MACRO:") { return "sparkles" }
        if upper.hasPrefix("MEM:") { return "square.stack.3d.up" }
        if upper.hasPrefix("AUX:") { return "tv" }
        return "rectangle.on.rectangle"
    }
}

/// Both the engineering console and the operator desks share the same arming rules.
struct AutoSwitchControl: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.switcher.autoSwitchModes.contains(model.mode) {
            Toggle(isOn: Binding(
                get: { model.autoArmed }, set: model.setAutoArmed)) {
                if model.autoArmed, let secs = model.autoSwitchCountdown {
                    Text("Auto-switch (\(secs)s)").font(.caption.weight(.semibold))
                } else {
                    Text("Arm auto-switch").font(.caption)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .disabled(!model.autoArmed && !model.canArmAuto)
            .help("Automatically switch to the next ready camera during \(model.mode.title) while tally confirms one live source")
        }
    }
}

struct SwitcherOverlays: View {
    @Environment(AppModel.self) private var model
    @State private var confirmBlack = false

    var body: some View {
        HStack(spacing: 8) {
            if model.switcher.lowerThirdKey != nil {
                Button(model.lowerThirdOn ? "Hide caption" : "Show caption") { model.toggleLowerThird() }
            }
            ForEach(model.switcher.extraKeys) { key in
                let on = model.activeKeys.contains(key.keyNumber)
                Button(on ? "Hide \(key.name)" : "Show \(key.name)") { model.toggleKey(key.keyNumber) }
                    .help(model.switcher.make.keyName(key.keyNumber))
            }
            if let fix = model.fixLyricsTitle {
                Button(fix) { model.fixLyrics() }
                    .tint(model.lyricsWarning == nil ? nil : Palette.accent)
                    .help("Restore the saved key settings without turning lyrics on or off.")
            }
            Button("Fade to black…") { confirmBlack = true }
        }
        .disabled(model.isSendingSwitcherCommand)
        .onChange(of: model.rehearsal) { confirmBlack = false }
        .onChange(of: model.switcher) { confirmBlack = false }
        .confirmationDialog("Fade the screen to black?", isPresented: $confirmBlack) {
            Button("Fade to black", role: .destructive) { model.fadeToBlack() }
        } message: {
            Text("Press the button again to fade back in.")
        }
    }
}


/// What Spotter last heard the director call, and what it did. Shown while it's listening.
struct DirectorVoiceLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.voice.mode != .off, let line = model.directorLine {
            let problem = model.voiceTrouble
            Label(line,
                  systemImage: problem != nil ? "exclamationmark.triangle.fill" : model.voiceListening ? "waveform" : "waveform.slash")
                .font(.callout)
                .foregroundStyle(problem != nil ? Palette.accent : .secondary)
                .lineLimit(1)
                .help(line)
        }
    }
}
