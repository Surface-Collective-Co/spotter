import Foundation

/// A change Spotter made from what it learned (or would make), with the value before it.
public struct LearnedChange: Codable, Equatable, Identifiable, Sendable {
    public enum What: Codable, Equatable, Sendable {
        case followFraming(camera: String, mode: ServiceMode, beforeSize: ShotSize, beforeFraming: FollowFraming,
                           afterSize: ShotSize, afterFraming: FollowFraming)
        case worshipHold(before: Int, after: Int)
        case stageZone(camera: String, before: StageZone?, after: StageZone)
        case idleShot(camera: String, shotID: UUID, shotName: String, createdShot: SavedShot?, before: UUID?, after: UUID)
        case operatingBounds(camera: String, before: CameraBoundsConfig?, after: CameraBoundsConfig)
        case motionTuning(camera: String, before: LearnedMotionConfig?, after: LearnedMotionConfig)
        case directorPreferences(before: LearnedDirectorConfig?, after: LearnedDirectorConfig)
    }
    public var id: UUID
    public var what: What
    public var undone: Bool

    public init(id: UUID = UUID(), what: What, undone: Bool = false) { self.id = id; self.what = what; self.undone = undone }
}

/// The two write-ups of a session: direct (for whoever runs the cameras ministry) and coaching
/// (to hand to the volunteers). Neither names a person; both are plain text.
public struct LearnReport: Codable, Equatable, Sendable {
    public var headline: String
    public var direct: String
    public var coaching: String

    public static func make(_ r: LearnResult, changes: [LearnedChange] = [], timeZone: TimeZone = .current) -> LearnReport {
        let weak = r.findings.filter(\.weak)
        let serious = weak.filter(\.serious)
        let good = r.findings.filter { !$0.weak }
        let minutes = Int(((r.end - r.start) / 60).rounded())
        let headline: String
        if !serious.isEmpty {
            headline = "\(serious.count) shot\(serious.count == 1 ? "" : "s") may have shown the congregation during the invitation. "
                + "\(good.count) good choices, \(weak.count) to work on."
        } else {
            headline = "\(minutes) minutes watched: \(good.count) good choices, \(weak.count) to work on, \(r.styles.count) shot styles learned."
        }

        func clock(_ t: Double) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US")
            f.timeZone = timeZone
            f.dateFormat = "h:mm a"
            return f.string(from: Date(timeIntervalSince1970: t)).lowercased()
        }
        func name(_ key: String) -> String { r.cameraName(key) }

        // MARK: Direct
        var d: [String] = [headline, ""]
        if !r.knowsOnAir {
            d.append("Spotter couldn't tell which camera was on the screen (no tally or program feed), so it judged framing only, not cuts or live moves.")
            d.append("")
        }
        d.append("HOW THE CAMERAS WERE USED")
        let modes = ServiceMode.allCases.filter { m in r.usage.contains { $0.mode == m && $0.seconds >= 60 } }
        for m in modes {
            let us = r.usage.filter { $0.mode == m }
            let parts = us.sorted { $0.liveSeconds > $1.liveSeconds }.map { u -> String in
                var s = name(u.camera)
                if r.knowsOnAir { s += ": live \(Int((u.liveSeconds / 60).rounded())) min, taken \(u.timesTaken)×" }
                s += ", \(u.moves) move\(u.moves == 1 ? "" : "s")"
                if let style = r.styles.filter({ $0.camera == u.camera && $0.moments.contains(m) }).max(by: { $0.seconds < $1.seconds }) {
                    s += ", mostly \(style.reading.summary.lowercased())"
                }
                return s
            }
            d.append("\(m.title): " + parts.joined(separator: "; ") + ".")
        }

        let goodKinds = Dictionary(grouping: good, by: \.kind).mapValues(\.count)
        d.append("")
        d.append("WHAT WENT WELL")
        var wins: [String] = []
        if let n = goodKinds[.goodMove], n > 0 { wins.append("\(n) smooth, steady moves") }
        if let n = goodKinds[.goodShot], n > 0 { wins.append("\(n) well-framed shots") }
        if let n = goodKinds[.goodCut], n > 0 { wins.append("\(n) cleanly timed cuts") }
        if r.holds.contains(where: { $0.mode == .invitation }) && serious.isEmpty { wins.append("the congregation stayed off the screen in the invitation") }
        d.append(wins.isEmpty ? "Not enough to judge yet." : wins.joined(separator: "; ") + ".")

        d.append("")
        d.append("TO WORK ON")
        if weak.isEmpty {
            d.append("Nothing stood out.")
        } else {
            // Repeated problems once, with how often and when.
            let grouped = Dictionary(grouping: weak, by: { "\($0.camera)|\($0.kind.rawValue)" })
                .values.sorted { a, b in (a[0].serious ? 0 : 1, -a.count, a[0].t) < (b[0].serious ? 0 : 1, -b.count, b[0].t) }
            for g in grouped.prefix(12) {
                let f = g[0]
                let when = g.prefix(4).map { clock($0.t) }.joined(separator: ", ") + (g.count > 4 ? " and \(g.count - 4) more" : "")
                d.append("\(f.serious ? "IMPORTANT: " : "")\(name(f.camera)) \(f.what)" + (g.count > 1 ? " (\(g.count) times: \(when))" : " (\(when))")
                         + ". Better: \(f.better).")
            }
        }

