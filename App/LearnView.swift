import AppKit
import SpotterCore
import SwiftUI

/// Learn mode: watch the operators, read the report, keep the shot styles they repeat.
struct LearnView: View {
    @Environment(AppModel.self) private var model
    @State private var selected: URL?
    @State private var version = 0
    @State private var problem: String?
    @State private var confirmingForget = false

    var body: some View {
        Form {
            Section {
                Toggle("Watch the operators this service", isOn: Binding(get: { model.isLearningService }, set: { model.setLearnMode($0) }))
                Toggle("Also learn quietly whenever a camera is run by hand", isOn: Binding(
                    get: { model.settings.learn.quietLearning }, set: { model.setQuietLearning($0) }))
                Toggle("Let Spotter change framing and timing from what it learns", isOn: Binding(
                    get: { model.settings.learn.adoptChanges }, set: { model.setAdoptLearned($0) }))
                Text(model.learnLine).foregroundStyle(Palette.muted)
                if !model.learnAnalysing.isEmpty {
                    HStack { ProgressView().controlSize(.small); Text("Reading the pictures and writing the report…") }
                }
            } header: { Text("Learn mode") } footer: {
                Text("With the switch on, Spotter keeps its hands off every camera and the switcher, and watches how the operators run them. When it's turned off (or after 4 hours) Spotter writes a report, learns from the good choices only, and shows the shots they kept coming back to. Pictures stay on this Mac.")
            }

            activeLearnedSection

            if model.learnSessions.isEmpty {
                Section { Text("No sessions yet. Turn on the switch before a service.").foregroundStyle(Palette.muted) }
            } else {
                Section("Session") {
                    Picker("Session", selection: Binding(get: { selected ?? model.learnSessions.first?.folder }, set: { selected = $0 })) {
                        ForEach(model.learnSessions) { s in
                            Text(title(s)).tag(URL?.some(s.folder))
                        }
                    }
                }
                if let s = current {
                    if let outcome = s.outcome {
                        reportSection(outcome)
                        insightsSection(outcome)
                        changesSection(outcome, folder: s.folder)
                        jobsSection(outcome)
                        stylesSection(outcome, folder: s.folder)
                    } else {
                        Section { Text("This session hasn't been read yet.").foregroundStyle(Palette.muted) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.loadLearnSessions() }
        .alert("Couldn't do that", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: { Text(problem ?? "") }
        .confirmationDialog("Forget learned bounds, speeds, and switching preferences?", isPresented: $confirmingForget) {
            Button("Forget learned settings", role: .destructive) { model.clearLearnedMemory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saved shots, moves, and past session reports stay as they are.")
        }
    }

    private var current: LearnSessionSummary? {
        model.learnSessions.first { $0.folder == (selected ?? model.learnSessions.first?.folder) }
    }

    private func title(_ s: LearnSessionSummary) -> String {
        let kind = s.info.kind == .service ? "Service" : "Quiet learning"
        return "\(s.info.started.formatted(date: .abbreviated, time: .shortened)) · \(kind)"
    }

    // MARK: Report

    @ViewBuilder private var activeLearnedSection: some View {
        let learnedCams = model.settings.cameras.filter { $0.operatingBounds != nil || $0.learnedMotion != nil }
        let hasDir = model.settings.directorPreferences != nil
        if !learnedCams.isEmpty || hasDir {
            Section {
                ForEach(learnedCams) { cam in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(cam.name).font(.headline)
                        if let b = cam.operatingBounds {
                            Text("Safe bounds: pan \(deg(b.panMin))…\(deg(b.panMax)), tilt \(deg(b.tiltMin))…\(deg(b.tiltMax)), zoom \(pct(b.zoomMin))…\(pct(b.zoomMax))")
                                .font(.callout).foregroundStyle(Palette.muted)
                        }
                        if let m = cam.learnedMotion {
                            Text(String(format: "Speeds: on air %.2f, off air %.2f, glide %.2f%@",
                                        m.onAirMaxSpeed, m.relaxedMaxSpeed, m.glideSpeed,
                                        m.speedZones.isEmpty ? "" : " · \(m.speedZones.count) room speed zone\(m.speedZones.count == 1 ? "" : "s")"))
                                .font(.callout).foregroundStyle(Palette.muted)
                        }
                    }
                    .padding(.vertical, 2)
                }
                if let dir = model.settings.directorPreferences {
                    Text("Auto-switching prefers \(dir.cameraWeights.count) camera\(dir.cameraWeights.count == 1 ? "" : "s") from past services.")
                        .font(.callout).foregroundStyle(Palette.muted)
                }
                HStack {
                    Spacer()
                    Button("Forget learned settings", role: .destructive) { confirmingForget = true }
                }
            } header: { Text("What Spotter uses now") }
        }
    }

    @ViewBuilder private func reportSection(_ o: LearnOutcome) -> some View {
        Section {
            Picker("", selection: $version) {
                Text("Direct (for leaders)").tag(0)
                Text("Coaching (for volunteers)").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(version == 0 ? o.report.direct : o.report.coaching)
                .textSelection(.enabled)
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(version == 0 ? o.report.direct : o.report.coaching, forType: .string)
                }
            }
        } header: { Text("Report") }
    }

    @ViewBuilder private func changesSection(_ o: LearnOutcome, folder: URL) -> some View {
        if !o.changes.isEmpty {
            Section {
                ForEach(o.changes) { c in
                    HStack {
                        Text(model.describeLearned(c, in: o)).strikethrough(c.undone)
                        Spacer()
                        if c.undone {
                            Text("Undone").foregroundStyle(Palette.muted)
                        } else {
                            Button("Undo") { problem = model.undoLearned(c.id, in: folder) }
                        }
                    }
                }
            } header: { Text("What Spotter changed") } footer: {
                Text("Spotter adapts framing, worship timing, stage bounds, default return shots, movement speeds, and auto-switching from what it learns. Undo puts the old setting back, unless someone changed it since.")
            }
        }
    }

    @ViewBuilder private func insightsSection(_ o: LearnOutcome) -> some View {
        let r = o.result
        if !r.actionHotspots.isEmpty || !r.bounds.isEmpty || !r.defaults.isEmpty || !r.motionProfiles.isEmpty {
            Section {
                ForEach(r.info.cameras, id: \.key) { cam in
                    let hotspots = r.actionHotspots.filter { $0.camera == cam.key }
                    let bounds = r.bounds[cam.key]
                    let def = r.defaults.first { $0.camera == cam.key && $0.mode == nil }
                    let mp = r.motionProfiles[cam.key]
                    if !hotspots.isEmpty || bounds != nil || def != nil || mp != nil {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(cam.name).font(.headline)
                            if let top = hotspots.first {
                                Text("Action area: centred near \(deg(top.pan)) pan (span ~\(degSpan(top.panSpan)))"
                                     + (top.roamBodyHeights >= 2 ? " · speaker roams ~\(String(format: "%.1f", top.roamBodyHeights)) body heights" : ""))
                                    .font(.callout)
                            }
                            if let b = bounds {
                                Text("Bounds: pan \(deg(b.workingPanMin))…\(deg(b.workingPanMax)), tilt \(deg(b.workingTiltMin))…\(deg(b.workingTiltMax)), zoom \(pct(b.workingZoomMin))…\(pct(b.workingZoomMax))"
                                     + (b.inferredStage.map { " · stage \(deg(min($0.panLeft, $0.panRight)))…\(deg(max($0.panLeft, $0.panRight)))" } ?? ""))
                                    .font(.callout)
                                    .foregroundStyle(Palette.muted)
                            }
                            if let def {
                                Text("Defaults back to: \(deg(def.position.pan)) pan, \(pct(def.position.zoom)) zoom"
                                     + (def.reading.map { " (\($0.summary.lowercased()))" } ?? "")
                                     + " · \(def.visits)×")
                                    .font(.callout)
                                    .foregroundStyle(Palette.muted)
                            }
                            if let mp {
                                Text(speedSummary(mp))
                                    .font(.callout)
                                    .foregroundStyle(Palette.muted)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: { Text("Room, bounds & speeds") } footer: {
                Text("Spotter remembers action zones, bounds, default return spots, and movement speeds across sessions so its automations fit your room and operators.")
            }
        }
    }

    private func deg(_ units: Int) -> String { String(format: "%+.0f°", Double(units) / Visca.unitsPerDegree) }
    private func degSpan(_ units: Int) -> String { "\(Int((Double(units) / Visca.unitsPerDegree).rounded()))°" }
    private func pct(_ zoom: Int) -> String { "\(Int((Double(zoom) / Double(Visca.zoomMax) * 100).rounded()))%" }

    private func speedSummary(_ mp: CameraMotionProfile) -> String {
        var parts: [String] = []
        if let on = mp.onAir { parts.append(String(format: "on air %.2f widths/s", on.medianWidthsPerSecond)) }
        if let off = mp.offAir { parts.append(String(format: "off air %.2f widths/s", off.medianWidthsPerSecond)) }
        if mp.atPoints.count >= 2 {
            let pts = mp.atPoints.prefix(3).map { String(format: "%@: %.2f", deg($0.pan), $0.medianWidthsPerSecond) }.joined(separator: ", ")
            parts.append("at points (\(pts))")
        }
        return "Speeds: " + (parts.isEmpty ? "steady" : parts.joined(separator: " · "))
    }

    @ViewBuilder private func jobsSection(_ o: LearnOutcome) -> some View {
        if !o.result.jobs.isEmpty {
            Section {
                ForEach(Array(o.result.jobs.enumerated()), id: \.offset) { _, j in
                    HStack {
                        VStack(alignment: .leading) {
                            Text("\(o.result.cameraName(j.camera)) in \(j.mode.title.lowercased()): " + jobText(j, o))
                            Text("Because " + j.reason + ".").foregroundStyle(Palette.muted).font(.callout)
                        }
                        Spacer()
                        Button("Use this") { problem = model.useSuggestedJob(j, outcome: o) }
                    }
                }
            } header: { Text("Suggested camera jobs") }
        }
    }

    private func jobText(_ j: JobSuggestion, _ o: LearnOutcome) -> String {
        switch j.kind {
        case .follow: return "follow a person (\(j.size?.shortName.lowercased() ?? "medium"))"
        case .holdStyle:
            let name = o.result.styles.first { $0.id == j.styleID }.map(o.name(of:)) ?? "its main shot"
            return "hold “\(name)”"
        }
    }

    @ViewBuilder private func stylesSection(_ o: LearnOutcome, folder: URL) -> some View {
        let byCamera = Dictionary(grouping: o.result.styles, by: \.camera)
        ForEach(o.result.info.cameras.filter { byCamera[$0.key] != nil }, id: \.key) { cam in
            Section {
                ForEach(byCamera[cam.key] ?? []) { style in
                    StyleRow(style: style, outcome: o, picture: style.pictureTime.flatMap { LearnLog(folder: folder).picture(camera: cam.key, at: $0) })
                }
                ForEach(o.result.moveStyles.filter { $0.camera == cam.key }) { m in
                    HStack {
                        Image(systemName: "arrow.right.circle").foregroundStyle(Palette.accent)
                        VStack(alignment: .leading) {
                            Text("Move: " + moveName(m, o))
                            Text("\(Int(m.seconds)) seconds · done \(m.count) times").foregroundStyle(Palette.muted).font(.callout)
                        }
                        Spacer()
                        Button("Save as move") { if model.saveMoveStyle(m, name: moveName(m, o)) == nil { problem = "That camera is gone." } }
                    }
                }
            } header: { Text("Shot styles: \(cam.name)") } footer: {
                Text("Each style is the average of the times the operators used that framing. Save one as a shot (or a repeated move as a move) to use it in camera jobs and cues.")
            }
        }
    }

    private func moveName(_ m: MoveStyle, _ o: LearnOutcome) -> String {
        let parts = m.name.components(separatedBy: " to ")
        guard parts.count == 2 else { return m.name }
        func styleName(_ n: String) -> String { o.result.styles.first { $0.camera == m.camera && $0.name == n }.map(o.name(of:)) ?? n }
        return "\(styleName(parts[0])) to \(styleName(parts[1]))"
    }
}

private struct StyleRow: View {
    @Environment(AppModel.self) private var model
    let style: ShotStyle
    let outcome: LearnOutcome
    let picture: Data?
    @State private var saved = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let picture, let image = NSImage(data: picture) {
                    Image(nsImage: image).resizable().aspectRatio(16 / 9, contentMode: .fit)
                } else {
                    Rectangle().fill(Palette.raised).overlay(Image(systemName: "photo").foregroundStyle(Palette.muted))
                }
            }
            .frame(width: 192, height: 108)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 4) {
                Text(outcome.name(of: style)).font(.headline)
                Text(style.reading.summary)
                Text("\(style.moments.map(\.title).joined(separator: ", ")) · used \(style.count)× · \(minutes) min")
                    .foregroundStyle(Palette.muted).font(.callout)
                if outcome.places[style.id] == .congregation {
                    Label("Shows the congregation: kept off the screen in the invitation.", systemImage: "eye.slash").foregroundStyle(Palette.accent)
                }
            }
            Spacer()
            Button(saved ? "Saved" : "Save as shot") {
                saved = model.saveStyleAsShot(style, outcome: outcome) != nil
            }
            .disabled(saved)
        }
        .padding(.vertical, 4)
    }

    private var minutes: String {
        let m = style.seconds / 60
        return m < 1 ? "<1" : String(Int(m.rounded()))
    }
}
