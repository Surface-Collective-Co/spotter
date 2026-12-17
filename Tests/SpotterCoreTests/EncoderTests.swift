import XCTest
@testable import SpotterCore

final class EncoderTests: XCTestCase {
    /// The examples in Blackmagic's manual, arriving a byte at a time.
    func testReadsTheManualsExamples() {
        let text = """
        PROTOCOL PREAMBLE:
        Version: 1.2

        IDENTITY:
        Model: Blackmagic Streaming Encoder HD
        Label: Front desk
        Unique ID: 00112233445566778899AABBCCDDEEFF

        NETWORK INTERFACE 0:
        MAC Address: 00:11:22:33:44:55

        STREAM SETTINGS:
        Video Mode: 1080p59.94
        Current Platform: YouTube
        Stream Key: abc1-def2-ghi3-jkl4-mno5
        Password: hunter2
        Current URL: srt://192.0.2.51

        STREAM STATE:
        Status: Streaming
        Bitrate: 161672
        Duration: 01:02:03:04
        Cache Used: 12

        END PRELUDE:

        ACK


        """
        var reader = EncoderReader()
        var blocks: [EncoderBlock] = []
        for b in text.utf8 { blocks += reader.take(Data([b])) }
        XCTAssertEqual(blocks.map(\.name), ["protocol preamble", "identity", "stream settings", "stream state", "end prelude", "ack"])
        var s = StreamReport()
        blocks.forEach { s.apply($0) }
        XCTAssertEqual(s.device, "Streaming Encoder")
        XCTAssertEqual(s.service, "YouTube")
        XCTAssertEqual(s.phase, .live)
        XCTAssertEqual(s.bitsPerSecond, 161_672)
        XCTAssertEqual(s.bufferPercent, 12)
        XCTAssertEqual(s.seconds, 93_784)
        // A change sends only what changed.
        s.apply(EncoderBlock(name: "stream state", values: ["status": "Interrupted"]))
        XCTAssertEqual(s.phase, .connecting)
        XCTAssertEqual(s.service, "YouTube")
        XCTAssertNil(s.bitsPerSecond)
    }

    func testNeverKeepsTheStreamKey() {
        var reader = EncoderReader()
        let blocks = reader.take(Data("STREAM SETTINGS:\nCurrent Platform: YouTube\nStream Key: secret-key\nPassword: secret-word\nCurrent URL: srt://secret-place\n\n".utf8))
        XCTAssertEqual(blocks, [EncoderBlock(name: "stream settings", values: ["current platform": "YouTube"])])
        XCTAssertFalse(String(reflecting: blocks).contains("secret"))
        XCTAssertFalse(String(reflecting: reader).contains("secret"))
    }

    // MARK: Against the pretend one

    private func encoder(_ setup: FakeEncoder.Setup = .init()) async throws -> (FakeEncoder, EncoderClient) {
        let fake = FakeEncoder(setup)
        let ready = expectation(description: "listening")
        try fake.start { ready.fulfill() }
        await fulfillment(of: [ready], timeout: 5)
        let client = EncoderClient(host: "127.0.0.1", port: fake.port, patience: 1, pace: 0.1)
        await client.start()
        addTeardownBlock { await client.close(); fake.stop() }
        await wait("connects") { client.live.now.connected }
        return (fake, client)
    }