        if !r.jobs.isEmpty {
            d.append("")
            d.append("SUGGESTED CAMERA JOBS")
            for j in r.jobs {
                let job = j.kind == .follow ? "follow a person (\(j.size?.shortName.lowercased() ?? "medium"))" : "hold “\(r.styles.first { $0.id == j.styleID }?.name ?? "its main shot")”"
                d.append("\(name(j.camera)) in \(j.mode.title.lowercased()): \(job), because \(j.reason).")
            }
        }

        let applied = changes.filter { !$0.undone }
        if !applied.isEmpty {
            d.append("")
            d.append("WHAT SPOTTER CHANGED (each can be undone)")
            for c in applied { d.append(describe(c, name: name)) }
        } else if !r.framing.isEmpty || r.worshipHold != nil {
            d.append("")
            d.append("WHAT SPOTTER LEARNED")
            for a in r.framing {
                d.append("\(name(a.camera)) in \(a.mode.title.lowercased()): \(a.size.shortName.lowercased()), \(a.framing.headroom.label.lowercased()), \(a.framing.placement.label.lowercased()) (from \(a.count) shots, \(Int(a.seconds / 60)) min).")
            }
            if let h = r.worshipHold { d.append("Worship shots typically stayed up \(h) seconds.") }
        }

        if !r.actionHotspots.isEmpty || !r.bounds.isEmpty || !r.defaults.isEmpty {
            d.append("")
            d.append("ROOM, BOUNDS & DEFAULTS")
            for cam in r.info.cameras {
                var lines: [String] = []
                let camSpots = r.actionHotspots.filter { $0.camera == cam.key }
                if let top = camSpots.first {
                    let spanDeg = Int((Double(top.panSpan) / Visca.unitsPerDegree).rounded())
                    let roamNote = top.roamBodyHeights >= 2.0 ? ", speaker roams ~\(String(format: "%.1f", top.roamBodyHeights)) body heights" : ""
                    lines.append("main action around \(deg(top.pan)) pan (span ~\(spanDeg)°\(roamNote))")
                }
                if let b = r.bounds[cam.key] {
                    lines.append("working bounds pan \(deg(b.workingPanMin))…\(deg(b.workingPanMax)), tilt \(deg(b.workingTiltMin))…\(deg(b.workingTiltMax)), zoom \(Int(Double(b.workingZoomMin) / Double(Visca.zoomMax) * 100))…\(Int(Double(b.workingZoomMax) / Double(Visca.zoomMax) * 100))%")
                    if let st = b.inferredStage {
                        lines.append("inferred stage \(deg(min(st.panLeft, st.panRight)))…\(deg(max(st.panLeft, st.panRight)))")
                    }
                }
                if let def = r.defaults.first(where: { $0.camera == cam.key && $0.mode == nil }) {
                    let shotText = def.reading.map { " (\($0.summary.lowercased()))" } ?? ""
                    lines.append("defaults back to \(deg(def.position.pan)) pan\(shotText) (\(def.visits)×, \(Int((def.seconds / 60).rounded())) min)")
                }
                if !lines.isEmpty {
                    d.append("\(cam.name): " + lines.joined(separator: "; ") + ".")
                }
            }
        }

        if !r.motionProfiles.isEmpty {
            d.append("")
            d.append("MOVEMENT & SPEED PROFILE")
            for cam in r.info.cameras {
                guard let mp = r.motionProfiles[cam.key] else { continue }
                var parts: [String] = []
                if let on = mp.onAir {
                    parts.append(String(format: "on air ~%.2f widths/s (ease %.0f%%)", on.medianWidthsPerSecond, on.meanEaseScore * 100))
                }
                if let off = mp.offAir {
                    parts.append(String(format: "off air ~%.2f widths/s", off.medianWidthsPerSecond))
                }
                if let n = mp.nudges, let rep = mp.repositions {
                    parts.append(String(format: "nudges %.2f vs wider pans %.2f widths/s", n.medianWidthsPerSecond, rep.medianWidthsPerSecond))
                }
                if mp.atPoints.count >= 2 {
                    let pts = mp.atPoints.prefix(3).map { p in
                        String(format: "%@: %.2f widths/s", deg(p.pan), p.medianWidthsPerSecond)
                    }.joined(separator: ", ")
                    parts.append("by spot (\(pts))")
                }
                if !parts.isEmpty {
                    d.append("\(cam.name): " + parts.joined(separator: "; ") + ".")
                }
            }
        }

