import Foundation
import XCTest
@testable import SpotterCore

final class CompanionTests: XCTestCase {
    // MARK: Requests

    func testParsesAPostWithABodyOnlyOnceItAllArrives() {
        let body = #"{"action":"cut"}"#
        let head = "POST /api/action?x=1&name=Ens%20phone HTTP/1.1\r\nHost: mac\r\nContent-Type: application/json\r\n"
            + "Authorization: Bearer abc123\r\nContent-Length: \(body.utf8.count)\r\n\r\n"
        XCTAssertEqual(HTTPRequestParser.parse(Data((head + body.prefix(5)).utf8)), .incomplete)
        guard case .request(let r) = HTTPRequestParser.parse(Data((head + body).utf8)) else { return XCTFail() }
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.path, "/api/action")
        XCTAssertEqual(r.query["name"], "Ens phone")
        XCTAssertEqual(r.bearerToken, "abc123")
        XCTAssertEqual(String(decoding: r.body, as: UTF8.self), body)
    }

    func testRefusesHugeRequests() {
        let head = "POST / HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n"
        XCTAssertEqual(HTTPRequestParser.parse(Data(head.utf8)), .tooLarge)
        XCTAssertEqual(HTTPRequestParser.parse(Data(repeating: 65, count: HTTPRequestParser.maxHeaderBytes)), .tooLarge)
        XCTAssertEqual(HTTPRequestParser.parse(Data("NONSENSE\r\n\r\n".utf8)), .bad)
    }

    func testResponseCarriesLengthAndCloses() {
        let text = String(decoding: HTTPResponse.json(200, ["ok": true]).serialized(), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertTrue(text.contains("Content-Length: 11\r\n"))
        XCTAssertTrue(text.contains("Connection: close\r\n"))
        XCTAssertTrue(text.hasSuffix("{\"ok\":true}"))
    }

    func testNoOtherPageMayFrameSpotter() {
        let text = String(decoding: HTTPResponse.html("<p>hi</p>").serialized(), as: UTF8.self)
        XCTAssertTrue(text.contains("X-Frame-Options: DENY\r\n"))
        XCTAssertTrue(text.contains("Content-Security-Policy: frame-ancestors 'none'\r\n"))
    }

    // MARK: Routes

    func testRoutesAndWhichNeedAPairedPhone() {
        let id = UUID()
        func route(_ m: String, _ p: String) -> CompanionRoute? { CompanionRouter.route(HTTPRequest(method: m, path: p)) }
        XCTAssertEqual(route("GET", "/"), .page)
        XCTAssertEqual(route("GET", "/api/state"), .state)
        XCTAssertEqual(route("POST", "/api/action"), .action)
        XCTAssertEqual(route("POST", "/api/pair"), .pair)
        XCTAssertEqual(route("GET", "/api/camera/\(id.uuidString)/frame.jpg"), .frame(id))
        XCTAssertNil(route("GET", "/api/camera/not-a-camera/frame.jpg"))
        XCTAssertNil(route("GET", "/api/action"))
        XCTAssertNil(route("DELETE", "/"))
        XCTAssertFalse(CompanionRouter.needsKey(.page))
        XCTAssertFalse(CompanionRouter.needsKey(.pair))
        XCTAssertTrue(CompanionRouter.needsKey(.state))
        XCTAssertTrue(CompanionRouter.needsKey(.action))
        XCTAssertTrue(CompanionRouter.needsKey(.frame(id)))
    }

    func testOtherWebPagesCantPressButtons() {
        // A form on another site can post text/plain without asking; Spotter refuses it.
        let form = HTTPRequest(method: "POST", path: "/api/action", headers: ["content-type": "text/plain"])
        XCTAssertFalse(CompanionRouter.isJSONPost(form))
        let phone = HTTPRequest(method: "POST", path: "/api/action", headers: ["content-type": "application/json"])
        XCTAssertTrue(CompanionRouter.isJSONPost(phone))
    }

    // MARK: Actions

    func testDecodesActions() {
        let cam = UUID(), shot = UUID()
        func decode(_ s: String) -> CompanionAction? { CompanionAction.decode(Data(s.utf8)) }
        XCTAssertEqual(decode(#"{"action":"setMode","mode":"preaching"}"#), .setMode(.preaching))
        XCTAssertNil(decode(#"{"action":"setMode","mode":"party"}"#))
        XCTAssertEqual(decode(#"{"action":"take","source":"IN:2"}"#), .take(source: "IN:2", confirmed: false))
        XCTAssertEqual(decode(#"{"action":"take","source":"IN:2","confirm":true}"#), .take(source: "IN:2", confirmed: true))
        XCTAssertEqual(decode(#"{"action":"toggleKey","number":1}"#), .toggleKey(1))
        XCTAssertNil(decode(#"{"action":"toggleKey","number":9}"#))
        XCTAssertEqual(decode(#"{"action":"fixLyrics"}"#), .fixLyrics)
        XCTAssertEqual(decode(#"{"action":"goToShot","camera":"\#(cam)","shot":"\#(shot)"}"#), .goToShot(camera: cam, shot: shot))
        XCTAssertNil(decode(#"{"action":"goToShot","camera":"\#(cam)"}"#))
        // Steering speeds are kept between -1 and 1.
        XCTAssertEqual(decode(#"{"action":"nudge","camera":"\#(cam)","pan":5,"tilt":-0.5}"#),
                       .nudge(camera: cam, pan: 1, tilt: -0.5, zoom: 0))
        XCTAssertNil(decode(#"{"action":"explode"}"#))
        XCTAssertNil(decode("not json"))
    }

    func testSteeringStopsWhenThePhoneGoesQuiet() {
        var watch = NudgeWatch()
        let a = UUID(), b = UUID()
        watch.steer(a, pan: 0.4, tilt: 0, zoom: 0, now: 10)
        watch.steer(b, pan: 0, tilt: 0, zoom: 0.6, now: 10)
        watch.steer(b, pan: 0, tilt: 0, zoom: 0, now: 10.2) // finger lifted: stop arrived
        XCTAssertEqual(watch.expired(now: 10.3), [])
        watch.steer(a, pan: 0.4, tilt: 0, zoom: 0, now: 10.4) // still holding
        XCTAssertEqual(watch.expired(now: 11.1), [])
        XCTAssertEqual(watch.expired(now: 11.3), [a]) // repeats stopped arriving
        XCTAssertEqual(watch.expired(now: 12), [])    // stopped once only
    }

    // MARK: Pairing

    func testPairingCodeWorksOnceAndOnlyBrieflyAndPhoneKeyIsRemembered() {
        var desk = PairingDesk()
        XCTAssertEqual(desk.redeem("123456", name: "x", now: 0), .noCodeOpen)
        _ = desk.openCode(now: 100, digits: "123456")
        XCTAssertEqual(desk.redeem("654321", name: "x", now: 101), .wrongCode)
        guard case .paired(let device, let key) = desk.redeem("123 456", name: "  Sam's iPhone ", now: 102) else {
            return XCTFail()
        }
        XCTAssertEqual(device.name, "Sam's iPhone")
        XCTAssertNotEqual(device.keyHash, key, "only a hash is stored")
        XCTAssertEqual(desk.redeem("123456", name: "again", now: 103), .noCodeOpen, "a code works once")

        let config = CompanionConfig(enabled: true, devices: [device])
        XCTAssertEqual(config.device(forKey: key)?.id, device.id)
        XCTAssertNil(config.device(forKey: "wrong"))
        XCTAssertNil(config.device(forKey: nil))
        XCTAssertNil(CompanionConfig(devices: [PairedDevice(name: "blank", keyHash: "")]).device(forKey: ""))

        _ = desk.openCode(now: 200, digits: "111111")
        XCTAssertEqual(desk.redeem("111111", name: "late", now: 200 + PairingDesk.lifetime + 1), .noCodeOpen)
    }

    func testTooManyWrongCodesClosesPairing() {
        var desk = PairingDesk()
        _ = desk.openCode(now: 0, digits: "222222")
        for _ in 1..<PairingDesk.maxWrongGuesses { XCTAssertEqual(desk.redeem("000000", name: "", now: 1), .wrongCode) }
        XCTAssertEqual(desk.redeem("000000", name: "", now: 1), .tooManyTries)
        XCTAssertEqual(desk.redeem("222222", name: "", now: 1), .noCodeOpen)
    }

    func testKeysAreLongAndDifferent() {
        let a = PairingDesk.newKey(), b = PairingDesk.newKey()
        XCTAssertNotEqual(a, b)
        XCTAssertGreaterThanOrEqual(a.count, 43)
        XCTAssertFalse(a.contains("+") || a.contains("/") || a.contains("="))
    }

    // MARK: Settings

    func testOlderSettingsLoadWithPhonesOffAndPairedPhonesRoundTrip() throws {
        let old = #"{"cameras":[],"mode":"worship"}"#
        let s = try JSONDecoder().decode(SpotterSettings.self, from: Data(old.utf8))
        XCTAssertEqual(s.companion, CompanionConfig())
        XCTAssertFalse(s.companion.enabled)

        let partial = #"{"cameras":[],"companion":{"enabled":true,"devices":[{"name":"Old phone"}]}}"#
        let p = try JSONDecoder().decode(SpotterSettings.self, from: Data(partial.utf8))
        XCTAssertTrue(p.companion.enabled)
        XCTAssertEqual(p.companion.port, CompanionConfig.defaultPort)
        XCTAssertEqual(p.companion.devices.first?.name, "Old phone")

        var full = SpotterSettings(cameras: [])
        full.companion = CompanionConfig(enabled: true, port: 50000, devices: [PairedDevice(name: "A", keyHash: "h")])
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .deferredToDate
        let back = try JSONDecoder().decode(SpotterSettings.self, from: enc.encode(full))
        XCTAssertEqual(back.companion.port, 50000)
        XCTAssertEqual(back.companion.devices.map(\.name), ["A"])
    }

    func testPhonePageUsesOnlyRelativeLinks() {
        // So the same page works from the Mac directly and through the relay.
        for absolute in ["fetch(\"/", "href=\"/", "src=\"/", "\"/api"] {
            XCTAssertFalse(PhonePage.html.contains(absolute), absolute)
        }
        XCTAssertTrue(PhonePage.html.contains("api/state"))
    }

    // MARK: Over the network

    func testServerAnswersOverLoopback() async throws {
        let port = UInt16.random(in: 20_000...40_000)
        let server = HTTPServer(port: port, label: "test")
        server.handler = { r in .json(200, ["path": r.path, "body": String(decoding: r.body, as: UTF8.self)]) }
        server.start()
        defer { server.stop() }
        try await Task.sleep(nanoseconds: 200_000_000)
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/action")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(#"{"a":1}"#.utf8)
        let (data, response) = try await URLSession.shared.data(for: req)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: String]
        XCTAssertEqual(obj?["path"], "/api/action")
        XCTAssertEqual(obj?["body"], #"{"a":1}"#)
    }
}
