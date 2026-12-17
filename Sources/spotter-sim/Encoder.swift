import Foundation
import SpotterCore

/// A pretend Web Presenter to point Spotter at. It streams nowhere.
func runEncoder() {
    var setup = FakeEncoder.Setup()
    setup.ignoresStart = args.contains("--ignores-start")
    let port = UInt16(option("--port") ?? "9977") ?? 9977
    let encoder = FakeEncoder(setup)
    encoder.onCommand = { print("Web Presenter: \($0)") }
    do { try encoder.start(port: port) } catch { print("Couldn't listen on TCP \(port): \(error)"); exit(1) }
    print("Pretend Web Presenter on TCP \(port)")
    after("--panel-ends", "someone ended the stream") { encoder.panel(live: false) }
    after("--stream-drops", "the internet went away") { encoder.internet(isUp: false) }
    after("--stream-back", "the internet is back") { encoder.internet(isUp: true) }
    after("--slow-internet", "the internet can't keep up") { encoder.internet(bufferPercent: 70) }
    RunLoop.main.run()
}
