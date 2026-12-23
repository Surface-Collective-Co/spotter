import XCTest
@testable import SpotterCore

/// Claude can control and customize everything in Spotter. These tests keep it that way: a new
/// setting must get a connector tool (or a stated reason it stays on the Mac) before it ships.
final class ConnectorCoverageTests: XCTestCase {
    /// Every stored property of these types, as "Type.property".
    private func fields() -> [String] {
        var settings = SpotterSettings.starter()
        settings.cues = [ServiceCue(title: "x")]
        var cam = settings.cameras[0]
        cam.stageZone = StageZone()
        let samples: [(String, Any)] = [
            ("SpotterSettings", settings),
            ("CameraConfig", cam),
            ("StageZone", StageZone()),
            ("SavedShot", SavedShot(name: "x", position: PTZPosition(pan: 0, tilt: 0, zoom: 0))),
            ("SavedMove", SavedMove(name: "x", start: PTZPosition(pan: 0, tilt: 0, zoom: 0), end: PTZPosition(pan: 0, tilt: 0, zoom: 0))),
            ("SavedLook", SavedLook(name: "x", picture: PictureSettings())),
            ("PictureSettings", PictureSettings()),
            ("ServiceCue", ServiceCue(title: "x")),
            ("SwitcherConfig", SwitcherConfig()),
            ("KeyRepairConfig", KeyRepairConfig()),
            ("CueSyncConfig", CueSyncConfig()),
            ("RemoteControlConfig", RemoteControlConfig()),
            ("ProgramFeedConfig", ProgramFeedConfig()),
            ("ClaudeConfig", ClaudeConfig()),
            ("CompanionConfig", settings.companion),
            ("LearnConfig", LearnConfig()),
            ("CameraBoundsConfig", CameraBoundsConfig(panMin: -100, panMax: 100, tiltMin: -50, tiltMax: 50, zoomMin: 0, zoomMax: 1000)),
            ("LearnedMotionConfig", LearnedMotionConfig()),
            ("LearnedSpeedZone", LearnedSpeedZone(pan: 0, speedScale: 1.0)),
            ("LearnedDirectorConfig", LearnedDirectorConfig()),
            ("DiscoveryConfig", DiscoveryConfig()),
            ("RecordingConfig", RecordingConfig()),
            ("HyperDeckConfig", HyperDeckConfig(name: "x", host: "")),
            ("VoiceConfig", VoiceConfig()),
            ("VoiceCallName", VoiceCallName()),
        ]
        return samples.flatMap { type, value in
            Mirror(reflecting: value).children.compactMap { $0.label.map { "\(type).\($0)" } }
        }
    }

    func testEverySettingIsReachableThroughClaude() {
        let all = fields()
        XCTAssertGreaterThan(all.count, 80)
        let missing = all.filter { ConnectorCoverage.fields[$0] == nil }
        XCTAssertEqual(missing, [], """
            These settings have no Claude connector tool. Add them to a tool (SpotterTools+Setup.swift and \
            AppModel+ConnectorSetup.swift), show them in get_spotter, and list them in ConnectorCoverage.fields. \
            Only use .onTheMac for secrets and sign-in.
            """)
        let stale = Set(ConnectorCoverage.fields.keys).subtracting(all)
        XCTAssertEqual(stale, [], "ConnectorCoverage lists settings that no longer exist.")
    }

    func testCoverageNamesRealTools() {
        for (field, reach) in ConnectorCoverage.fields {
            if case .tool(let name) = reach {
                XCTAssertTrue(SpotterTools.names.contains(name), "\(field) points at \(name), which isn't a tool")
            }
        }
        XCTAssertFalse(ConnectorCoverage.notThroughClaude.isEmpty)
    }

    func testToolNamesAreUniqueAndSchemasAreObjects() throws {
        let names = SpotterTools.list.compactMap { $0["name"] as? String }
        XCTAssertEqual(names.count, Set(names).count)
        XCTAssertGreaterThanOrEqual(names.count, 25)
        for t in SpotterTools.list {
            let schema = t["inputSchema"] as? [String: Any]
            XCTAssertEqual(schema?["type"] as? String, "object", "\(t["name"]!)")
            let props = schema?["properties"] as? [String: Any] ?? [:]
            for r in schema?["required"] as? [String] ?? [] { XCTAssertNotNil(props[r], "\(t["name"]!) requires \(r)") }
        }
        _ = try JSONSerialization.data(withJSONObject: SpotterTools.list)
    }

    // MARK: The edits

