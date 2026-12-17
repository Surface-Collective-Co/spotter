import XCTest
@testable import SpotterCore

/// Blackmagic cameras, against the pretend one.
final class BlackmagicCameraTests: XCTestCase {
    private func setUp(_ setup: FakeBlackmagicCamera.Setup = .init()) async throws -> (FakeBlackmagicCamera, BlackmagicCamera, UInt16) {
        let fake = FakeBlackmagicCamera(setup)
        let port = UInt16.random(in: 20_000...40_000)
        fake.start(port: port)
        addTeardownBlock { fake.stop() }
        try await Task.sleep(for: .milliseconds(200))
        return (fake, BlackmagicCamera(client: BlackmagicClient(host: "127.0.0.1", port: port)), port)
    }

    private func wait(_ what: String, until done: () -> Bool) async {
        for _ in 0..<100 where !done() { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(done(), what)
    }

    func testReadsHowItsSet() async throws {
        let (_, camera, _) = try await setUp()
        let p = try await camera.readPicture()
        XCTAssertEqual(p.settings.warmth, 5600)
        XCTAssertEqual(p.settings.tint, 10)
        XCTAssertEqual(p.settings.red, 100)
        XCTAssertEqual(p.settings.colorStrength, 100)
        XCTAssertEqual(p.settings.iris, 400)
        XCTAssertEqual(p.settings.shutter, 60)
        XCTAssertEqual(p.settings.gain, 0)
        XCTAssertEqual(p.settings.exposure, .manual)
        XCTAssertEqual(p.options.scale(.iris)?.label(400), "f/4.0")
        XCTAssertEqual(p.options.scale(.shutter)?.label(60), "1/60")
        XCTAssertEqual(p.options.scale(.gain)?.label(6), "+6 dB")
        XCTAssertEqual(p.options.scale(.warmth)?.label(5600), "5600 K")
        for v in [PictureValue.warmth, .tint, .red, .blue, .colorStrength, .iris, .shutter, .gain] { XCTAssertTrue(p.canChange(v), v.title) }
        XCTAssertNil(p.options.scale(.brightness))
        XCTAssertFalse(p.options.canFocusByItself)
    }

    func testChangesColorAndBrightness() async throws {
        let (fake, camera, _) = try await setUp()
        _ = try await camera.readPicture()
        try await camera.change(.value(.warmth, 4500))
        try await camera.change(.value(.tint, -5))
        try await camera.change(.value(.red, 120))
        try await camera.change(.value(.colorStrength, 110))
        try await camera.change(.value(.iris, 800))
        try await camera.change(.value(.shutter, 100))
        try await camera.change(.value(.gain, 12))
        XCTAssertEqual(fake.number("/video/whiteBalance", "whiteBalance"), 4500)
        XCTAssertEqual(fake.number("/video/whiteBalanceTint", "whiteBalanceTint"), -5)
        XCTAssertEqual(fake.number("/colorCorrection/gain", "red"), 1.2)
        XCTAssertEqual(fake.number("/colorCorrection/gain", "green"), 1, "the others stay")
        XCTAssertEqual(fake.number("/colorCorrection/gain", "blue"), 1, "the others stay")
        XCTAssertEqual(fake.number("/colorCorrection/color", "saturation"), 1.1)
        XCTAssertEqual(fake.number("/video/shutter", "shutterSpeed"), 100)
        XCTAssertEqual(fake.number("/video/gain", "gain"), 12)
        let after = try await camera.readPicture().settings
        XCTAssertEqual(after.iris, 800, "a lens that lands a hair off still reads as the mark asked for")
    }

    func testACinemaCameraUsesISOAndShutterAngle() async throws {
        var setup = FakeBlackmagicCamera.Setup(); setup.isCinema = true
        let (fake, camera, _) = try await setUp(setup)
        let p = try await camera.readPicture()
        XCTAssertEqual(p.options.scale(.gain)?.label(800), "ISO 800")
        XCTAssertEqual(p.settings.shutter, 18_000)
        XCTAssertEqual(p.options.scale(.shutter)?.label(17_280), "172.8°")
        try await camera.change(.value(.gain, 1600))
        try await camera.change(.value(.shutter, 9000))
        XCTAssertEqual(fake.number("/video/iso", "iso"), 1600)
        XCTAssertEqual(fake.number("/video/shutter", "shutterAngle"), 9000)
    }

    func testOlderSoftwareAndLensesWithoutMotors() async throws {
        var setup = FakeBlackmagicCamera.Setup(); setup.isOlder = true
        let (_, older, _) = try await setUp(setup)
        let p = try await older.readPicture()
        for v in [PictureValue.warmth, .tint, .iris, .shutter, .gain] { XCTAssertTrue(p.canChange(v), v.title) }
        setup = .init(); setup.hasManualLens = true
        let (_, manual, _) = try await setUp(setup)
        let q = try await manual.readPicture()
        XCTAssertFalse(q.canChange(.iris))
        XCTAssertFalse(q.options.canFocusOnce)
        XCTAssertTrue(q.canChange(.gain))
    }

    func testAutomaticBrightnessLeavesTheRestToThePerson() async throws {
        let (fake, camera, _) = try await setUp()
        try await camera.change(.exposure(.irisFirst))
        XCTAssertEqual(fake.word("/video/autoExposure", "type"), "Shutter")
        var p = try await camera.readPicture()
        XCTAssertEqual(p.settings.exposure, .irisFirst)
        XCTAssertTrue(p.canChange(.iris)); XCTAssertFalse(p.canChange(.shutter))
        try await camera.change(.exposure(.shutterFirst))
        p = try await camera.readPicture()
        XCTAssertTrue(p.canChange(.shutter)); XCTAssertFalse(p.canChange(.iris))
        try await camera.change(.exposure(.manual))
        XCTAssertEqual(fake.word("/video/autoExposure", "mode"), "Off")
    }

    func testALookComesBack() async throws {
        let (_, camera, _) = try await setUp()
        let was = try await camera.readPicture().settings
        try await camera.change(.value(.warmth, 3200))
        try await camera.change(.value(.iris, 1100))
        try await camera.change(.value(.blue, 80))
        try await camera.change(.exposure(.auto))
        let saved = try JSONDecoder().decode(PictureSettings.self, from: JSONEncoder().encode(was))
        XCTAssertEqual(saved, was)
        try await camera.putBack(saved)
        let now = try await camera.readPicture().settings
        XCTAssertEqual(now, was)
    }

    func testFocusAndWhite() async throws {
        let (fake, camera, _) = try await setUp()
        try await camera.focus(.once)
        XCTAssertEqual(fake.number("/lens/focus", "normalised"), 0.62)
        try await camera.focus(.farther(1))
        await wait("walks farther") { fake.number("/lens/focus", "normalised")! > 0.68 }
        try await camera.focus(.stop)
        let at = fake.number("/lens/focus", "normalised")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(fake.number("/lens/focus", "normalised"), at, "stays where it was let go")
        do { try await camera.focus(.auto); XCTFail("it can't") } catch {}
        try await camera.setWhiteNow()
        let k = try await camera.readPicture().settings.warmth
        XCTAssertEqual(k, 4350)
    }

    func testZoomsWhileHeldAndStops() async throws {
        let (fake, camera, _) = try await setUp()
        await camera.drive(pan: 1, tilt: 1)
        XCTAssertEqual(fake.received, [], "there's nothing to turn")
        // Letting go and pressing again at once must not lose the second press.
        for _ in 0..<5 {
            await camera.zoom(speed: 1)
            try await Task.sleep(for: .milliseconds(90))
            await camera.zoom(speed: 0)
        }
        await camera.zoom(speed: 1)
        await wait("zooms in") { fake.number("/lens/zoom", "normalised")! > 0.4 }
        await camera.zoom(speed: 0)
        try await Task.sleep(for: .milliseconds(300))
        let at = fake.number("/lens/zoom", "normalised")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(fake.number("/lens/zoom", "normalised"), at)
        await camera.move(to: PTZPosition(pan: 0, tilt: 0, zoom: Visca.zoomMax / 2), speed: 1)
        let p = try await camera.readPosition()
        XCTAssertEqual(Double(p.zoom), Double(Visca.zoomMax) / 2, accuracy: 2)
    }

    /// Letting go used to cut off the last request, which then read as "the camera didn't answer".
    func testLettingGoOfFocusIsNoProblem() async throws {
        var setup = FakeBlackmagicCamera.Setup(); setup.answersAfter = 40
        let (fake, camera, _) = try await setUp(setup)
        for i in 0..<12 {
            try await camera.focus(i % 2 == 0 ? .farther(0.5) : .nearer(0.5))
            try await Task.sleep(for: .milliseconds(90 + i * 13))
            try await camera.focus(.stop)
            let sent = fake.received.count
            XCTAssertNil(camera.lastError)
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(fake.received.count, sent, "nothing follows letting go")
        }
    }

    /// A release can go to the camera's next connection, when its address or input was just changed.
    func testNothingKeepsFocusingAfterItsReplaced() async throws {
        let (fake, camera, _) = try await setUp()
        try await camera.focus(.nearer(0.1))
        await wait("starts") { !fake.received.isEmpty }
        await camera.stopAll()
        let sent = fake.received.count
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(fake.received.count, sent)
        // And one that's never let go of ends when it gets there.
        try await camera.focus(.farther(1))
        await wait("gets there") { fake.number("/lens/focus", "normalised") == 1 }
        try await Task.sleep(for: .milliseconds(200))
        let after = fake.received.count
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(fake.received.count, after)
    }

    func testWaitsForTheLensAndAllowsItsOwnSteps() async throws {
        var setup = FakeBlackmagicCamera.Setup(); setup.irisTakes = 300; setup.irisSteps = [2.8, 4, 4.8, 5.6, 8]
        let (fake, camera, _) = try await setUp(setup)
        var look = try await camera.readPicture().settings
        look.iris = 500
        let missed = try await camera.use(look)
        XCTAssertEqual(missed, [], "f/4.8 is as near as this lens gets")
        let reads = try await camera.readPicture().settings.iris
        XCTAssertEqual(reads, 500, "or the next press of + asks for the same one again")
        try await camera.change(.value(.iris, 560))
        XCTAssertEqual(fake.number("/lens/iris", "apertureStop"), 5.6)
        // Turned by hand since.
        try await camera.client.put("/lens/iris", ["apertureStop": 8])
        try await Task.sleep(for: .milliseconds(400))
        let turned = try await camera.readPicture().settings.iris
        XCTAssertEqual(turned, 800)
    }

    func testLooksAndShotsFromAnotherMakeArentUsed() async throws {
        let (_, camera, _) = try await setUp()
        let own = try await camera.readPicture().settings
        XCTAssertTrue(own.fits(.blackmagic)); XCTAssertFalse(own.fits(.marshall))
        var marshall = PictureSettings(whiteBalance: .manual, exposure: .manual)
        marshall.red = 64; marshall.iris = 12
        XCTAssertTrue(marshall.fits(.marshall)); XCTAssertFalse(marshall.fits(.blackmagic))
        var c = CameraConfig(name: "Side", host: "10.0.0.9")
        c.shots = [SavedShot(name: "Pulpit", position: PTZPosition(pan: 0, tilt: 0, zoom: 12_000))]
        XCTAssertEqual(c.usableShots.count, 1)
        c.use(.blackmagic)
        XCTAssertEqual(c.usableShots, [])
        c.use(.marshall)
        XCTAssertEqual(c.usableShots.count, 1, "they come back if the make was a mistake")
    }

    func testSaysWhatsWrong() async throws {
        var setup = FakeBlackmagicCamera.Setup(); setup.isOff = true
        let (_, off, port) = try await setUp(setup)
        do { _ = try await off.readPosition(); XCTFail("it's off") } catch { XCTAssertEqual(error as? BlackmagicError, .webManagerOff) }
        XCTAssertNotNil(off.lastError)
        let isCamera = await BlackmagicClient.isCamera(host: "127.0.0.1", port: port)
        XCTAssertFalse(isCamera)
        let gone = BlackmagicCamera(client: BlackmagicClient(host: "127.0.0.1", port: 1))
        do { _ = try await gone.readPosition(); XCTFail("nothing there") } catch { XCTAssertEqual(error as? BlackmagicError, .noAnswer) }
    }

    func testFoundOnTheNetwork() async throws {
        let (_, _, port) = try await setUp()
        let isCamera = await BlackmagicClient.isCamera(host: "127.0.0.1", port: port)
        XCTAssertTrue(isCamera)
        struct Closed: PortProber {
            func answers(host: String, port: UInt16, timeoutMs: Int) async -> Bool { false }
        }
        struct One: BlackmagicCameraProber {
            func isBlackmagicCamera(host: String, timeoutMs: Int) async -> Bool { host == "10.0.0.9" }
        }
        let found = await DeviceScanner(prober: Closed(), blackmagicCamera: One()).scan(hosts: ["10.0.0.8", "10.0.0.9"], timeoutMs: 50)
        XCTAssertEqual(found.map(\.host), ["10.0.0.9"])
        XCTAssertEqual(found.first?.make, .blackmagic)
        XCTAssertEqual(found.first?.kind, .camera)
    }

    /// Nothing may ever tell Spotter to steer one, whatever job it was given before its make was chosen.
    func testItNeverGetsAJobThatTurnsIt() {
        var c = CameraConfig(name: "Side", host: "10.0.0.9")
        var s = SpotterSettings(cameras: [c])
        s.setJob(.follow(ShotSize.allCases[0]), mode: .preaching, camera: c.id)
        XCTAssertNotEqual(s.job(for: .preaching, camera: c), CameraJob.stayPut)
        c.use(.blackmagic)
        s.cameras = [c]
        for mode in ServiceMode.allCases { XCTAssertEqual(s.job(for: mode, camera: c), CameraJob.stayPut) }
        XCTAssertEqual(c.viscaPort, 80)
        XCTAssertFalse(c.expectsVideo)
        c.streamURL = "rtsp://10.0.0.20/live"
        XCTAssertTrue(c.expectsVideo)
    }
}
