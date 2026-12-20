import SpotterCore
import SwiftUI

struct ServiceDesk: View {
    @Environment(AppModel.self) private var model
    @State private var controlResults: [UUID: String] = [:]
    @State private var checking: Set<UUID> = []
    @State private var address = ""
    @State private var planningType = ""
    @State private var planningID = ""
    @State private var applicationID = ""
    @State private var secret = ""
    @State private var importStatus = ""
    @State private var importing = false

    var body: some View {
        TabView {
            checks.tabItem { Label("Pre-service", systemImage: "checklist") }
            cues.tabItem { Label("Run of show", systemImage: "list.bullet.rectangle") }
            timeline.tabItem { Label("Timeline", systemImage: "clock.arrow.circlepath") }
        }
        .padding().background(Palette.background)
    }

    private var checks: some View {
        Form {
            Section("Director") {
                Toggle("Rehearsal mode", isOn: Binding(get: { model.rehearsal }, set: model.setRehearsal))
                    .help("Record simulated takes and hold network cameras steady.")
                Stepper("Minimum worship shot: \(model.settings.worshipHoldSeconds)s",
                        value: Binding(get: { model.settings.worshipHoldSeconds }, set: model.setWorshipHold), in: 5...90)
                Label(model.tallyIsReceiving ? "Receiving tally" : "Waiting for tally",
                      systemImage: model.tallyIsReceiving ? "checkmark.circle" : "circle.dashed")
            }
            Section("Cameras") {
                ForEach(model.settings.cameras) { camera in
                    let snapshot = model.snapshots[camera.id]
                    VStack(alignment: .leading, spacing: 6) {
                        Text(camera.name).font(.headline)
                        if camera.expectsVideo { Text(snapshot?.frame == nil ? (snapshot?.videoStatus ?? "No preview") : "Video live") }
                        Text(snapshot?.recentPosition == nil ? "Waiting for the camera" : camera.turns ? "Position responding" : "Answering. A person points it.")
                        Text(snapshot?.status.text ?? "Waiting for camera")
                        if camera.shots.isEmpty && camera.turns {
                            Text("No saved shots").foregroundStyle(Palette.muted)
                        }
                        ForEach(camera.usableShots) { shot in
                            let atShot = snapshot?.recentPosition?.isNear(shot.position) == true
                                && snapshot?.isMovingToShot == false && snapshot?.frame != nil
                            Label(shot.name, systemImage: atShot ? "checkmark.circle.fill" : "viewfinder")
                                .foregroundStyle(atShot ? Palette.preview : Palette.muted)
                                .help(atShot ? "Camera position and video confirmed" : "Saved shot")
                        }
                        if let message = controlResults[camera.id] { Text(message).foregroundStyle(Palette.muted) }
                        HStack {
                            Button("Check control") {
                                runCheck(camera.id) { await model.checkControl(camera.id) }
                            }
                            Button("Check preview tally") {
                                runCheck(camera.id) { await model.rehearsePreview(camera.id) }
                            }.disabled(camera.switcherInput == nil || model.rehearsal)
                        }.disabled(checking.contains(camera.id))
                    }
                }
            }
            if !model.recorders.isEmpty || model.stream != nil || model.soundStatus != nil {
                Section("Recording") {
                    ForEach(model.recorders, id: \.id) { r in
                        let ready = r.report.connected && r.report.fault == nil
                        Label("\(r.name): \(model.describe(r.report))", systemImage: ready ? "checkmark.circle.fill" : "exclamationmark.triangle")
                            .foregroundStyle(ready ? Palette.preview : Palette.accent)
                    }
                    if let s = model.stream { Text("Live stream: \(model.describe(s))") }
                    if let s = model.soundStatus {
                        Label("Sound from the ATEM: \(s.words)", systemImage: s.isFine ? "checkmark.circle.fill" : "exclamationmark.triangle")
                            .foregroundStyle(s.isFine ? Palette.preview : Palette.accent)
                    }
                }
            }
            Section("Recovery wide shots") {
                ForEach(ServiceMode.allCases.filter { $0 != .manual }) { mode in
                    shotPicker(mode.title, selection: Binding(
                        get: { model.settings.recoveryShots[mode.rawValue] },
                        set: { model.setRecoveryShot($0, for: mode) }))
                }
            }
        }.formStyle(.grouped)
    }

