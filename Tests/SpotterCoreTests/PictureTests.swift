import CoreImage
import CoreVideo
import XCTest
@testable import SpotterCore

/// Color, brightness, focus, looks and matching, against pretend cameras.
final class PictureTests: XCTestCase {
    private func visca(_ make: CameraMake = .marshall) throws -> (FakeViscaCamera, ViscaPTZ) {
        let cam = FakeViscaCamera(head: VirtualPTZ(wideFactor: 2), make: make)
        let port = try cam.start(port: 0)
        return (cam, ViscaPTZ(client: ViscaClient(host: "127.0.0.1", port: port, framing: make.framing), make: make))
    }

    private func canon() async throws -> (FakeCanonCamera, CanonPTZ) {
        let cam = FakeCanonCamera()
        let port = UInt16.random(in: 20_000...40_000)
        cam.start(port: port)
        try await Task.sleep(for: .milliseconds(150))
        return (cam, CanonPTZ(client: CanonClient(host: "127.0.0.1", port: port)))
    }

    // MARK: Messages

    func testMessagesMatchTheMakersDocuments() {
        XCTAssertEqual(ViscaPicture.ask(.red), [0x81, 0x09, 0x04, 0x43, 0xFF])
        XCTAssertEqual(ViscaPicture.set(mode: .whiteBalance, 5), [0x81, 0x01, 0x04, 0x35, 0x05, 0xFF])
        XCTAssertEqual(ViscaPicture.set(number: .red, 0x7A), [0x81, 0x01, 0x04, 0x43, 0x00, 0x00, 0x07, 0x0A, 0xFF])
        XCTAssertEqual(ViscaPicture.focusDrive(.farther(0)), [0x81, 0x01, 0x04, 0x08, 0x20, 0xFF])
        XCTAssertEqual(ViscaPicture.focusDrive(.nearer(1)), [0x81, 0x01, 0x04, 0x08, 0x37, 0xFF])
        XCTAssertEqual(ViscaPicture.focusDrive(.stop), [0x81, 0x01, 0x04, 0x08, 0x00, 0xFF])
        XCTAssertEqual(ViscaPicture.number([0, 0, 7, 0xA]), 0x7A)
    }

    func testScalesRunFromDarkToBright() {
        let iris = ViscaPicture.scale(.iris, .marshall), shutter = ViscaPicture.scale(.shutter, .marshall)
        XCTAssertEqual(iris.label(iris.values.last!), "F1.6")
        XCTAssertEqual(iris.label(0), "F18")
        XCTAssertEqual(shutter.label(0x0F), "1/60")
        XCTAssertEqual(shutter.values.count, 22)
        XCTAssertEqual(ViscaPicture.scale(.gain, .marshall).label(15), "+45 dB")
        XCTAssertEqual(ViscaPicture.scale(.brightness, .marshall).label(5), "0")
        XCTAssertEqual(ViscaPicture.scale(.brightness, .avipas2000).label(6), "+3")
        // A value off the scale lands on the nearest place (15 = closed on a Marshall).
        XCTAssertEqual(iris.value(at: iris.index(of: 15)), 14)
    }

    // MARK: Cameras

