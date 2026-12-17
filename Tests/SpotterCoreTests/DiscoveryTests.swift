import XCTest
@testable import SpotterCore

/// A fake network: the given host+port pairs answer, nothing else does.
private struct FakeProber: PortProber {
    let open: Set<String>
    func answers(host: String, port: UInt16, timeoutMs: Int) async -> Bool {
        open.contains("\(host):\(port)")
    }
}

final class DiscoveryTests: XCTestCase {
    private struct FakeAtems: AtemProber {
        let hosts: Set<String>
        func isAtem(host: String, timeoutMs: Int) async -> Bool { hosts.contains(host) }
    }

    func testFindsAnAtem() async {
        let found = await DeviceScanner(prober: FakeProber(open: ["192.168.1.9:7788"]), atem: FakeAtems(hosts: ["192.168.1.20"]))
            .scan(hosts: ["192.168.1.20", "192.168.1.9", "192.168.1.30"], timeoutMs: 1)
        XCTAssertEqual(found.map(\.host), ["192.168.1.9", "192.168.1.20"])
        XCTAssertEqual(found.map(\.switcherMake), [.ross, .atem])
        XCTAssertEqual(found.map(\.controlPort), [7788, 9910])
    }

    func testFindsACameraAndASwitcher() async {
        let prober = FakeProber(open: [
            "192.168.1.42:8557",            // a camera (main Marshall RTSP port)
            "192.168.1.9:7788",             // the switcher (RossTalk)
        ])
        let found = await DeviceScanner(prober: prober)
            .scan(hosts: ["192.168.1.9", "192.168.1.42", "192.168.1.100"], timeoutMs: 1, concurrency: 8)

        XCTAssertEqual(found.count, 2)
        // Address order: .9 before .42.
        XCTAssertEqual(found[0].kind, .switcher)
        XCTAssertEqual(found[0].host, "192.168.1.9")
        XCTAssertEqual(found[0].controlPort, 7788)
        XCTAssertEqual(found[1].kind, .camera)
        XCTAssertEqual(found[1].host, "192.168.1.42")
        XCTAssertEqual(found[1].viscaPort, Int(ViscaIP.defaultPort))
        XCTAssertTrue(found[1].detail.contains("8557"))
    }

    func testNothingFoundOnAQuietNetwork() async {
        let found = await DeviceScanner(prober: FakeProber(open: []))
            .scan(hosts: ["10.0.0.1", "10.0.0.2"], timeoutMs: 1)
        XCTAssertTrue(found.isEmpty)
    }

    func testPrefersTheMostCommonCameraPortForTheDetail() async {
        // Both 554 and 8557 answer; the detail should name 8557 (first in the list), not 554.
        let prober = FakeProber(open: ["192.168.0.5:554", "192.168.0.5:8557"])
        let found = await DeviceScanner(prober: prober).scan(hosts: ["192.168.0.5"], timeoutMs: 1)
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found[0].detail.contains("8557"))
    }

    func testAddressesSortLikeNumbersNotText() {
        XCTAssertTrue(DeviceScanner.byAddress("192.168.1.2", "192.168.1.10"))
        XCTAssertFalse(DeviceScanner.byAddress("192.168.1.10", "192.168.1.2"))
    }

    func testFactoryLoginsAreRecognised() {
        XCTAssertTrue(DefaultCredentials.isFactoryCameraLogin(user: "admin", password: "9999"))
        XCTAssertTrue(DefaultCredentials.isFactoryCameraLogin(user: "admin", password: "admin"))
        XCTAssertFalse(DefaultCredentials.isFactoryCameraLogin(user: "admin", password: "ourChurchPass"))
        XCTAssertFalse(DefaultCredentials.isFactoryCameraLogin(user: nil, password: nil))
    }

    func testSubnetMathEnumeratesAC24() {
        // A /24 has 254 usable addresses; this helper mirrors LocalNetwork's host maths.
        let network = LocalNetwork.toUInt32("192.168.1.0")
        var hosts: [String] = []
        for k in 1...254 { hosts.append(LocalNetwork.fromUInt32(network + UInt32(k))) }
        XCTAssertEqual(hosts.first, "192.168.1.1")
        XCTAssertEqual(hosts.last, "192.168.1.254")
        XCTAssertEqual(LocalNetwork.toUInt32("192.168.1.42"), LocalNetwork.toUInt32(LocalNetwork.fromUInt32(LocalNetwork.toUInt32("192.168.1.42"))))
    }

    func testDiscoveryConfigDecodesForgivingly() throws {
        // Old settings with no discovery/factory fields still load, with sensible defaults.
        let json = #"{"cameras":[],"jobs":{},"switcher":{},"mode":"manual"}"#
        let s = try JSONDecoder().decode(SpotterSettings.self, from: Data(json.utf8))
        XCTAssertTrue(s.discovery.scanOnLaunch)
        XCTAssertTrue(s.factoryPasswordCameras.isEmpty)

        // And a saved factory flag survives a round trip.
        var s2 = s
        s2.factoryPasswordCameras.insert("cam-id")
        s2.discovery.scanOnLaunch = false
        let back = try JSONDecoder().decode(SpotterSettings.self, from: JSONEncoder().encode(s2))
        XCTAssertEqual(back.factoryPasswordCameras, ["cam-id"])
        XCTAssertFalse(back.discovery.scanOnLaunch)
    }
}