    private var cues: some View {
        Form {
            Section("Run of show") {
                ForEach(Array(model.settings.cues.enumerated()), id: \.element.id) { index, cue in
                    DisclosureGroup(cue.title.isEmpty ? "Untitled cue" : cue.title) {
                        TextField("Cue name", text: cueField(cue.id, \.title, default: ""))
                        Picker("Mode", selection: cueField(cue.id, \.mode, default: nil)) {
                            Text("Keep current mode").tag(ServiceMode?.none)
                            ForEach(ServiceMode.allCases) { Text($0.title).tag(Optional($0)) }
                        }
                        shotPicker("Prepare shot", selection: cueField(cue.id, \.shot, default: nil))
                        Picker("Get a move ready", selection: cueField(cue.id, \.move, default: nil)) {
                            Text("None").tag(MoveReference?.none)
                            ForEach(model.moveChoices, id: \.ref) { choice in
                                Text(choice.name).tag(Optional(choice.ref))
                            }
                        }
                        .help("That camera waits at the move's start and plays it when it's switched live.")
                        TextField("ProPresenter presentation name", text: Binding(
                            get: { model.settings.cues.first { $0.id == cue.id }?.presentation ?? "" },
                            set: { renamePresentation(for: cue.id, to: $0) }))
                        TextField("Slide index (first slide is 0)", text: Binding(
                            get: { model.settings.cues.first { $0.id == cue.id }?.slide.map(String.init) ?? "" },
                            set: { cueField(cue.id, \.slide, default: nil).wrappedValue = Int($0).flatMap { $0 >= 0 ? $0 : nil } }))
                        Button("Link current ProPresenter slide") { model.linkActiveSlide(to: cue.id) }
                            .disabled(model.activeSlide == nil)
                            .help("Show the slide in ProPresenter, then link it to this cue.")
                        HStack {
                            Button("Move up") { moveCue(cue.id, by: -1) }.disabled(index == 0)
                            Button("Move down") { moveCue(cue.id, by: 1) }.disabled(index + 1 == model.settings.cues.count)
                            Button("Remove", role: .destructive) { model.setCues(model.settings.cues.filter { $0.id != cue.id }) }
                        }
                    }
                }
                Button("Add cue") { model.setCues(model.settings.cues + [ServiceCue(title: "New cue")]) }
                Button("Restart cue list") { model.resetCues() }
            }
            Section("Planning Center") {
                TextField("Service type ID", text: $planningType)
                TextField("Plan ID", text: $planningID)
                TextField("Application ID", text: $applicationID)
                SecureField("Personal access token secret", text: $secret)
                Button("Import plan") { importPlan() }
                    .disabled(importing || [planningType, planningID, applicationID, secret].contains(where: \.isEmpty))
                if !importStatus.isEmpty { Text(importStatus).foregroundStyle(Palette.muted) }
            }
            Section("ProPresenter") {
                TextField("Address and port", text: $address, prompt: Text("192.168.1.50:1025"))
                    .onSubmit { model.setProPresenterAddress(address) }
                Button("Connect to ProPresenter") { model.setProPresenterAddress(address) }
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines) == model.proPresenterAddress)
                Toggle("Follow matching slides for the current service", isOn: Binding(
                    get: { model.cueFollowing },
                    set: { model.setProPresenterAddress(address); model.setCueFollowing($0) }))
                    .disabled(address.isEmpty)
                if let status = model.cueConnection { Text(status) }
                if let slide = model.activeSlide { Text("\(slide.presentation) · slide index \(slide.index)") }
            }
        }
        .formStyle(.grouped)
        .onAppear { address = model.proPresenterAddress }
    }

    private var timeline: some View {
        List(model.timeline.reversed()) { event in
            HStack(alignment: .top) {
                Text(event.date, format: .dateTime.month(.abbreviated).day().hour().minute().second())
                    .font(.caption.monospacedDigit()).foregroundStyle(Palette.muted)
                Text(event.message)
            }
        }.overlay {
            if model.timeline.isEmpty {
                ContentUnavailableView("No service events yet", systemImage: "clock")
            }
        }
    }

    private func shotPicker(_ title: String, selection: Binding<ShotReference?>) -> some View {
        Picker(title, selection: selection) {
            Text("None").tag(ShotReference?.none)
            ForEach(model.shotChoices, id: \.ref) { choice in
                Text(choice.name).tag(Optional(choice.ref))
            }
        }
    }

    private func cueField<Value>(_ id: UUID, _ key: WritableKeyPath<ServiceCue, Value>, default fallback: Value) -> Binding<Value> {
        Binding(get: { model.settings.cues.first { $0.id == id }?[keyPath: key] ?? fallback }, set: { value in
            var cues = model.settings.cues
            guard let index = cues.firstIndex(where: { $0.id == id }) else { return }
            cues[index][keyPath: key] = value
            model.setCues(cues)
        })
    }

    private func moveCue(_ id: UUID, by step: Int) {
        var cues = model.settings.cues
        guard let from = cues.firstIndex(where: { $0.id == id }), cues.indices.contains(from + step) else { return }
        cues.swapAt(from, from + step)
        model.setCues(cues)
    }

    private func renamePresentation(for id: UUID, to name: String) {
        var cues = model.settings.cues
        guard let index = cues.firstIndex(where: { $0.id == id }), cues[index].presentation != name else { return }
        cues[index].presentation = name
        cues[index].presentationID = nil
        model.setCues(cues)
    }

    private func runCheck(_ id: UUID, _ operation: @escaping @MainActor () async -> String) {
        checking.insert(id)
        Task {
            controlResults[id] = await operation()
            checking.remove(id)
        }
    }

    private func importPlan() {
        importing = true
        importStatus = "Reading the plan…"
        let token = secret
        secret = ""
        Task {
            defer { importing = false }
            do {
                let cues = try await CueSources.planningItems(serviceType: planningType, plan: planningID,
                                                             applicationID: applicationID, secret: token)
                let before = model.settings.cues.count
                model.mergePlanningCues(cues)
                importStatus = "Added \(model.settings.cues.count - before) cues."
            } catch {
                importStatus = error.localizedDescription
            }
        }
    }
}

