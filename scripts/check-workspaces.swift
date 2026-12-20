// Executed by check-workspaces.sh only. All network destinations are local simulators.
import AppKit
import SpotterCore
@testable import Spotter

struct CheckFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func require(_ passed: Bool, _ label: String) throws {
    if !passed { throw CheckFailure(label) }
}

@MainActor
func waitFor(_ label: String, _ condition: () -> Bool) throws {
    let deadline = Date().addingTimeInterval(12)
    while !condition() {
        guard Date() < deadline else { throw CheckFailure("Timed out waiting for \(label)") }
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
    }
}

@MainActor
func verify(_ make: SwitcherMake) throws {
    let fake = FakeAtem()
    let ross = Process()
    let port = Int.random(in: 30000...39999)
    let tally = Int.random(in: 40000...48999)
    if make == .atem {
        try fake.start()
        try waitFor("pretend ATEM") { fake.port != 0 }
    } else {
        ross.executableURL = URL(fileURLWithPath: ".build/debug/spotter-sim")
        ross.arguments = ["switcher", "--port", String(port), "--tally-to", "127.0.0.1:\(tally)"]
        try ross.run()
    }
    defer {
        if ross.isRunning { ross.terminate(); ross.waitUntilExit() }
        if make == .atem { fake.stop() }
    }

    let sources = (1...4).map { SwitcherButtonConfig(name: "Input \($0)", source: RossTalk.input($0)) }
    let config = SwitcherConfig(enabled: true, host: "127.0.0.1", port: make == .atem ? Int(fake.port) : port,
                                tallyPort: tally, transitionFrames: 12, extraSources: sources, make: make)
    var settings = SpotterSettings(cameras: [], switcher: config, mode: .preaching)
    settings.discovery.scanOnLaunch = false
    settings.companion.enabled = false
    settings.remoteControl.enabled = false
    settings.cues = [ServiceCue(title: "Welcome"), ServiceCue(title: "Song"), ServiceCue(title: "Message")]
    try SettingsStore().save(settings)
    let model = AppModel()
    try require(model.settings == settings, "Settings were not isolated")
    model.start()
    defer { model.shutdown() }
    try waitFor("program 1") { model.workspaceProgram == [1] }
    model.advanceCue(expected: settings.cues[0])
    model.advanceCue(expected: settings.cues[0])
    try require(model.nextCue == settings.cues[1], "Stale cue action advanced the plan")
    model.advanceCue(skip: true, expected: settings.cues[1])
    try require(model.nextCue?.title == "Message" && model.cueProgress.lastRun == settings.cues.first?.id, "Skip advanced the wrong cue")

    func choice(_ input: Int) -> WorkspaceTake {
        WorkspaceTake(button: sources[input - 1], program: model.deskProgram, mode: model.mode,
                      rehearsal: model.rehearsal, make: make, mix: model.switcher.smoothTakes)
    }
    let first = choice(3)
    model.takeFromWorkspace(first)
    model.takeFromWorkspace(first)
    try waitFor("mix to 3") { model.workspaceProgram == [3] && !model.isSendingSwitcherCommand && !model.workspaceOutput.blocked }
    try require(model.workspaceOutput.previous == 1 && model.workspaceOutput.completed == 1, "Unexpected mix history")
    var cut = model.switcher
    cut.smoothTakes = false
    model.updateSwitcher(cut)
    model.takeFromWorkspace(choice(2))
    try waitFor("cut to 2") { model.workspaceProgram == [2] && !model.isSendingSwitcherCommand && !model.workspaceOutput.blocked }
    try require(model.workspaceOutput.previous == 3 && model.workspaceOutput.completed == 2, "Unexpected cut history")
    model.setRehearsal(true)
    model.takeFromWorkspace(choice(4))
    try require(model.deskProgram == [4] && model.workspaceProgram == [2], "Rehearsal changed live output")
    let stale = choice(1)
    model.setRehearsal(false)
    model.takeFromWorkspace(stale)
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    try require(model.deskProgram == [2] && model.workspaceOutput.completed == 0, "Stale take replayed")
    if make == .atem {
        try require(fake.program == 2 && !fake.isRecording && fake.streamPhase == .off, "Unexpected physical output")
    }
    print("\(make.shortName): mix, cut, tally, duplicate press, cue progress, rehearsal isolation and stale confirmation passed")
}

guard let path = ProcessInfo.processInfo.environment["SPOTTER_SETTINGS"],
      !FileManager.default.fileExists(atPath: path) else { fatalError("Use check-workspaces.sh with fresh settings") }
_ = NSApplication.shared
do {
    try verify(.atem)
    try verify(.ross)
} catch {
    print("Workspace check failed: \(error)")
    exit(1)
}