    func testMarshallAndAvipasPictureAndFocus() async throws {
        for make in [CameraMake.marshall, .avipas, .avipas2000] {
            let (cam, ptz) = try visca(make)
            defer { cam.stop() }
            let s = try await ptz.readPicture()
            XCTAssertEqual(s.settings.whiteBalance, .auto, "\(make)")
            XCTAssertEqual(s.settings.red, 64)
            XCTAssertFalse(s.canChange(.red), "automatic white balance ignores red")
            XCTAssertTrue(s.canChange(.brightness))
            XCTAssertFalse(s.canChange(.iris))

            try await ptz.change(.whiteBalance(.manual))
            try await ptz.change(.value(.red, 90))
            try await ptz.change(.exposure(.manual))
            try await ptz.change(.value(.iris, 7))
            let after = try await ptz.readPicture()
            XCTAssertEqual(after.settings.whiteBalance, .manual)
            XCTAssertEqual(after.settings.red, 90)
            XCTAssertEqual(after.settings.iris, 7)
            XCTAssertTrue(after.canChange(.red) && after.canChange(.iris) && !after.canChange(.brightness))

            try await ptz.setWhiteNow()
            XCTAssertEqual(cam.head.picture.current.whiteBalance, .setOnce)

            var auto = try await ptz.readFocus().isAuto
            XCTAssertTrue(auto)
            try await ptz.focus(.once)
            auto = try await ptz.readFocus().isAuto
            XCTAssertFalse(auto, "it stays put after focusing once")
            try await ptz.focus(.nearer(0.5))
            cam.head.advance(0.5)
            XCTAssertGreaterThan(cam.head.picture.blur, 0.1)
            try await ptz.focus(.stop)
            try await Task.sleep(for: .milliseconds(50))
            let blur = cam.head.picture.blur
            cam.head.advance(1)
            XCTAssertEqual(cam.head.picture.blur, blur)
            try await ptz.focus(.auto)
            // Bare VISCA can't tell one "done" from the next, so give the message a moment.
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(cam.head.picture.blur, 0)
        }
    }

    func testMarshallColorStrengthNeedsTheCustomPicture() async throws {
        let (cam, ptz) = try visca()
        defer { cam.stop() }
        var s = try await ptz.readPicture()
        XCTAssertTrue(s.canChange(.colorStrength))
        cam.customImageMode = false
        s = try await ptz.readPicture()
        XCTAssertFalse(s.canChange(.colorStrength))
        XCTAssertNotNil(s.options.blocked[.colorStrength])
    }

    func testARefusedChangeIsReported() async throws {
        let (cam, ptz) = try visca()
        defer { cam.stop() }
        do {
            try await ptz.change(.value(.red, 80))  // still on automatic
            XCTFail("the camera refuses this")
        } catch { XCTAssertNotNil((error as? ViscaClientError)?.errorDescription) }
    }