        // MARK: Coaching
        var c: [String] = ["Thank you for running cameras today. Here's what Spotter noticed.", "", "Keep doing this:"]
        var strengths: [String] = []
        if (goodKinds[.goodMove] ?? 0) > 0 { strengths.append("Your camera moves were smooth and steady. That looks great on the screen.") }
        if (goodKinds[.goodShot] ?? 0) > 0 { strengths.append("Most of your shots were well framed, with the person easy to see.") }
        if r.holds.contains(where: { $0.mode == .invitation }) && serious.isEmpty {
            strengths.append("You kept the congregation off the screen during the invitation, which protects people in a personal moment.")
        }
        if (goodKinds[.goodCut] ?? 0) > 0 { strengths.append("Your cameras were settled and ready when they were taken live.") }
        if strengths.isEmpty { strengths.append("You showed up and served. Every service gets easier.") }
        c += strengths.prefix(3).map { "• " + $0 }
        c.append("")
        c.append("Try this next time:")
        let tips = Dictionary(grouping: weak, by: \.kind).sorted { a, b in
            (a.value[0].serious ? 0 : 1, -a.value.count) < (b.value[0].serious ? 0 : 1, -b.value.count)
        }.prefix(2).map { coachingTip($0.key, fallback: $0.value[0].better) }
        c += (tips.isEmpty ? ["Keep going just like this."] : tips).map { "• " + $0 }

        return LearnReport(headline: headline, direct: d.joined(separator: "\n"), coaching: c.joined(separator: "\n"))
    }

    public static func describe(_ c: LearnedChange, name: (String) -> String) -> String {
        switch c.what {
        case let .followFraming(camera, mode, beforeSize, beforeFraming, afterSize, afterFraming):
            var parts: [String] = []
            if beforeSize != afterSize { parts.append("\(beforeSize.shortName.lowercased()) → \(afterSize.shortName.lowercased())") }
            if beforeFraming.headroom != afterFraming.headroom { parts.append("\(afterFraming.headroom.label.lowercased())") }
            if beforeFraming.placement != afterFraming.placement { parts.append("placement: \(afterFraming.placement.label.lowercased())") }
            return "\(name(camera)) in \(mode.title.lowercased()): " + parts.joined(separator: ", ") + "."
        case let .worshipHold(before, after):
            return "Worship shots now stay up \(after) seconds before Spotter suggests another (was \(before))."
        case let .stageZone(camera, _, after):
            if let p = after.pinned {
                return "\(name(camera)): learned the stage bounds (\(deg(min(p.panLeft, p.panRight))) to \(deg(max(p.panLeft, p.panRight))) pan)."
            }
            return "\(name(camera)): learned the stage area."
        case let .idleShot(camera, _, shotName, createdShot, _, _):
            return "\(name(camera)): goes to “\(shotName)” when nobody is on the stage" + (createdShot != nil ? " (saved from where operators default back to)." : ".")
        case let .operatingBounds(camera, before, after):
            return "\(name(camera)): " + (before == nil ? "learned safe pan/tilt/zoom bounds" : "updated safe pan/tilt/zoom bounds")
                + " (pan \(deg(after.panMin))…\(deg(after.panMax)), zoom \(Int(Double(after.zoomMin) / Double(Visca.zoomMax) * 100))…\(Int(Double(after.zoomMax) / Double(Visca.zoomMax) * 100))%)."
        case let .motionTuning(camera, before, after):
            return String(format: "%@: %@ movement speeds from watching (on air %.2f, off air %.2f, glide %.2f%@).",
                          name(camera), before == nil ? "tuned" : "updated",
                          after.onAirMaxSpeed, after.relaxedMaxSpeed, after.glideSpeed,
                          after.speedZones.isEmpty ? "" : ", \(after.speedZones.count) room speed zone\(after.speedZones.count == 1 ? "" : "s")")
        case let .directorPreferences(before, after):
            let cams = after.cameraWeights.count
            return "Auto-switching \(before == nil ? "learned" : "updated") preferences across \(cams) camera\(cams == 1 ? "" : "s")."
        }
    }

    private static func deg(_ units: Int) -> String {
        let d = Double(units) / Visca.unitsPerDegree
        return String(format: "%+.0f°", d)
    }

    static func coachingTip(_ kind: LearnFinding.Kind, fallback: String) -> String {
        switch kind {
        case .congregation: return "During the invitation, keep every camera on the stage (the pastor, the pianist, the singer), even when it isn't live."
        case .fastMove: return "When your camera is live, move slowly, slower than feels natural. If you need to move fast, wait until it's off the screen."
        case .abruptMove: return "Ease into moves: start gently, then speed up, and slow down again before you stop."
        case .unsettledCut: return "Get your shot ready and still before it's taken live."
        case .shortShot: return "Let each shot stay up for at least 3–4 seconds so people can take it in."
        case .longShot: return "In songs, change the shot every 10–20 seconds or add a slow push in, to keep it alive."
        case .headCut: return "Keep the whole head in the picture, with a little space above it."
        case .emptyHeadroom: return "Put the person's eyes about a third of the way down the picture, without too much empty space above."
        case .jointCut: return "Avoid letting the bottom of the picture cut at the knees or ankles. Mid-thigh or the whole person looks better."
        case .lostPerson: return "If the person walks out of your shot, follow them smoothly or zoom out a little."
        default: return fallback.prefix(1).uppercased() + fallback.dropFirst() + "."
        }
    }
}
