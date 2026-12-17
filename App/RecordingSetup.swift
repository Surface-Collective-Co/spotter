import SpotterCore
import SwiftUI

/// Setup → Recording: which recorders the Record button runs, and when to warn.
struct RecordingSetup: View {
    @Environment(AppModel.self) private var model
    @State private var c = RecordingConfig()

    var body: some View {
        Form {
            Section {
                Text("One Record button on the main window starts every recorder below, and Stop stops them. Live streams have their own Go live button. Spotter never starts or stops any of them by itself, but it warns you if a part of the service is on and nothing is recording, if a recorder or the stream stops, or if the disks are filling up.")
                    .foregroundStyle(Palette.muted)
            }
            Section {
                ForEach(c.hyperDecks) { d in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            TextField("Name", text: field(d.id, \.name))
                            TextField("Address", text: field(d.id, \.host), prompt: Text("the HyperDeck's IP address"))
                            Button(role: .destructive) { c.hyperDecks.removeAll { $0.id == d.id } } label: { Image(systemName: "trash") }
                                .help("Remove it from Spotter. A recording that's going carries on.")
                        }
                        status(d)
                    }
                }
                Button("Add a HyperDeck") {
                    c.hyperDecks.append(HyperDeckConfig(name: c.hyperDecks.isEmpty ? "HyperDeck" : "HyperDeck \(c.hyperDecks.count + 1)", host: ""))
                }
            } header: { Text("Blackmagic HyperDeck recorders") } footer: {
                Text("The address is in HyperDeck Setup, the app from Blackmagic. Find devices (Setup → Cameras) finds them too. Remote control has to be on at the recorder. Nobody has tried this on a real HyperDeck yet. Please try it with no service running, and tell us how it goes on Spotter's GitHub page.")
            }
            Section {
                TextField("Address", text: $c.encoderHost, prompt: Text("its IP address, or leave empty"))
                encoder
            } header: { Text("Blackmagic Web Presenter or Streaming Encoder") } footer: {
                Text("This adds a Go live button to the main window. It always asks first, because people can see it straight away. Set the streaming service and stream key with Blackmagic Streaming Setup. Spotter never keeps the key. Nobody has gone live this way on a real one yet, so first try it with a private or unlisted stream.")
            }
            Section {
                Toggle("Record on the ATEM too", isOn: $c.atemRecords)
                Toggle("Show a Go live button for the ATEM's live stream", isOn: $c.atemStreams).disabled(!c.encoderHost.isEmpty)
                if !c.encoderHost.isEmpty { Text("Go live starts the one above, so the ATEM's stream is left alone.").font(.callout).foregroundStyle(Palette.muted) }
                // The ATEM's state isn't watched by the screen, so look again every second.
                TimelineView(.periodic(from: .now, by: 1)) { _ in atem }
            } header: { Text("The ATEM's own recorder and stream") } footer: {
                Text("For ATEMs that record to a USB disk or stream by themselves, such as the Mini Pro and Mini Extreme. Set the disk, the streaming service and the stream key on the ATEM, with Blackmagic's own software. Spotter never reads the key. Nobody has tried this on a real ATEM yet.")
            }
            Section {
                Stepper("Warn when less than \(c.lowDiskMinutes) minutes fit on the disks", value: $c.lowDiskMinutes, in: RecordingConfig.lowDiskRange, step: 5)
                Toggle("Warn when no sound comes out of the ATEM", isOn: $c.warnsWhenSilent)
                if c.warnsWhenSilent {
                    Stepper("After \(c.silentSeconds) seconds of silence", value: $c.silentSeconds, in: RecordingConfig.silentRange, step: 5)
                    if let s = model.soundStatus {
                        Label("The ATEM now: \(s.words)", systemImage: s.isFine ? "speaker.wave.2.fill" : "speaker.slash").font(.callout)
                            .foregroundStyle(s.isFine ? Palette.preview : Palette.muted)
                    }
                }
            } header: { Text("Warnings") } footer: {
                Text("Spotter listens while you're live or recording, and during a service once it has heard something. It listens to the ATEM's main sound, so turn this off if your stream gets its sound some other way. It doesn't work with a Ross. Nobody has tried it on a real ATEM yet.")
            }
            Section {
                Button("Save recording settings") { save() }.keyboardShortcut(.defaultAction).disabled(c == model.recording)
            }
        }
        .formStyle(.grouped)
        .onAppear { c = model.recording }
        // Claude or Find devices changed something while this page is open: don't save over it.
        .onChange(of: model.recording) { old, new in if c == old { c = new } }
        .onDisappear { save() }
    }

    private func save() {
        model.updateRecordingSettings(c)
    }

    /// By id, never by position: a box that's still being edited when its row goes reads "" instead of crashing.
    private func field(_ id: UUID, _ key: WritableKeyPath<HyperDeckConfig, String>) -> Binding<String> {
        Binding(get: { c.hyperDecks.first { $0.id == id }?[keyPath: key] ?? "" },
                set: { v in if let i = c.hyperDecks.firstIndex(where: { $0.id == id }) { c.hyperDecks[i][keyPath: key] = v } })
    }

    @ViewBuilder
    private func status(_ d: HyperDeckConfig) -> some View {
        if model.recording.hyperDecks.first(where: { $0.id == d.id })?.host != d.host {
            Text("Save to connect.").font(.callout).foregroundStyle(Palette.muted)
        } else if let r = model.recorders.first(where: { $0.id == d.id.uuidString })?.report {
            line(r.connected, ok: "Connected to \(r.model): \(model.describe(r))", waiting: r.problem.map { "\(d.name) \($0)" } ?? "Connecting…", failed: r.problem != nil, fault: r.fault != nil)
        }
    }

    @ViewBuilder
    private var encoder: some View {
        if c.encoderHost != model.recording.encoderHost {
            Text("Save to connect.").font(.callout).foregroundStyle(Palette.muted)
        } else if !c.encoderHost.isEmpty, let s = model.stream {
            line(s.connected, ok: "Connected to \(s.model.isEmpty ? "the \(s.device)" : s.model): \(model.describe(s))",
                 waiting: s.problem.map { "The \(s.device) \($0)" } ?? "Connecting…", failed: s.problem != nil, fault: false)
        }
    }

    @ViewBuilder
    private var atem: some View {
        if model.switcher.make != .atem || !model.switcher.enabled {
            Text("Choose Blackmagic ATEM in Setup → Switcher first.").foregroundStyle(Palette.muted)
        } else if let now = model.atemNow {
            line(now.connected, ok: [now.state.recorder == nil ? "\(now.state.model) can't record by itself" : "Its recorder: \(model.describe(now.recorder))",
                                     "its stream: \(model.describe(now.stream))"].joined(separator: "; "),
                 waiting: now.problem ?? "Connecting to the ATEM…", failed: now.problem != nil,
                 fault: now.state.recorder?.fault != nil && c.atemRecords)
        }
    }

    @ViewBuilder
    private func line(_ connected: Bool, ok: String, waiting: String, failed: Bool, fault: Bool) -> some View {
        if connected {
            Label(ok, systemImage: fault ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").font(.callout)
                .foregroundStyle(fault ? Palette.accent : Palette.preview)
        } else {
            Label(waiting, systemImage: failed ? "exclamationmark.triangle.fill" : "circle.dashed").font(.callout)
                .foregroundStyle(failed ? Palette.onAir : Palette.muted)
        }
    }
}
