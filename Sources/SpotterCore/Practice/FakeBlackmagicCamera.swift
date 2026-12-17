import Foundation

/// Answers a Blackmagic camera's web control like a studio camera would, for the simulator and tests.
public final class FakeBlackmagicCamera: @unchecked Sendable {
    public struct Setup: Sendable {
        /// Older software leaves out the pages that say what it can be set to.
        public var isOlder = false
        /// A lens the camera can't talk to.
        public var hasManualLens = false
        /// The web media manager is off.
        public var isOff = false
        /// Set by ISO and shutter angle, like a cinema camera.
        public var isCinema = false
        /// How long each answer takes, in milliseconds.
        public var answersAfter = 0
        /// How long the iris takes to get there, in milliseconds. Until then it reads as it was.
        public var irisTakes = 0
        /// The f-numbers the lens can stop at (nil: any).
        public var irisSteps: [Double]?
        public init() {}
    }

    private let setup: Setup
    private let lock = NSLock()
    private var server: HTTPServer?
    private var values: [String: [String: Any]]
    private var orders: [String] = []
    /// Called with each change asked for.
    public var onChange: (@Sendable (String) -> Void)?

    public init(_ setup: Setup = Setup()) {
        self.setup = setup
        values = [
            "/system/product": ["deviceName": "Pretend camera", "productName": "Blackmagic Studio Camera 4K Pro G2", "softwareVersion": "9.8"],
            "/lens/iris": ["apertureStop": setup.hasManualLens ? 0.0 : 4.0, "normalised": 0.3, "apertureNumber": 4, "continuousApertureAutoExposure": false],
            "/lens/zoom": ["focalLength": 35, "normalised": 0.0],
            "/lens/focus": ["normalised": 0.5],
            "/video/whiteBalance": ["whiteBalance": 5600],
            "/video/whiteBalanceTint": ["whiteBalanceTint": 10],
            "/video/autoExposure": ["mode": "Off", "type": ""],
            "/video/shutter": setup.isCinema ? ["shutterAngle": 18_000] : ["shutterSpeed": 60, "continuousShutterAutoExposure": false],
            "/colorCorrection/gain": ["red": 1.0, "green": 1.0, "blue": 1.0, "luma": 1.0],
            "/colorCorrection/color": ["hue": 0.0, "saturation": 1.0],
        ]
        values[setup.isCinema ? "/video/iso" : "/video/gain"] = setup.isCinema ? ["iso": 800] : ["gain": 0]
        guard !setup.isOlder else { values["/system/product"] = nil; return }
        values["/lens/iris/description"] = ["controllable": !setup.hasManualLens, "apertureStop": ["min": 2.8, "max": 22.0]]
        values["/lens/focus/description"] = ["controllable": !setup.hasManualLens, "focusDistance": ["adjustable": false]]
        values["/video/whiteBalance/description"] = ["whiteBalance": ["min": 2500, "max": 10_000]]
        values["/video/whiteBalanceTint/description"] = ["whiteBalanceTint": ["min": -50, "max": 50]]
        values["/video/supportedShutters"] = setup.isCinema ? ["shutterAngles": [4500, 9000, 17_280, 18_000, 36_000]] : ["shutterSpeeds": [30, 50, 60, 100, 125, 250, 500, 1000, 2000]]
        if setup.isCinema { values["/video/supportedISOs"] = ["supportedISOs": [100, 400, 800, 1600, 3200]] }
        else { values["/video/supportedGains"] = ["supportedGains": [-12, -6, 0, 6, 12, 18, 24]] }
    }

    public func start(port: UInt16) {
        let s = HTTPServer(port: port, label: "Pretend Blackmagic camera")
        let wait = setup.answersAfter
        s.handler = { [weak self] r in
            if wait > 0 { try? await Task.sleep(for: .milliseconds(wait)) }
            return self?.answer(r) ?? .notFound
        }
        s.start()
        server = s
    }

    public func stop() { server?.stop() }

    /// Every change asked for, oldest first, such as "/video/gain".
    public var received: [String] { lock.withLock { orders } }
    public func number(_ path: String, _ key: String) -> Double? { lock.withLock { (values[path]?[key] as? NSNumber)?.doubleValue } }
    public func word(_ path: String, _ key: String) -> String? { lock.withLock { values[path]?[key] as? String } }

    private func answer(_ r: HTTPRequest) -> HTTPResponse {
        let start = "/control/api/v1"
        if setup.isOff { return HTTPResponse(status: 307, headers: ["Location": "https://camera.invalid\(r.path)"]) }
        guard r.path.hasPrefix(start) else { return .notFound }
        let path = String(r.path.dropFirst(start.count))
        return lock.withLock {
            if r.method == "GET" {
                guard let v = values[path], let data = try? JSONSerialization.data(withJSONObject: v) else { return .notFound }
                return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: data)
            }
            guard r.method == "PUT" else { return HTTPResponse(status: 405) }
            let sent = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] ?? [:]
            let status = change(path, sent)
            if status == 204 {
                orders.append(path)
                onChange?("\(path) \(sent.keys.sorted().map { "\($0) \(sent[$0]!)" }.joined(separator: ", "))")
            }
            return HTTPResponse(status: status)
        }
    }

    private func change(_ path: String, _ sent: [String: Any]) -> Int {
        let automatic = values["/video/autoExposure"]?["mode"] as? String == "Continuous" ? values["/video/autoExposure"]?["type"] as? String ?? "" : ""
        func number(_ key: String) -> Double? { (sent[key] as? NSNumber)?.doubleValue }
        switch path {
        case "/video/whiteBalance/doAuto": values["/video/whiteBalance"] = ["whiteBalance": 4350]; return 204
        case "/lens/focus/doAutoFocus":
            guard !setup.hasManualLens else { return 403 }
            values["/lens/focus"] = ["normalised": 0.62]; return 204
        case "/lens/iris":
            guard !setup.hasManualLens, !automatic.contains("Iris") else { return 403 }
            // The other ways in the manual say yes and do nothing on a real one.
            guard let f = number("apertureStop") else { return 204 }
            guard (2.8...22).contains(f) else { return 400 }
            // Lenses land a hair off.
            let lands = setup.irisSteps?.min { abs($0 - f) < abs($1 - f) } ?? f * 1.004
            guard setup.irisTakes > 0 else { values[path]?["apertureStop"] = lands; return 204 }
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(setup.irisTakes)) { [self] in
                lock.withLock { values[path]?["apertureStop"] = lands }
            }
        case "/lens/zoom", "/lens/focus":
            guard let n = number("normalised"), (0...1).contains(n) else { return 400 }
            values[path]?["normalised"] = n
        case "/video/whiteBalance": guard let k = number("whiteBalance"), (2500...10_000).contains(k) else { return 400 }; values[path] = sent
        case "/video/shutter": guard !automatic.contains("Shutter") else { return 403 }; values[path]?.merge(sent) { $1 }
        default:
            guard values[path] != nil, !path.hasSuffix("/description") else { return 404 }
            values[path]?.merge(sent) { $1 }
        }
        return 204
    }
}
