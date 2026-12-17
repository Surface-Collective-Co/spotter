import Foundation
import SpotterCore

/// A pretend Blackmagic camera to point Spotter at.
func runBlackmagicCamera() {
    var setup = FakeBlackmagicCamera.Setup()
    setup.isCinema = args.contains("--cinema")
    setup.isOlder = args.contains("--older")
    setup.hasManualLens = args.contains("--manual-lens")
    setup.isOff = args.contains("--off")
    let port = UInt16(option("--port") ?? "8081") ?? 8081
    let camera = FakeBlackmagicCamera(setup)
    camera.onChange = { print("Camera: \($0)") }
    camera.start(port: port)
    print("Pretend Blackmagic camera on http://127.0.0.1:\(port)")
    RunLoop.main.run()
}
