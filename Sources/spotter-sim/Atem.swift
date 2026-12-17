import Foundation
import SpotterCore

/// A pretend ATEM to point Spotter at. Type a line to act as someone at its panel.
func runAtem() {
    var setup = FakeAtem.Setup()
    setup.inputs = max(1, min(40, Int(option("--inputs") ?? "4") ?? 4))
    setup.loseEvery = Int(option("--lose-every") ?? "0") ?? 0
    let port = UInt16(option("--port") ?? "9910") ?? 9910
    let lyrics = Int(option("--lyrics-key") ?? "1") ?? 1
    let atem = FakeAtem(setup)
    atem.onCommand = { print("ATEM: \($0)") }
    do { try atem.start(port: port) } catch { print("Couldn't listen on UDP \(port): \(error)"); exit(1) }
    print("Pretend ATEM on UDP \(port), \(setup.inputs) inputs, lyrics on \(SwitcherMake.atem.keyName(lyrics).lowercased())")
    func after(_ name: String, _ what: String, _ run: @escaping () -> Void) {
        guard let wait = option(name).flatMap(Double.init) else { return }
        Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { _ in print("Panel: \(what)"); run() }
    }
    after("--panel-spoils", "lyrics settings changed") { atem.panelSpoilsKey(lyrics) }
    after("--panel-lyrics", "lyrics on") { atem.panelKey(lyrics, on: true) }
    after("--panel-lyrics-off", "lyrics off") { atem.panelKey(lyrics, on: false) }
    RunLoop.main.run()
}
