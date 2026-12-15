import AppKit
import SpotterCore
import SwiftUI

/// Setup → Room: learn where the cameras go, review the places found, keep them as shots.
struct RoomSetup: View {
    @Environment(AppModel.self) private var model
    @State private var key = ""
    @State private var confirmSurvey: SurveyProgress.Stage?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            surveySection

            Section {
                Text(model.learnLine).foregroundStyle(Palette.muted)
                HStack {
                    Button("Open Learn mode") { openWindow(id: "learn") }
                    Button("Import places…") { importFile() }
                }
                if model.namingPlaces {
                    HStack { ProgressView().controlSize(.small); Text("Claude is naming the places…") }
                }
                if let status = model.roomStatus { Text(status) }
            } header: { Text("Learn from the operators") } footer: {
                Text("Learn mode watches the operators run the cameras during a service (it never moves one), writes a report, and offers the shots they kept coming back to as saved shots.")
            }

            if !model.placeProposals.isEmpty {
                Section {
                    ForEach(model.placeProposals) { PlaceRow(place: $0) }
                } header: {
                    HStack {
                        Text("Places found")
                        Spacer()
                        Button("Keep all") { model.keepAllPlaces() }
                            .disabled(!model.placeProposals.contains { $0.cameraID != nil })
                    }
                } footer: {
                    Text("Keeping a place saves it as a shot on that camera, so jobs and the run of show can use it. Places marked “The congregation” stay off the screen during the Invitation.")
                }
            }

            Section {
                if model.claudeReady {
                    HStack {
                        Label("Claude is set up", systemImage: "checkmark.circle")
                        Spacer()
                        Button("Remove key") { model.setClaudeKey(nil) }
                    }
                } else {
                    HStack {
                        SecureField("Claude API key", text: $key, prompt: Text("sk-ant-…"))
                        Button("Save") { model.setClaudeKey(key); key = "" }
                            .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                let ai = model.settings.ai
                Stepper(value: Binding(get: { ai.monthlyCapDollars }, set: { model.setClaudeMonthlyCap($0) }), in: 0...100, step: 1) {
                    Text(String(format: "This month: $%.2f of $%.2f", ai.spent(), ai.monthlyCapDollars))
                }
            } header: { Text("Claude") } footer: {
                Text("Spotter asks Claude (Haiku) what each place shows. Naming a service's places costs well under a cent. A room survey also uses Sonnet to find things and people, about 10 to 20 cents a camera. The key comes from platform.claude.com → API keys and is kept in this Mac's keychain. Spotter stops asking for the rest of the month at the limit.")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Spotter will move the cameras", isPresented: Binding(get: { confirmSurvey != nil }, set: { if !$0 { confirmSurvey = nil } })) {
            Button(confirmSurvey == .warmUp ? "Start the warm-up survey" : "Start the empty-room survey") {
                if let stage = confirmSurvey { model.startSurvey(stage) }
                confirmSurvey = nil
            }
            Button("Cancel", role: .cancel) { confirmSurvey = nil }
        } message: {
            Text("Only do this when no service is running. A camera that is on preview or live on the switcher, being steered, or stopped in Spotter is left alone. At the end each camera goes back to where it was.")
        }
    }

    @ViewBuilder private var surveySection: some View {
        Section {
            if let s = model.survey {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(s.stage == .emptyRoom ? "Surveying the empty room" : "Watching the warm-up").font(.headline)
                    Spacer()
                    Button("Stop") { model.stopSurvey() }
                        .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                }
                ForEach(model.settings.cameras) { c in
                    if let line = s.cameras[c.id] {
                        Text("\(c.name): \(line)")
                    }
                }
                Text(String(format: "%d shots so far · Claude $%.2f · stops by itself at %@", s.found, s.spent,
                            s.endsAt.formatted(date: .omitted, time: .shortened)))
                    .foregroundStyle(Palette.muted)
            } else {
                HStack {
                    Button("Start empty-room survey") { confirmSurvey = .emptyRoom }
                    Button("Start warm-up survey") { confirmSurvey = .warmUp }
                }
                .disabled(!model.claudeReady)
                if !model.claudeReady { Text("Add a Claude key below first.").foregroundStyle(Palette.muted) }
            }
            if let status = model.surveyStatus { Text(status) }
        } header: { Text("Room survey") } footer: {
            Text("Spotter moves each camera itself. Empty room: it measures each camera's lens, looks around the room, has Claude say what's there (pulpit, piano, mics, screens, seats), and tries close, medium and wide shots of each. Warm-up or dress rehearsal: it watches where people stand and play, and tries real shots of them. The shots appear under Places found for you to keep or skip. Run the empty room first.")
        }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a places file"
        if panel.runModal() == .OK, let url = panel.url { model.importPlaces(from: url) }
    }
}

private struct PlaceRow: View {
    @Environment(AppModel.self) private var model
    let place: PlaceProposal

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let data = place.picture, let image = NSImage(data: data) {
                    Image(nsImage: image).resizable().aspectRatio(16 / 9, contentMode: .fit)
                } else {
                    Rectangle().fill(Palette.raised).overlay(Image(systemName: "photo").foregroundStyle(Palette.muted))
                }
            }
            .frame(width: 192, height: 108)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 6) {
                TextField("Name", text: Binding(get: { place.name }, set: { var p = place; p.name = $0; model.updatePlace(p) }))
                Picker("Shows", selection: Binding(get: { place.place }, set: { var p = place; p.place = $0; model.updatePlace(p) })) {
                    Text("Not said").tag(PlaceKind?.none)
                    ForEach(PlaceKind.allCases) { Text($0.title).tag(PlaceKind?.some($0)) }
                }
                Text("\(cameraName) · \(place.note ?? "stayed here \(place.timeDescription)")").foregroundStyle(Palette.muted)
                if place.facesShow {
                    Label("Faces in the seats show here, so it stays off the screen during the Invitation.", systemImage: "eye.slash")
                        .foregroundStyle(Palette.accent)
                }
                if place.cameraID == nil {
                    Text("No camera at \(place.cameraAddress.isEmpty ? "that address" : place.cameraAddress) is set up on this Mac.")
                        .foregroundStyle(Palette.muted)
                }
            }

            Spacer()
            VStack(alignment: .trailing) {
                Button("Keep") { model.keepPlace(place) }.disabled(place.cameraID == nil)
                Button("Skip") { model.skipPlace(place.id) }
            }
        }
        .padding(.vertical, 4)
    }

    private var cameraName: String {
        place.cameraID.flatMap(model.camera)?.name ?? "Camera at \(place.cameraAddress)"
    }
}
