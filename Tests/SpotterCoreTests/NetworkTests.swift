import Network
import XCTest
@testable import SpotterCore

/// These talk over the Mac's own loopback network to the pretend camera and switcher.
final class NetworkTests: XCTestCase {
    func testViscaClientSteersThePretendCamera() async throws {
        let head = VirtualPTZ(wideFactor: 2)
        let cam = FakeViscaCamera(head: head)
        let port = try cam.start(port: 0)
        defer { cam.stop() }
        let client = ViscaClient(host: "127.0.0.1", port: port)

        let power = try await client.send(Visca.powerInquiry())
        XCTAssertEqual(power, .inquiryData([0x02]))

        let ptz = ViscaPTZ(client: client)
        await ptz.drive(pan: 1, tilt: 0)
        try await Task.sleep(nanoseconds: 100_000_000)
        head.advance(0.5)
        let moved = try await client.position()
        XCTAssertGreaterThan(moved.pan, 0)
        await ptz.stopAll()

        await ptz.move(to: PTZPosition(pan: -3000, tilt: 500, zoom: 8000), speed: 1)
        try await Task.sleep(nanoseconds: 100_000_000)
        for _ in 0..<100 { head.advance(0.1) }
        let there = try await client.position()
        XCTAssertEqual(there.pan, -3000, accuracy: 30)
        XCTAssertEqual(there.tilt, 500, accuracy: 30)
        XCTAssertEqual(there.zoom, 8000, accuracy: 30)

        // Repeated identical drive wishes are only sent once.
        await ptz.drive(pan: 0.5, tilt: 0)
        let before = cam.received.count
        for _ in 0..<5 { await ptz.drive(pan: 0.5, tilt: 0) }
        XCTAssertEqual(cam.received.count - before, 0)
        await ptz.drive(pan: 0.9, tilt: 0)
        XCTAssertEqual(cam.received.count - before, 1)
    }

    func testViscaClientTimesOutWhenNobodyAnswers() async {
        let client = ViscaClient(host: "127.0.0.1", port: 9)  // discard port: nothing replies
        do {
            _ = try await client.send(Visca.powerInquiry(), timeout: 0.1)
            XCTFail("expected a timeout")
        } catch {
            XCTAssertNotNil(error as? ViscaClientError)
        }
    }

