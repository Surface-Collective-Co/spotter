import Foundation
import SpotterCore

/// A pretend HyperDeck recorder to point Spotter at.
func runHyperDeck() {
    var setup = FakeHyperDeck.Setup()
    let minutes = (option("--minutes") ?? "120,60").split(separator: ",").map { Double($0) ?? 0 }
    setup.disks = args.contains("--no-disk") ? [nil, nil] : minutes.map { Int($0 * 60) }
    setup.speed = Double(option("--speed") ?? "1") ?? 1
    setup.remoteOff = args.contains("--remote-off")
    setup.isFull = args.contains("--full")
    setup.ignoresRecord = args.contains("--ignores-record")
    let port = UInt16(option("--port") ?? "9993") ?? 9993
    let deck = FakeHyperDeck(setup)
    deck.onCommand = { print("HyperDeck: \($0)") }
    do { try deck.start(port: port) } catch { print("Couldn't listen on TCP \(port): \(error)"); exit(1) }
    print("Pretend HyperDeck on TCP \(port)")
    after("--panel-stops", "someone pressed Stop") { deck.panel(recording: false) }
    after("--no-picture", "the picture went away") { deck.panel(hasPicture: false) }
    after("--disk-out", "the disks were taken out") { deck.panelTakesDisksOut() }
    after("--unplug", "the network cable came out") { deck.unplug() }
    RunLoop.main.run()
}