    private func wait(_ what: String, _ seconds: Double = 8, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done(), what)
    }

    func testGoesLiveAndEnds() async throws {
        let (fake, client) = try await encoder()
        XCTAssertEqual(client.live.now.service, "Pretend Tube")
        XCTAssertEqual(client.live.now.device, "Web Presenter")
        XCTAssertFalse(String(reflecting: client.live.now).contains(FakeEncoder.secretKey))
        try await client.stream(true)
        await wait("goes live") { client.live.now.phase == .live && client.live.now.bitsPerSecond == 5_900_000 }
        try await client.stream(true)
        XCTAssertEqual(fake.orders, ["start"], "already live, so nothing more is sent")
        fake.internet(bufferPercent: 70)
        await wait("sees the buffer fill") { client.live.now.bufferPercent == 70 }
        fake.internet(isUp: false)
        await wait("sees it drop") { client.live.now.phase == .connecting }
        fake.internet(isUp: true)
        await wait("sees it come back") { client.live.now.phase == .live }
        try await client.stream(false)
        XCTAssertFalse(fake.isLive)
        fake.panel(live: true)
        await wait("notices its own button") { client.live.now.phase == .live }
    }

    func testSaysWhenItDidntGoLive() async throws {
        var setup = FakeEncoder.Setup()
        setup.refusesStart = true
        let (_, refusing) = try await encoder(setup)
        do { try await refusing.stream(true); XCTFail("should fail") } catch { XCTAssertEqual(error as? RecorderError, .didNotGoLive) }
        XCTAssertEqual(refusing.live.now.phase, .off)
    }

    func testCableOutWhileLive() async throws {
        let (fake, client) = try await encoder()
        try await client.stream(true)
        await wait("goes live") { fake.isLive }
        fake.unplug()
        await wait("notices") { !client.live.now.connected }
        do { try await client.stream(false); XCTFail("should fail") } catch { XCTAssertEqual(error as? RecorderError, .unreachable) }
        fake.plugBackIn()
        await wait("comes back by itself", 12) { client.live.now.connected }
        XCTAssertTrue(fake.isLive, "the stream never stopped")
        await client.close()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(fake.isLive, "letting go of it doesn't end the stream")
    }

    func testFindsOneOnTheNetwork() async throws {
        let (fake, _) = try await encoder()
        let model = await NWEncoderProber(port: fake.port).encoder(host: "127.0.0.1", timeoutMs: 2000)
        XCTAssertEqual(model, "Blackmagic Web Presenter HD")
        struct Nothing: PortProber { func answers(host: String, port: UInt16, timeoutMs: Int) async -> Bool { false } }
        struct One: EncoderProber { func encoder(host: String, timeoutMs: Int) async -> String? { host == "10.0.0.9" ? "Blackmagic Web Presenter HD" : nil } }
        let found = await DeviceScanner(prober: Nothing(), encoder: One()).scan(hosts: ["10.0.0.8", "10.0.0.9"], timeoutMs: 1)
        XCTAssertEqual(found.map(\.kind), [.encoder])
        XCTAssertEqual(found.first?.controlPort, 9977)
    }

    // MARK: Warnings and settings

    func testWarningsNameTheDeviceAndSlowInternet() {
        func facts(_ phase: StreamReport.Phase, buffer: Int? = nil) -> RecordingWatch.Facts {
            var s = StreamReport()
            s.connected = true; s.phase = phase; s.device = "Web Presenter"; s.bufferPercent = buffer; s.seconds = phase == .live && buffer == 5 ? 100 : nil
            return .init(recorders: [], stream: s, mode: .worship)
        }
        var w = RecordingWatch()
        _ = w.update(facts(.live, buffer: 5), now: 1000)
        XCTAssertEqual(w.streamingSince, 900, "it says how long it's been live")
        XCTAssertEqual(w.warnings, [])
        XCTAssertEqual(w.update(facts(.live, buffer: 60), now: 1001), [], "what piled up in a dropout is still going out")
        XCTAssertEqual(w.warnings, [])
        XCTAssertEqual(w.update(facts(.live, buffer: 60), now: 1011), ["The internet is too slow for the live stream"])
        XCTAssertEqual(w.warnings.first?.level, .notice)
        XCTAssertEqual(w.update(facts(.live, buffer: 90), now: 1012), [])
        XCTAssertEqual(w.warnings.first?.level, .serious)
        _ = w.update(facts(.connecting), now: 1013)
        XCTAssertEqual(w.warnings.map(\.text), ["The live stream dropped. The Web Presenter is trying to reconnect."])
        // Switching to another one isn't the stream stopping.
        w.forgetStream()
        XCTAssertEqual(w.update(facts(.off), now: 1014), [])
        XCTAssertEqual(w.warnings, [])
    }

    private func facts(_ phase: StreamReport.Phase, connected: Bool = true, seconds: Int? = nil, interrupted: Bool = false) -> RecordingWatch.Facts {
        var s = StreamReport()
        s.connected = connected; s.phase = phase; s.device = "Web Presenter"; s.seconds = seconds; s.interrupted = interrupted
        return .init(recorders: [], stream: s, mode: .worship)
    }

    func testEndingItByHandAfterEndDidntWork() {
        var w = RecordingWatch()
        _ = w.update(facts(.live), now: 0)
        w.expectStreamEnd()
        w.streamEndFailed()
        _ = w.update(facts(.live), now: 1)
        XCTAssertEqual(w.update(facts(.off), now: 60), ["The live stream ended"])
        XCTAssertEqual(w.warnings, [])
        // The next one is watched as usual.
        _ = w.update(facts(.live), now: 70)
        _ = w.update(facts(.off), now: 80)
        XCTAssertEqual(w.warnings.map(\.text), ["The live stream stopped, and nobody ended it in Spotter."])
        // Long after End didn't work, it's a surprise again.
        _ = w.update(facts(.live), now: 100)
        w.expectStreamEnd()
        w.streamEndFailed()
        _ = w.update(facts(.live), now: 101)
        _ = w.update(facts(.off), now: 1000)
        XCTAssertEqual(w.warnings.count, 1)
    }

    func testOpenedDuringADropout() {
        var w = RecordingWatch()
        _ = w.update(facts(.connecting, interrupted: true), now: 0)
        XCTAssertEqual(w.warnings.map(\.text), ["The live stream dropped. The Web Presenter is trying to reconnect."])
    }

    func testLostContactWhileGoingLive() {
        var w = RecordingWatch()
        _ = w.update(facts(.connecting), now: 0)
        _ = w.update(facts(.connecting, connected: false), now: 2)
        XCTAssertEqual(w.warnings.map(\.text), ["Lost contact with the Web Presenter, so Spotter can't tell whether you're live."])
    }

    func testTimeLiveFollowsTheDevice() {
        var w = RecordingWatch()
        _ = w.update(facts(.live, seconds: 3000), now: 5000)
        _ = w.update(facts(.live, connected: false), now: 5010)
        // Someone ended it and started again meanwhile.
        _ = w.update(facts(.live, seconds: 120), now: 5200)
        XCTAssertEqual(w.streamingSince, 5080)
        _ = w.update(facts(.live, seconds: 121), now: 5202)
        XCTAssertEqual(w.streamingSince, 5080, "doesn't jump back and forth by a second")
    }

    /// The cable comes out just before someone goes live: they're told it failed, so it has to stay failed.
    func testAFailedGoLiveNeverHappensLater() async throws {
        // A bare connection that gets filled up first, so what comes next waits on Spotter's side, as it
        // does with the cable out.
        let door = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(door) }
        var room: Int32 = 2048  // asking for little stops it growing
        setsockopt(door, SOL_SOCKET, SO_RCVBUF, &room, socklen_t(MemoryLayout<Int32>.size))
        var at = sockaddr_in()
        at.sin_family = sa_family_t(AF_INET)
        at.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let port: UInt16 = withUnsafeMutablePointer(to: &at) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                guard Darwin.bind(door, $0, size) == 0, listen(door, 1) == 0, getsockname(door, $0, &size) == 0 else { return 0 }
                return UnsafeRawPointer($0).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_port.bigEndian
            }
        }
        XCTAssertNotEqual(port, 0)
        let client = EncoderClient(host: "127.0.0.1", port: port, patience: 1.5, pace: 0.2)
        await client.start()
        let line = accept(door, nil, nil)
        defer { close(line) }
        let hello = Array("STREAM STATE:\nStatus: Idle\n\n".utf8)
        XCTAssertEqual(send(line, hello, hello.count, 0), hello.count)
        await wait("connects") { client.live.now.connected }
        // How much the far end holds differs between Macs, so fill it until it takes no more. What's
        // sent next is then held on this side.
        func held() -> Int {
            var n: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(line, SOL_SOCKET, SO_NREAD, &n, &size)
            return Int(n)
        }
        let poll = "STREAM STATE:\n\n"
        var sent = 0
        while sent < held() + 15_000, sent < 20_000_000 {
            for _ in 0..<500 { await client.send(poll) }
            sent += 500 * poll.utf8.count
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertGreaterThan(sent, held(), "it's full")
        do { try await client.stream(true); XCTFail("should fail") } catch { XCTAssertEqual(error as? RecorderError, .unreachable) }
        await client.close()
        try await Task.sleep(for: .milliseconds(300))
        var patience = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(line, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        var heard = 0, words = "", some = [UInt8](repeating: 0, count: 65_536)
        while case let n = recv(line, &some, some.count, 0), n > 0 {
            heard += n
            words += String(decoding: some[..<n], as: UTF8.self)
        }
        XCTAssertGreaterThan(heard, 0)
        XCTAssertLessThan(heard, sent, "what was waiting never came")
        XCTAssertFalse(words.contains("Start"), "it would have gone live after all")
    }

    func testSaysWhatsAtTheAddress() async throws {
        // Something that says hello the same way but doesn't stream, then something that says nothing.
        var setup = FakeEncoder.Setup()
        setup.isRouter = true
        let router = FakeEncoder(setup)
        let ready = expectation(description: "listening")
        try router.start { ready.fulfill() }
        await fulfillment(of: [ready], timeout: 5)
        defer { router.stop() }
        let client = EncoderClient(host: "127.0.0.1", port: router.port, patience: 0.6, pace: 0.1)
        await client.start()
        await wait("says it's something else") { client.live.now.problem == RecorderError.notAnEncoder.errorDescription }
        await client.close()
        router.unplug()
        let other = EncoderClient(host: "127.0.0.1", port: router.port, patience: 0.6, pace: 0.1)
        await other.start()
        await wait("says nobody answers") { other.live.now.problem == RecorderError.unreachable.errorDescription }
        await other.close()
    }

    func testSettings() throws {
        let old = try JSONDecoder().decode(RecordingConfig.self, from: Data(#"{"atemStreams":true}"#.utf8))
        XCTAssertEqual(old.encoderHost, "")
        XCTAssertEqual(old.encoderPort, 9977)
        var c = old
        _ = try ConnectorEdits.recording(&c, ToolArgs(["web_presenter": "10.0.0.9", "web_presenter_port": 9978]))
        XCTAssertEqual(c.encoderHost, "10.0.0.9")
        XCTAssertEqual(try JSONDecoder().decode(RecordingConfig.self, from: JSONEncoder().encode(c)), c)
        _ = try ConnectorEdits.recording(&c, ToolArgs(["web_presenter": ""]))
        XCTAssertEqual(c.encoderHost, "")
    }
}