struct ServiceControls: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var confirmingReset = false

    private func details(_ cue: ServiceCue) -> String {
        var effects: [String] = []
        if let mode = cue.mode { effects.append(mode.title) }
        if let shot = cue.shot {
            effects.append(model.shotChoices.first { $0.ref == shot }?.name ?? "Missing shot")
        }
        if let move = cue.move {
            effects.append(model.moveChoices.first { $0.ref == move }?.name ?? "Missing move")
        }
        return effects.joined(separator: " · ")
    }

    private func nextRow(_ cue: ServiceCue) -> some View {
        let title = cue.title.isEmpty ? "Untitled cue" : cue.title
        let effects = details(cue)
        return HStack(spacing: 8) {
            Text("Next").foregroundStyle(Palette.muted)
            Text(title).bold().lineLimit(1).help(title)
            if !effects.isEmpty {
                Text(effects).foregroundStyle(Palette.muted).lineLimit(1).layoutPriority(-1)
            }
            Button("Run cue") { model.advanceCue(expected: cue) }
                .help("Run “\(title)”" + (effects.isEmpty ? "" : " · " + effects))
            Button("Skip") { model.advanceCue(skip: true, expected: cue) }
                .help("Skip “\(title)” without changing camera jobs")
        }
    }

    var body: some View {
        if !model.settings.cues.isEmpty || model.recoveryNeeded || model.rehearsal {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if model.rehearsal { Label("Rehearsal", systemImage: "play.rectangle").foregroundStyle(Palette.accent) }
                    if let next = model.nextCue {
                        nextRow(next)
                    } else if !model.settings.cues.isEmpty {
                        Label("End of plan", systemImage: "checkmark.circle")
                        Button("Reset plan…") { confirmingReset = true }
                            .confirmationDialog("Return to the first cue?", isPresented: $confirmingReset) {
                                Button("Reset plan") { model.resetCues() }
                            } message: {
                                Text("Clears cue progress and releases shots or moves prepared by the plan.")
                            }
                    }
                    Spacer(minLength: 0)
                    if model.recoveryNeeded {
                        if model.recoveryShot == nil { Button("Set recovery shot…") { openWindow(id: "service") } }
                        else if model.recoveryReady { Button("Take recovery wide") { model.takeRecovery() } }
                        else if model.recoveryPreparing { Text("Checking recovery shot…") }
                        else { Button("Prepare recovery wide") { model.prepareRecovery() }.disabled(!model.canPrepareRecovery) }
                    }
                }
                if let problem = model.cueProblem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(Palette.accent).lineLimit(1).help(problem)
                }
            }
            .font(.callout).padding(8)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
