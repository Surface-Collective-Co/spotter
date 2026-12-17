import Foundation
import SpotterCore

/// Does something by itself this many seconds after starting, as a person at the panel would.
func after(_ name: String, _ what: String, _ run: @escaping () -> Void) {
    guard let wait = option(name).flatMap(Double.init) else { return }
    Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { _ in print("Panel: \(what)"); run() }
}

/// A pretend ATEM to point Spotter at.
func runAtem() {
    var setup = FakeAtem.Setup()
    setup.inputs = max(1, min(40, Int(option("--inputs") ?? "4") ?? 4))
    setup.loseEvery = Int(option("--lose-every") ?? "0") ?? 0
    setup.tellsSound = !args.contains("--no-levels")
    setup.canRecord = !args.contains("--no-recorder")
    setup.secondsLeft = args.contains("--no-disk") ? nil : Int((Double(option("--minutes") ?? "120") ?? 120) * 60)
    setup.speed = Double(option("--speed") ?? "1") ?? 1
    let port = UInt16(option("--port") ?? "9910") ?? 9910
    let lyrics = Int(option("--lyrics-key") ?? "1") ?? 1
    let atem = FakeAtem(setup)
    atem.onCommand = { print("ATEM: \($0)") }
    do { try atem.start(port: port) } catch { print("Couldn't listen on UDP \(port): \(error)"); exit(1) }
    print("Pretend ATEM on UDP \(port), \(setup.inputs) inputs, lyrics on \(SwitcherMake.atem.keyName(lyrics).lowercased())")
    after("--panel-spoils", "lyrics settings changed") { atem.panelSpoilsKey(lyrics) }
    after("--panel-lyrics", "lyrics on") { atem.panelKey(lyrics, on: true) }
    after("--panel-lyrics-off", "lyrics off") { atem.panelKey(lyrics, on: false) }
    after("--panel-stops", "someone stopped the recording") { atem.panel(recording: false) }
    after("--silent", "the sound was muted") { atem.panel(hasSound: false) }
    after("--sound-back", "the sound is back") { atem.panel(hasSound: true) }
    after("--stream-drops", "the internet went away") { atem.internet(isUp: false) }
    after("--stream-back", "the internet is back") { atem.internet(isUp: true) }
    RunLoop.main.run()
}