    func testGoingOnAirStopsAnAutomaticPresetMoveOverVISCA() async throws {
        let head = VirtualPTZ(wideFactor: 2)
        let camera = FakeViscaCamera(head: head)
        let port = try camera.start(port: 0)
        defer { camera.stop() }
        var config = CameraConfig(name: "Stage")
        let shot = SavedShot(name: "Pulpit", position: PTZPosition(pan: 8_000, tilt: 0, zoom: 4_000))
        config.shots = [shot]
        let ptz = ViscaPTZ(client: ViscaClient(host: "127.0.0.1", port: port))
        let op = CameraOperator(config: config, ptz: ptz, video: nil)
        let tally = TallyBoard()
        op.isOnAir = { tally.isOnProgram(input: 1) }
        op.setJob(.holdShot(shot.id))
        op.start()
        defer { op.stop() }

        let zoomToShot = Visca.zoomDirect(shot.position.zoom)
        for _ in 0..<40 where !camera.received.contains(zoomToShot) {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(camera.received.contains(zoomToShot))
        XCTAssertTrue(op.snapshot().isMovingToShot)

        tally.apply(TallyEntry(address: 1, program: true, preview: false, label: "Stage"))
        for _ in 0..<40 where !camera.received.contains(Visca.zoomStop()) {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(camera.received.contains(Visca.panTiltStop()))
        XCTAssertTrue(camera.received.contains(Visca.zoomStop()))
        XCTAssertFalse(op.snapshot().isMovingToShot)
        XCTAssertFalse(head.isMoving)
    }

    func testRossTalkLinesReachTheSwitcher() async throws {
        let received = LineCollector()
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { c in
            c.start(queue: .global())
            func read() {
                c.receive(minimumIncompleteLength: 1, maximumLength: 1024) { data, _, done, _ in
                    if let data { received.add(String(decoding: data, as: UTF8.self)) }
                    if !done { read() }
                }
            }
            read()
        }
        let ready = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .global())
        await fulfillment(of: [ready], timeout: 2)
        defer { listener.cancel() }

        let client = RossTalkClient(host: "127.0.0.1", port: listener.port!.rawValue)
        try await client.send(RossTalk.take(me: 1, source: "IN:2", smooth: true))
        for _ in 0..<20 where !received.text.contains("MEAUTO") { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(received.text, "XPT ME:1:PST:IN:2\r\nMEAUTO ME:1\r\n")
    }

    func testRossTalkReportsAnUnreachableSwitcher() async {
        let client = RossTalkClient(host: "127.0.0.1", port: 1)
        do {
            try await client.send("FTB")
            XCTFail("expected failure")
        } catch {
            let problem = await client.lastError
            XCTAssertNotNil(problem)
        }
    }

    func testRemoteStatusWaitsForCompleteHTTPHeaders() async throws {
        let port = UInt16.random(in: 20_000...40_000)
        let server = RemoteControlServer(port: port)
        server.onCommand = { command in (command == .status, "{\"ok\":true}") }
        server.start()
        defer { server.stop() }
        XCTAssertNil(server.problem)
        try await Task.sleep(for: .milliseconds(120))

        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: .global())
        defer { connection.cancel() }
        let response = expectation(description: "complete HTTP request")
        let reply = LineCollector()
        @Sendable func read() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { data, _, done, error in
                if let data { reply.add(String(decoding: data, as: UTF8.self)) }
                if done || error != nil { response.fulfill() } else { read() }
            }
        }
        read()
        connection.send(content: Data("GET /sta".utf8), completion: .contentProcessed { _ in })
        try await Task.sleep(for: .milliseconds(60))
        connection.send(content: Data("tus HTTP/1.1\r\nHost: localhost\r\n\r\n".utf8), completion: .contentProcessed { _ in })
        await fulfillment(of: [response], timeout: 2)
        XCTAssertTrue(reply.text.hasPrefix("HTTP/1.1 200 OK"))
    }

    func testTallyArrivesOverUDP() async throws {
        let board = TallyBoard()
        let port = UInt16.random(in: 20_000...40_000)
        let listener = TSLListener(port: port, board: board)
        listener.start()
        defer { listener.stop() }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(listener.problem)

        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .udp)
        c.start(queue: .global())
        let msg = TSL31.encode(TallyEntry(address: 2, program: true, preview: false, label: "CAM 2"))
        c.send(content: Data(msg), completion: .contentProcessed { _ in })
        for _ in 0..<40 where !board.isOnProgram(input: 2) { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(board.isOnProgram(input: 2))
        c.cancel()
    }

    func testTallyArrivesOverTCP() async throws {
        let board = TallyBoard()
        let port = UInt16.random(in: 20_000...40_000)  // macOS hands out the ones from 49152 itself
        let listener = TSLListener(port: port, board: board)
        listener.start()
        defer { listener.stop() }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(listener.problem)
        let msgs = TSL31.encode(TallyEntry(address: 1, program: false, preview: true, label: "CAM 1"))
            + TSL31.encode(TallyEntry(address: 3, program: true, preview: false, label: "CAM 3"))
        // One refused because nothing listened yet doesn't try again by itself, so call again like a switcher does.
        for _ in 0..<5 where !board.isOnProgram(input: 3) {
            let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            c.start(queue: .global())
            c.send(content: Data(msgs), completion: .contentProcessed { _ in })
            for _ in 0..<20 where !board.isOnProgram(input: 3) { try await Task.sleep(nanoseconds: 50_000_000) }
            c.cancel()
        }
        XCTAssertTrue(board.isOnProgram(input: 3))
        XCTAssertTrue(board.isOnPreview(input: 1))
    }
}

final class LineCollector: @unchecked Sendable {
    private var buffer = ""
    private let lock = NSLock()
    func add(_ s: String) { lock.withLock { buffer += s } }
    var text: String { lock.withLock { buffer } }
}