    func testACameraThatIsOffSaysSoQuickly() async throws {
        let ptz = ViscaPTZ(client: ViscaClient(host: "127.0.0.1", port: 9))
        let start = Date()
        do { _ = try await ptz.readPicture(); XCTFail("nothing is there") } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5, "steering waits behind these questions")
    }

    func testCanonPicture() async throws {
        let (cam, ptz) = try await canon()
        defer { cam.stop() }
        var s = try await ptz.readPicture()
        XCTAssertEqual(s.settings.whiteBalance, .auto)
        XCTAssertEqual(s.options.exposures, [.auto, .manual], "only what this model lists")
        XCTAssertEqual(s.options.scale(.iris)?.values.first, 1100, "small openings first")
        XCTAssertEqual(s.options.scale(.iris)?.label(280), "F2.8")
        XCTAssertEqual(s.options.scale(.shutter)?.label(60), "1/60")
        XCTAssertEqual(s.options.scale(.brightness)?.label(2), "+0.5")
        XCTAssertNil(s.options.scale(.colorStrength), "not reported, so not offered")

        // Out of full auto first, or the camera refuses; the brightness stays automatic.
        try await ptz.change(.whiteBalance(.manual))
        XCTAssertEqual(cam.pictureSetting("shooting"), "manual")
        XCTAssertEqual(cam.pictureSetting("exp"), "auto")
        try await ptz.change(.value(.red, 600))
        XCTAssertEqual(cam.pictureSetting("wb.value"), "600-480", "blue is kept")
        try await ptz.change(.exposure(.manual))
        try await ptz.change(.value(.iris, 400))
        XCTAssertEqual(cam.pictureSetting("me.diaphragm.mode"), "manual")
        try await ptz.change(.value(.shutter, 120))
        XCTAssertEqual(cam.pictureSetting("me.shutter.mode"), "speed")
        s = try await ptz.readPicture()
        XCTAssertEqual(s.settings.iris, 400)
        XCTAssertEqual(s.settings.red, 600)
        try await ptz.setWhiteNow()
        XCTAssertEqual(cam.pictureSetting("wb"), "wb_a")
        try await ptz.focus(.once)
        let focus = try await ptz.readFocus()
        XCTAssertFalse(focus.isAuto)
        XCTAssertEqual(cam.received.last, ["c.1.focus.action": "one_shot"])
    }

    // MARK: Looks

    func testALookComesBack() async throws {
        let (cam, ptz) = try visca()
        defer { cam.stop() }
        var wanted = PictureSettings(whiteBalance: .manual, exposure: .manual, backlight: false)
        wanted.red = 80; wanted.blue = 50; wanted.iris = 9; wanted.shutter = 14; wanted.gain = 3; wanted.colorStrength = 10; wanted.brightness = 5
        let missed = try await ptz.use(wanted)
        XCTAssertEqual(missed, [])
        let now = cam.head.picture.current
        XCTAssertEqual([now.red, now.blue, now.iris, now.shutter, now.gain, now.colorStrength], [80, 50, 9, 14, 3, 10])
        // Back to automatic: numbers the camera decides itself aren't sent.
        let before = cam.head.picture.received.count
        _ = try await ptz.use(PictureSettings(whiteBalance: .auto, exposure: .auto))
        XCTAssertEqual(Array(cam.head.picture.received[before...]), [.whiteBalance(.auto), .exposure(.auto)])
    }

    func testLooksAreReadForgivingly() throws {
        let json = #"{"name":"Sunday","picture":{"whiteBalance":"candlelight","red":70}}"#
        let look = try JSONDecoder().decode(SavedLook.self, from: Data(json.utf8))
        XCTAssertEqual(look.name, "Sunday")
        XCTAssertNil(look.picture.whiteBalance)
        XCTAssertEqual(look.picture.red, 70)
        // Settings from before looks existed.
        let cam = try JSONDecoder().decode(CameraConfig.self, from: Data(#"{"name":"Old"}"#.utf8))
        XCTAssertEqual(cam.looks, [])
        var c = CameraConfig(name: "New")
        c.looks = [look]
        XCTAssertEqual(try JSONDecoder().decode(CameraConfig.self, from: JSONEncoder().encode(c)).looks, [look])
    }

    // MARK: Measuring

    private static let scene: CIImage = {
        // A stage: dark backdrop, a person-colored block, a gray floor and something colorful.
        func block(_ r: Double, _ g: Double, _ b: Double, _ rect: CGRect) -> CIImage {
            CIImage(color: CIColor(red: r, green: g, blue: b)).cropped(to: rect)
        }
        return block(0.55, 0.40, 0.32, CGRect(x: 120, y: 40, width: 80, height: 110))
            .composited(over: block(0.2, 0.3, 0.5, CGRect(x: 220, y: 60, width: 60, height: 60)))
            .composited(over: block(0.45, 0.45, 0.45, CGRect(x: 0, y: 0, width: 320, height: 60)))
            .composited(over: block(0.25, 0.24, 0.26, CGRect(x: 0, y: 0, width: 320, height: 180)))
    }()

    private static func read(_ p: PretendPicture, _ meter: PictureMeter) -> PictureReading? {
        PictureReading(rgba: meter.pixels(p.shown(scene), area: CGRect(x: 0, y: 0, width: 1, height: 1), width: 128, height: 72))
    }

    func testDifferencesInWords() {
        let base = PictureReading(brightness: 0.4, red: 0.2, blue: -0.2, strength: 0.3)
        XCTAssertNil(PictureDifference(base, from: base).words)
        XCTAssertTrue(PictureDifference(base, from: base).isClose)
        let warm = PictureDifference(PictureReading(brightness: 0.4, red: 0.35, blue: -0.35, strength: 0.3), from: base)
        XCTAssertEqual(warm.words, "warmer")
        XCTAssertFalse(warm.isClose)
        let dark = PictureDifference(PictureReading(brightness: 0.35, red: 0.2, blue: -0.2, strength: 0.3), from: base)
        XCTAssertEqual(dark.words, "a little darker")
        let green = PictureDifference(PictureReading(brightness: 0.4, red: 0.1, blue: -0.3, strength: 0.3), from: base)
        XCTAssertEqual(green.words, "a little greener")
        XCTAssertNil(PictureReading(rgba: [UInt8](repeating: 0, count: 400)), "a black picture says nothing")
    }

    func testHelpersMarkWhatTheyShould() {
        var px = [UInt8](repeating: 60, count: 40 * 20 * 4)
        for y in 0..<20 { for x in 20..<40 { for c in 0..<3 { px[(y * 40 + x) * 4 + c] = 255 } } }
        let edges = PictureMeter.helperPixels(px, width: 40, height: 20, tooBright: false, sharpEdges: true)
        XCTAssertEqual(edges[(10 * 40 + 20) * 4 + 3], 255)
        XCTAssertEqual(edges[(10 * 40 + 5) * 4 + 3], 0)
        let bright = PictureMeter.helperPixels(px, width: 40, height: 20, tooBright: true, sharpEdges: false)
        XCTAssertTrue((20..<40).contains { bright[(10 * 40 + $0) * 4 + 3] == 255 })
        XCTAssertFalse((0..<20).contains { bright[(10 * 40 + $0) * 4 + 3] == 255 })
    }

    func testComparesPeopleWhenBothCamerasSeeOne() {
        func track(_ id: Int, _ box: CGRect) -> Track { Track(id: id, box: box, velocity: .zero, firstSeen: 0, lastSeen: 0, hits: 5) }
        let small = track(1, CGRect(x: 0.125, y: 0.125, width: 0.125, height: 0.25)), big = track(2, CGRect(x: 0.5, y: 0.25, width: 0.25, height: 0.5))
        XCTAssertEqual(MatchArea.pick(this: [small, big], thisTarget: nil, other: [small], otherTarget: nil),
                       MatchArea(this: big.box, other: small.box, onPeople: true))
        XCTAssertEqual(MatchArea.pick(this: [small, big], thisTarget: 1, other: [small], otherTarget: nil).this, small.box)
        XCTAssertFalse(MatchArea.pick(this: [big], thisTarget: nil, other: [], otherTarget: nil).onPeople)
    }

    // MARK: Matching

    private func match(_ this: PretendPicture, to other: PretendPicture,
                       shouldStop: @escaping @Sendable () async -> PictureMatcher.Stop? = { nil }) async -> PictureMatcher.Result {
        let meter = PictureMeter()
        return await PictureMatcher(camera: this, settle: 0, look: {
            guard let a = Self.read(this, meter), let b = Self.read(other, meter) else { return nil }
            return (a, b)
        }, shouldStop: shouldStop).run()
    }

    func testMatchesACameraThatIsTooWarmAndDark() async {
        let this = PretendPicture(), other = PretendPicture()
        this.set(.whiteBalance(.manual)); this.set(.value(.red, 100)); this.set(.value(.blue, 40))
        this.set(.exposure(.manual)); this.set(.value(.iris, 8))
        let r = await match(this, to: other)
        XCTAssertEqual(r.outcome, .matched, "\(String(describing: r.end))")
        XCTAssertEqual(Double(this.current.red!), 64, accuracy: 6)
        XCTAssertEqual(Double(this.current.blue!), 64, accuracy: 6)
        XCTAssertEqual(this.current.shutter, 15, "the shutter is left alone")
        XCTAssertEqual(r.before?.red, 100, "kept for undo")
    }

    func testMatchesFromAutomaticInOddLight() async {
        let this = PretendPicture(), other = PretendPicture()
        this.setLight(red: 1.8, blue: 0.5)
        this.set(.value(.brightness, 1))
        let r = await match(this, to: other)
        XCTAssertEqual(r.outcome, .matched, "\(String(describing: r.end))")
        XCTAssertEqual(this.current.whiteBalance, .manual, "automatic color would undo the match")
        XCTAssertEqual(this.current.exposure, .auto)
    }

    func testAlreadyMatchingCamerasAreLeftAlone() async {
        let this = PretendPicture()
        let r = await match(this, to: PretendPicture())
        XCTAssertEqual(r.outcome, .matched)
        XCTAssertEqual(this.received, [])
    }

    func testPutsTheCameraBackWhenNothingHelps() async {
        // The other camera shows something no setting can reach.
        let this = PretendPicture()
        let before = this.current
        let meter = PictureMeter()
        let r = await PictureMatcher(camera: this, settle: 0, look: {
            guard let a = Self.read(this, meter) else { return nil }
            // Its own picture keeps changing too, always just as far away.
            return (a, PictureReading(brightness: a.brightness * 2, red: a.red + 1, blue: a.blue - 1, strength: a.strength))
        }).run()
        XCTAssertEqual(r.outcome, .noBetter)
        XCTAssertEqual(this.current, before)
    }

    func testStopsWithoutAnotherChangeWhenTheCameraGoesLive() async {
        let this = PretendPicture(), other = PretendPicture()
        this.set(.whiteBalance(.manual)); this.set(.value(.red, 110))
        let already = this.received.count
        let r = await match(this, to: other) { this.received.count > already ? .leave("It went live.") : nil }
        XCTAssertEqual(r.outcome, .stopped("It went live.", putBack: false))
        XCTAssertEqual(this.received.count, already + 1)
    }

    func testStoppingPutsTheCameraBack() async {
        let this = PretendPicture(), other = PretendPicture()
        this.setLight(red: 1.8, blue: 0.5)
        let before = this.current
        let r = await match(this, to: other) { this.received.count > 2 ? .putBack("Stopped.") : nil }
        XCTAssertEqual(r.outcome, .stopped("Stopped.", putBack: true))
        XCTAssertEqual(this.current, before)
    }

    func testPressingStopStillPutsARealCameraBack() async throws {
        let (cam, ptz) = try visca()
        defer { cam.stop() }
        let before = cam.head.picture.current
        let n = Locked(0)
        let task = Task {
            await PictureMatcher(camera: ptz, settle: 0.05, look: {
                let d = Double(n.next())
                return (PictureReading(brightness: 0.2 + d / 100, red: 0.5, blue: -0.5, strength: 0.3),
                        PictureReading(brightness: 0.5, red: 0, blue: 0, strength: 0.3))
            }).run()
        }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertNotEqual(cam.head.picture.current, before)
        task.cancel()
        let r = await task.value
        XCTAssertEqual(r.outcome, .stopped("Stopped.", putBack: true))
        XCTAssertEqual(cam.head.picture.current, before)
    }

    private final class Locked: @unchecked Sendable {
        private let lock = NSLock()
        private var n: Int
        init(_ n: Int) { self.n = n }
        func next() -> Int { lock.withLock { n += 1; return n } }
    }

    // MARK: Shot pictures

    func testShotPicturesAreKeptAndCleared() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ShotPictures(settingsURL: dir.appendingPathComponent("settings.json"))
        let frame = try XCTUnwrap(FrameCropper(width: 320, height: 180).crop(Self.scene, to: CGRect(x: 0, y: 0, width: 1, height: 1)))
        let a = UUID(), b = UUID()
        XCTAssertTrue(store.save(frame, for: a) && store.save(frame, for: b))
        XCTAssertNotNil(store.data(a))
        store.remove(a)
        XCTAssertFalse(store.has(a))
        XCTAssertTrue(store.has(b))
    }
}