    func testArgsAreReadForgivingly() {
        let a = ToolArgs(["t": "yes", "f": false, "n": "12", "d": 3.6, "none": "none", "zero": 0, "s": "  hi "])
        XCTAssertEqual(a.bool("t"), true)
        XCTAssertEqual(a.bool("f"), false)
        XCTAssertEqual(a.int("n"), 12)
        XCTAssertEqual(a.int("d"), 4)
        XCTAssertNil(a.number("f"))
        XCTAssertTrue(a.isNone("none"))
        XCTAssertTrue(a.isNone("zero"))
        XCTAssertEqual(a.string("s"), "hi")
        XCTAssertFalse(a.has("missing"))
        // Numbers from JSON (1 and 0 too) are numbers, not true/false.
        let json = try! JSONSerialization.jsonObject(with: Data(#"{"one":1,"zero":0,"yes":true}"#.utf8)) as! [String: Any]
        let j = ToolArgs(json)
        XCTAssertEqual(j.string("one"), "1")
        XCTAssertEqual(j.int("one"), 1)
        XCTAssertTrue(j.isNone("zero"))
        XCTAssertNil(j.string("yes"))
        XCTAssertEqual(j.bool("yes"), true)
    }

    func testCameraEdits() throws {
        var c = CameraConfig(name: "Camera 1", host: "10.0.0.1")
        let shot = SavedShot(name: "Wide stage", position: PTZPosition(pan: 0, tilt: 0, zoom: 0))
        c.shots = [shot]
        let said = try ConnectorEdits.camera(&c, ToolArgs([
            "name": "Center", "address": "10.0.0.9", "switcher_input": 2, "fastest_pan_speed": 10,
            "upside_down": true, "fine_tune_headroom": 5, "control_style": "bare",
            "shot_when_stage_empty": "wide STAGE", "stage_area": ["left": 10, "right": 90, "front_edge": 75],
        ]), otherNames: ["Camera 2"])
        XCTAssertEqual(c.name, "Center")
        XCTAssertEqual(c.host, "10.0.0.9")
        XCTAssertEqual(c.switcherInput, 2)
        XCTAssertEqual(c.maxPanSpeed, 10)
        XCTAssertTrue(c.invertPan && c.invertTilt)
        XCTAssertEqual(c.framingVerticalOffset, 0.05, accuracy: 1e-9)
        XCTAssertEqual(c.framing, .raw)
        XCTAssertEqual(c.idleShotID, shot.id)
        XCTAssertEqual(c.stageZone?.minX ?? 0, 0.1, accuracy: 1e-9)
        XCTAssertEqual(c.stageZone?.maxY ?? 0, 0.75, accuracy: 1e-9)
        XCTAssertEqual(said.count, 9)

        _ = try ConnectorEdits.camera(&c, ToolArgs(["switcher_input": "none", "stage_area": "none", "shot_when_stage_empty": "none"]), otherNames: [])
        XCTAssertNil(c.switcherInput)
        XCTAssertNil(c.stageZone)
        XCTAssertNil(c.idleShotID)
    }

    func testCameraEditsRefuseWithoutChangingAnything() {
        var c = CameraConfig(name: "Camera 1")
        let before = c
        for bad: [String: Any] in [["name": "camera 2"], ["fastest_pan_speed": 99], ["shot_when_stage_empty": "Nope"],
                                   ["stage_area": ["left": 60, "right": 62]], ["name": "OK", "upside_down": "maybe"],
                                   ["control_style": "odd"]] {
            XCTAssertThrowsError(try ConnectorEdits.camera(&c, ToolArgs(bad), otherNames: ["Camera 2"]), "\(bad)")
            XCTAssertEqual(c, before, "\(bad)")
        }
        var practice = CameraConfig(name: "Practice", kind: .practice)
        XCTAssertThrowsError(try ConnectorEdits.camera(&practice, ToolArgs(["address": "1.2.3.4"]), otherNames: []))
    }

    func testNewStageEdgesDropAnOldPinButSameEdgesKeepIt() throws {
        var c = CameraConfig(name: "Camera 1")
        var z = StageZone(minX: 0.1, maxX: 0.9, minY: 0, maxY: 0.8)
        z.pinned = PinnedStage(panLeft: -100, panRight: 100, tiltFloor: -50)
        c.stageZone = z
        _ = try ConnectorEdits.camera(&c, ToolArgs(["stage_area": ["left": 10, "right": 90]]), otherNames: [])
        XCTAssertNotNil(c.stageZone?.pinned)
        _ = try ConnectorEdits.camera(&c, ToolArgs(["stage_area": ["left": 20]]), otherNames: [])
        XCTAssertNil(c.stageZone?.pinned)
        XCTAssertEqual(c.stageZone?.minX ?? 0, 0.2, accuracy: 1e-9)
    }

    func testSwitcherEdits() throws {
        var s = SwitcherConfig()
        _ = try ConnectorEdits.switcher(&s, ToolArgs([
            "on": true, "address": "192.168.1.50", "smooth_mix": false, "mix_seconds": 1.5, "auto_switch_worship": true,
            "hold_cameras_while_input_live": 4, "lower_third_key": 2,
            "extra_buttons": [["name": "Slides", "source": "in:4"]], "key_buttons": [["name": "Logo", "key": 3]],
        ]))
        XCTAssertTrue(s.enabled)
        XCTAssertEqual(s.host, "192.168.1.50")
        XCTAssertFalse(s.smoothTakes)
        XCTAssertEqual(s.transitionFrames, 45)
        XCTAssertTrue(s.autoSwitchWorship)
        XCTAssertEqual(s.holdCamerasOnInput, 4)
        XCTAssertEqual(s.lowerThirdKey, 2)
        XCTAssertEqual(s.extraSources.map(\.source), ["IN:4"])
        XCTAssertEqual(s.extraKeys.map(\.keyNumber), [3])
        let before = s
        XCTAssertThrowsError(try ConnectorEdits.switcher(&s, ToolArgs(["on": false, "key_buttons": [["name": "Bad", "key": 9]]])))
        XCTAssertEqual(s, before)
        _ = try ConnectorEdits.switcher(&s, ToolArgs(["hold_cameras_while_input_live": 0, "lower_third_key": "none"]))
        XCTAssertNil(s.holdCamerasOnInput)
        XCTAssertNil(s.lowerThirdKey)
    }

    func testLyricsRepairEdits() throws {
        var s = SwitcherConfig()
        _ = try ConnectorEdits.switcher(&s, ToolArgs(["lyrics_repair": [
            "on": true, "key": 2, "blend": "additive", "lyrics_input": 5, "recording_bank": 2, "recording_number": 7]]))
        XCTAssertEqual(s.keyRepair, KeyRepairConfig(enabled: true, key: 2, blend: .additive, input: 5, controlBank: 2, controlNumber: 7))
        let before = s
        for bad: [String: Any] in [["blend": "glow"], ["on": false, "lyrics_input": 40], ["key": 5]] {
            XCTAssertThrowsError(try ConnectorEdits.switcher(&s, ToolArgs(["lyrics_repair": bad])))
            XCTAssertEqual(s, before)
        }
        _ = try ConnectorEdits.switcher(&s, ToolArgs(["lyrics_repair": ["lyrics_input": 0, "recording_number": 0]]))
        XCTAssertNil(s.keyRepair.input)
        XCTAssertNil(s.keyRepair.controlNumber)
        XCTAssertTrue(s.keyRepair.enabled)
    }

    func testServiceSettingEdits() throws {
        var cues = CueSyncConfig()
        _ = try ConnectorEdits.cueSync(&cues, ToolArgs(["change_moment_from_slides": true, "worship_lyrics_key": 1,
                                                        "moment_keywords": ["invitation": "altar, response"]]))
        XCTAssertTrue(cues.enabled)
        XCTAssertEqual(cues.worshipKeyer, 1)
        XCTAssertEqual(cues.invitationKeywords, "altar, response")
        var feed = ProgramFeedConfig()
        _ = try ConnectorEdits.programFeed(&feed, ToolArgs(["program_feed": ["on": true, "input": "DeckLink Quad (8)"]]))
        XCTAssertTrue(feed.enabled)
        XCTAssertEqual(feed.input, "DeckLink Quad (8)")
        var remote = RemoteControlConfig()
        XCTAssertThrowsError(try ConnectorEdits.remoteControl(&remote, ToolArgs(["remote_control_port": 80])))
        _ = try ConnectorEdits.remoteControl(&remote, ToolArgs(["remote_control_on": true]))
        XCTAssertTrue(remote.enabled)
    }

    func testFollowFramingEdits() throws {
        var f = FollowFraming()
        _ = try ConnectorEdits.followFraming(&f, ToolArgs(["headroom": "more", "placement": "left_third"]))
        XCTAssertEqual(f, FollowFraming(headroom: .more, placement: .leftThird))
        XCTAssertThrowsError(try ConnectorEdits.followFraming(&f, ToolArgs(["placement": "top"])))
    }
}
