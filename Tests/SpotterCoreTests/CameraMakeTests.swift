import XCTest
@testable import SpotterCore

/// AViPAS and Canon cameras, against pretend ones on this Mac's own loopback network.
final class CameraMakeTests: XCTestCase {
    private func waitUntil(_ what: String, _ check: () -> Bool) async throws {
        for _ in 0..<200 where !check() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(check(), what)
    }

    // MARK: Settings

    func testOldAndUnknownSettingsStayMarshall() throws {
        let old = try JSONDecoder().decode(CameraConfig.self, from: Data(#"{"name":"Center","host":"10.0.0.2"}"#.utf8))
        XCTAssertEqual(old.make, .marshall)
        XCTAssertEqual(old.viscaPort, 52381)
        let odd = try JSONDecoder().decode(CameraConfig.self, from: Data(#"{"name":"Center","make":"somethingNew"}"#.utf8))
        XCTAssertEqual(odd.make, .marshall)
        var canon = CameraConfig(name: "Left", host: "10.0.0.3")
        canon.use(.canon)
        XCTAssertEqual(try JSONDecoder().decode(CameraConfig.self, from: JSONEncoder().encode(canon)), canon)
    }

    func testChoosingAMakeSetsHowItIsReached() {
        var c = CameraConfig(name: "Left", host: "10.0.0.3", streamURL: "rtsp://10.0.0.3:8557/h264")
        c.use(.avipas)
        XCTAssertEqual(c.viscaPort, 1259)
        XCTAssertEqual(c.framing, .raw)
        XCTAssertEqual(c.streamURL, "")
        c.use(.avipas2000)
        XCTAssertEqual(c.viscaPort, 52381)
        XCTAssertEqual(c.framing, .sonyHeader)
        c.use(.canon)
        XCTAssertEqual(c.viscaPort, 80)
        XCTAssertTrue(c.makePTZ(password: "") is CanonPTZ)
    }

    func testVideoAddressTellsAFreshCamerasMake() {
        var c = CameraConfig(name: "Left", host: "10.0.0.3")
        c.learnMake(fromStream: "rtsp://10.0.0.3:554/stream/main")
        XCTAssertEqual(c.make, .avipas2000)
        XCTAssertEqual(c.streamURL, "rtsp://10.0.0.3:554/stream/main")
        // A camera someone has saved shots on is left as it is: its positions are in its old units.
        var used = CameraConfig(name: "Right", host: "10.0.0.4")
        used.shots = [SavedShot(name: "Pulpit", position: PTZPosition(pan: 0, tilt: 0, zoom: 0))]
        used.learnMake(fromStream: "rtsp://10.0.0.4:554/stream/main")
        XCTAssertEqual(used.make, .marshall)
    }

    func testVideoAddressesPerMake() {
        XCTAssertEqual(StreamFinder.candidates(host: "h", make: .canon).first, "rtsp://h:554/rtpstream/config1")
        XCTAssertEqual(StreamFinder.candidates(host: "h", make: .avipas).first, "rtsp://h:554/live/av0")
        let any = StreamFinder.candidates(host: "h")
        XCTAssertEqual(any.first, "rtsp://h:8557/h264")
        XCTAssertTrue(any.contains("rtsp://h:554/stream/main"))
    }

    // MARK: Telling makes apart

    func testDetection() async {
        func make(_ answers: [CameraMake: CameraDetector.Answer]) async -> CameraMake? {
            await CameraDetector { _, m in answers[m] ?? .no }.make(of: "h")
        }
        let canon = await make([.canon: .yes, .marshall: .yes]); XCTAssertEqual(canon, .canon)
        let locked = await make([.canon: .wantsLogin]); XCTAssertEqual(locked, .canon)
        // A Marshall whose web page wants a login is still a Marshall.
        let marshall = await make([.canon: .wantsLogin, .marshall: .yes, .avipas: .yes]); XCTAssertEqual(marshall, .marshall)
        let avipas = await make([.canon: .wantsLogin, .avipas: .yes]); XCTAssertEqual(avipas, .avipas)
        let nobody = await make([:]); XCTAssertNil(nobody)
    }

    // MARK: AViPAS

    func testAvipasPositionsAreInItsOwnUnits() async throws {
        for make in [CameraMake.avipas, .avipas2000] {
            let cam = FakeViscaCamera(head: VirtualPTZ(wideFactor: 2), make: make)
            let port = try cam.start(port: 0)
            defer { cam.stop() }
            let ptz = ViscaPTZ(client: ViscaClient(host: "127.0.0.1", port: port, framing: make.framing), make: make)
            let target = PTZPosition(pan: 1600, tilt: 800, zoom: 4000)   // 10° right, 5° up
            await ptz.move(to: target, speed: 1)
            let sent = try XCTUnwrap(cam.received.first { $0.count == 15 })
            XCTAssertEqual(Visca.fromNibbles(sent[6..<10]), 144, "\(make)")
            XCTAssertEqual(Visca.fromNibbles(sent[10..<14]), 72, "\(make)")
            // On a slow machine the zoom command can land a moment after the move returns.
            var p = PTZPosition(pan: 0, tilt: 0, zoom: 0)
            let end = Date().addingTimeInterval(5)
            repeat {
                for _ in 0..<100 { cam.head.advance(0.1) }
                if let now = try? await ptz.readPosition() { p = now }
            } while !p.isNear(target) && Date() < end
            XCTAssertTrue(p.isNear(target), "\(make) \(p)")
        }
    }

    func testBareRepliesArentMixedUp() async throws {
        // "Done" from an earlier move arrives while the position is being asked for.
        let cam = FakeViscaCamera(head: VirtualPTZ(wideFactor: 2), make: .avipas)
        cam.completionDelay = 0.02
        let port = try cam.start(port: 0)
        defer { cam.stop() }
        let client = ViscaClient(host: "127.0.0.1", port: port, framing: .raw)
        for i in 0..<30 {
            _ = try await client.send(Visca.zoomDirect(i * 10))
            for _ in 0..<5 { _ = try await client.position() }
        }
        XCTAssertFalse(Visca.answers(.inquiryData([1, 2, 3, 4]), to: Visca.panTiltPositionInquiry()))
        XCTAssertFalse(Visca.answers(.completion(socket: 1), to: Visca.zoomPositionInquiry()))
        XCTAssertFalse(Visca.answers(.inquiryData([1, 2, 3, 4]), to: Visca.zoomDirect(0)))
        XCTAssertEqual(Visca.split([0x90, 0x41, 0xFF, 0x90, 0x51, 0xFF]).count, 2)
    }

    func testAvipas2000TurnsAtTheSpeedFollowingWasTunedOn() {
        for v in [0.1, 0.3, 0.5, 0.7, 1.0] {
            let wanted = CameraProfile.steeringSpeed(.pan, v, maxStep: 24)
            let step = Int(ViscaPTZ.step(.pan, v, max: 24, make: .avipas2000))
            let got = CameraProfile.avipas2000Steps.pan[step - 1]
            XCTAssertEqual(log(got / wanted), 0, accuracy: 0.3, "speed \(v): step \(step)")
            XCTAssertEqual(ViscaPTZ.step(.pan, v, max: 24, make: .marshall), viscaSpeed(v, max: 24))
        }
        XCTAssertEqual(CameraProfile.steeringSpeed(.pan, 0, maxStep: 24), 206, accuracy: 1)
        var last = 0.0
        for i in 0...50 {
            let s = CameraProfile.steeringSpeed(.tilt, Double(i) / 50, maxStep: 20)
            XCTAssertGreaterThanOrEqual(s, last)
            last = s
        }
    }

    // MARK: Canon

    private func canon(login: (String, String)? = nil, user: String? = nil, password: String = "")
        async throws -> (FakeCanonCamera, CanonPTZ) {
        let cam = FakeCanonCamera(login: login.map { (user: $0.0, password: $0.1) })
        let port = UInt16.random(in: 20_000...40_000)
        cam.start(port: port)
        try await Task.sleep(for: .milliseconds(150))
        return (cam, CanonPTZ(client: CanonClient(host: "127.0.0.1", port: port, user: user, password: password)))
    }

    func testCanonAnswerIsRead() throws {
        let s = try XCTUnwrap(CanonStatus("c.1.pan:=-250\r\nc.1.tilt==100\r\nc.1.zoom:=3000\r\nc.1.zoom.min:=30\r\nc.1.zoom.max:=7300\r\nc.1.zoom.d:=570\r\nc.1.pan.speed.min:=20"))
        XCTAssertEqual(s.position.pan, -400)
        XCTAssertEqual(s.position.tilt, 160)
        XCTAssertEqual(s.tightest, 570)
        XCTAssertEqual(s.panSpeeds, 20...10000)
        XCTAssertNil(CanonStatus("<html>Welcome</html>"))
    }

    func testCanonZoomGoesThereAndBack() {
        let s = CanonStatus.usual
        XCTAssertEqual(s.spotterZoom(s.widest), 0)
        for angle in stride(from: s.tightest, through: s.widest, by: 250) {
            XCTAssertEqual(Double(s.cameraZoom(s.spotterZoom(angle))), Double(angle), accuracy: 2)
        }
        XCTAssertEqual(s.cameraZoom(Visca.zoomMax), s.tightest, "never past the lens into digital zoom")
    }

    func testCanonDrivesAtTheSpeedAsked() async throws {
        let (cam, ptz) = try await canon()
        defer { cam.stop() }
        await ptz.drive(pan: 0.5, tilt: -0.5)
        XCTAssertNil(ptz.lastError)
        cam.advance(1)
        let p = cam.position
        XCTAssertEqual(Double(p.pan), CameraProfile.steeringSpeed(.pan, 0.5, maxStep: 24), accuracy: 3)
        XCTAssertEqual(Double(p.tilt), -CameraProfile.steeringSpeed(.tilt, 0.5, maxStep: 20), accuracy: 3)
        let first = try XCTUnwrap(cam.received.first)
        XCTAssertEqual(first["c.1.pan.speed.mode.dir"], "manual")
        // The same wish isn't sent twice.
        let count = cam.received.count
        for _ in 0..<5 { await ptz.drive(pan: 0.5, tilt: -0.5) }
        XCTAssertEqual(cam.received.count, count)
        await ptz.zoom(speed: 1)
        XCTAssertEqual(cam.received.last, ["c.1.zoom": "tele", "c.1.zoom.speed.dir": "15"])
        await ptz.stopAll()
        XCTAssertFalse(cam.isMoving)
        // Moves: exactly the speed the profile promises.
        let before = cam.position.pan
        await ptz.driveLevels(pan: 4, tilt: 0, zoom: -1)
        cam.advance(1)
        XCTAssertEqual(Double(cam.position.pan - before), ptz.profile.speed(.pan, level: 4), accuracy: 3)
        XCTAssertEqual(cam.received.last?["c.1.zoom.speed.dir"], "0")
        XCTAssertEqual(cam.received.last?["c.1.zoom"], "wide")
        await ptz.stopAll()
    }

    func testCanonGoesToASavedPlaceAndHoldingStillDoesntCutItShort() async throws {
        let (cam, ptz) = try await canon()
        defer { cam.stop() }
        let target = PTZPosition(pan: -3000, tilt: 500, zoom: 8000)
        await ptz.move(to: target, speed: 1)
        await ptz.drive(pan: 0, tilt: 0)
        await ptz.zoom(speed: 0)
        for _ in 0..<100 { cam.advance(0.1) }
        let there = try await ptz.readPosition()
        XCTAssertTrue(there.isNear(target), "\(there)")
        // Out of reach: goes as far as the camera can instead of being refused.
        await ptz.move(to: PTZPosition(pan: 99_999, tilt: -99_999, zoom: 99_999), speed: 1)
        XCTAssertNil(ptz.lastError)
        XCTAssertEqual(cam.received.last?["c.1.pan"], "17000")
        XCTAssertEqual(cam.received.last?["c.1.zoom"], "570")
    }

    func testCanonOnlyTheNewestWishIsSent() async throws {
        let (cam, ptz) = try await canon()
        defer { cam.stop() }
        await withTaskGroup(of: Void.self) { g in
            for i in 1...40 { g.addTask { await ptz.drive(pan: Double(i) / 40, tilt: 0) } }
        }
        await ptz.drive(pan: 0, tilt: 0)
        try await waitUntil("stopped") { !cam.isMoving }
        XCTAssertLessThan(cam.received.count, 20)
    }

    func testCanonLogin() async throws {
        let (cam, ptz) = try await canon(login: ("spotter", "s3cret"), user: "spotter", password: "s3cret")
        defer { cam.stop() }
        _ = try await ptz.readPosition()
        cam.expireLogin()
        await ptz.drive(pan: 0.5, tilt: 0)
        XCTAssertNil(ptz.lastError)
        XCTAssertTrue(cam.isMoving)
        await ptz.stopAll()

        let (locked, wrong) = try await canon(login: ("spotter", "s3cret"), user: "spotter", password: "nope")
        defer { locked.stop() }
        do { _ = try await wrong.readPosition(); XCTFail("let in with the wrong password") }
        catch { XCTAssertEqual(error as? CanonError, .needsLogin) }
        await wrong.drive(pan: 0.5, tilt: 0)
        XCTAssertEqual(wrong.lastError, CanonError.needsLogin.errorDescription)
    }

    func testCanonRefusalsAreSaidPlainlyAndAFailedStopIsSentAgain() async throws {
        let (cam, ptz) = try await canon()
        defer { cam.stop() }
        await ptz.drive(pan: 0.5, tilt: 0)
        cam.refuse(509)
        await ptz.stopAll()
        XCTAssertEqual(ptz.lastError, "The camera is in standby. Turn it on first.")
        XCTAssertTrue(cam.isMoving)
        cam.refuse(0)
        await ptz.drive(pan: 0, tilt: 0)   // "hold still", as the follow loop says over and over
        XCTAssertFalse(cam.isMoving)
        XCTAssertNil(ptz.lastError)
    }

    func testCanonDetectedOnlyByItsOwnAnswers() async throws {
        let server = HTTPServer(port: UInt16.random(in: 40_001...48_000), label: "Some other web page")
        server.handler = { _ in .html("hello") }
        server.start()
        defer { server.stop() }
        try await Task.sleep(for: .milliseconds(150))
        do { _ = try await CanonClient(host: "127.0.0.1", port: server.port).status(); XCTFail("not a Canon") }
        catch { XCTAssertEqual(error as? CanonError, .notCanon) }
    }

    // MARK: Claude

    func testClaudeCanSetTheMake() throws {
        var c = CameraConfig(name: "Left", host: "10.0.0.3")
        XCTAssertEqual(try ConnectorEdits.camera(&c, ToolArgs(["camera_make": "canon"]), otherNames: []).count, 1)
        XCTAssertEqual(c.make, .canon)
        XCTAssertEqual(c.viscaPort, 80)
        _ = try ConnectorEdits.camera(&c, ToolArgs(["camera_make": "avipas_1000", "control_port": 3001]), otherNames: [])
        XCTAssertEqual(c.viscaPort, 3001, "a port given along with the make wins")
        XCTAssertThrowsError(try ConnectorEdits.camera(&c, ToolArgs(["camera_make": "kodak"]), otherNames: []))
        XCTAssertEqual(Set(ConnectorEdits.makes.map(\.make)), Set(CameraMake.allCases))
    }
}
