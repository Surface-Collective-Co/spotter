import SpotterCore
import SwiftUI

/// Setup → Director's voice: listening to the director on comms and following the calls.
struct VoiceSetup: View {
    @Environment(AppModel.self) private var model
    @State private var v = VoiceConfig()
    @State private var devices: [VoiceInput.Device] = []
    @State private var typed = ""

    var body: some View {
        Form {
            Section {
                Text("Plug a spare comms bodypack (set to listen only) into this Mac, and Spotter follows the director's calls: “ready two”, “take two”, “cut to three”, “two push in”, “lyrics in”. Spotter turns the sound into words on this Mac only. Nothing is recorded, saved or sent anywhere.")
                    .foregroundStyle(Palette.muted)
            }
            Section {
                Picker("Director's voice", selection: $v.mode) {
                    ForEach(VoiceMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(modeHelp).font(.callout).foregroundStyle(Palette.muted)
                Picker("Listen to", selection: $v.inputID) {
                    Text("Choose a sound input").tag("")
                    ForEach(devices) { Text($0.name).tag($0.id) }
                    if !v.inputID.isEmpty, !devices.contains(where: { $0.id == v.inputID }) {
                        Text("\(v.inputName.isEmpty ? "The chosen input" : v.inputName) (not plugged in)").tag(v.inputID)
                    }
                }
                .onChange(of: v.inputID) { _, id in
                    if let d = devices.first(where: { $0.id == id }) { v.inputName = d.name }
                }
                Button("Look for sound inputs again") { devices = VoiceInput.devices() }
                if model.voice.mode != .off { status }
            } header: { Text("Listening") } footer: {
                Text("A USB sound adapter with a line input works best. The Mac's headphone jack works too, with a “headphone to mic” cable that turns the level down. Nobody has tried this with real comms yet. Please try it with Listen only first, and tell us how it goes on Spotter's GitHub page.")
            }
            Section {
                if !model.voiceSources.isEmpty {
                    HStack {
                        Text("Source").frame(minWidth: 120, alignment: .leading)
                        Text("Number").frame(width: 70, alignment: .leading)
                        Text("Also called")
                    }.font(.caption).foregroundStyle(Palette.muted)
                }
                ForEach(model.voiceSources, id: \.id) { s in
                    HStack {
                        Text(s.name).frame(minWidth: 120, alignment: .leading)
                        TextField("Number", value: numberBinding(s), format: .number, prompt: Text("\(s.number)"))
                            .frame(width: 70)
                        TextField("Also called", text: nameBinding(s.id), prompt: Text("another name (optional)"))
                    }
                    .labelsHidden()
                }
                if model.voiceSources.isEmpty {
                    Text("Give your cameras a switcher input first (Setup → Cameras).").foregroundStyle(Palette.muted)
                }
            } header: { Text("What the director calls each one") } footer: {
                Text("The director can say the number or the name. A camera's saved shots and moves can be called by name too: “one go to pulpit”, “two play slow push”.")
            }
            Section {
                HStack {
                    TextField("Try a call", text: $typed, prompt: Text("type a call, like “ready two”"))
                        .onSubmit(tryIt)
                    Button("Try it", action: tryIt).disabled(typed.isEmpty || v.mode == .off)
                }
                if v.mode == .off { Text("Turn on Listen only or Follow calls to try a call.").font(.callout).foregroundStyle(Palette.muted) }
            } header: { Text("Try it without comms") } footer: {
                Text("In Follow calls this really switches, just as if the director said it. Use Listen only or rehearsal to try it safely.")
            }
            Section {
                Button("Save voice settings") { save() }.keyboardShortcut(.defaultAction).disabled(v == model.voice)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            v = model.voice
            devices = VoiceInput.devices()
        }
        .onChange(of: model.voice) { old, new in if v == old { v = new } }
        .onDisappear { save() }
    }

    private var modeHelp: String {
        switch v.mode {
        case .off: return "Spotter doesn't listen."
        case .listen: return "Spotter shows what it hears and what it would do, without doing it. Good for a first Sunday."
        case .follow: return "Spotter does what the director calls. A spoken take turns automatic switching off for that part of the service. A person at the switcher can still press buttons any time."
        }
    }

    @ViewBuilder
    private var status: some View {
        if let problem = model.voiceProblem {
            Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Palette.accent)
        } else if model.voiceListening {
            HStack {
                Label(model.voiceQuiet ? "No sound for 2 minutes" : "Listening", systemImage: "waveform")
                    .foregroundStyle(model.voiceQuiet ? Palette.accent : Palette.preview)
                ProgressView(value: max(0, min(1, (model.voiceLevel + 60) / 60)))
                    .frame(maxWidth: 200)
                    .help("How loud the comms are. The director's voice should reach about halfway.")
            }
            if !model.voiceHeard.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("What Spotter hears").font(.caption).foregroundStyle(Palette.muted)
                    ForEach(Array(model.voiceHeard.enumerated()), id: \.offset) { Text($0.element).font(.callout) }
                }
            }
        } else {
            Text("Starting…").foregroundStyle(Palette.muted)
        }
        if let last = model.voiceLastAction {
            Text(last).font(.callout)
        }
    }

    private func tryIt() {
        guard !typed.isEmpty else { return }
        save()
        model.tryCall(typed)
        typed = ""
    }

    private func save() { model.updateVoice(v) }

    private func numberBinding(_ s: VoiceSource) -> Binding<Int?> {
        Binding(get: { v.call(for: s.id).number },
                set: { n in var c = v.call(for: s.id); c.number = n.map { max(1, min(99, $0)) }; v.setCall(c, for: s.id) })
    }

    private func nameBinding(_ id: UUID) -> Binding<String> {
        Binding(get: { v.call(for: id).name },
                set: { n in var c = v.call(for: id); c.name = n; v.setCall(c, for: id) })
    }
}
