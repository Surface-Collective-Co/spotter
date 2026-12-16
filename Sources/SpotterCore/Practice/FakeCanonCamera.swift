import Foundation

/// Answers Canon's XC protocol like a CR-N500 would, for the camera simulator and tests. Time only
/// passes when `advance` is called. When given a `VirtualPTZ`, that head follows along.
public final class FakeCanonCamera: @unchecked Sendable {
    public let login: (user: String, password: String)?
    private let head: VirtualPTZ?
    private let lock = NSLock()
    private var server: HTTPServer?
    private var status = CanonStatus.usual
    private var speeds: [String: Double] = [:]     // "pan.dir" and friends, as last set
    private var going: [String: Double] = [:]      // hundredths of a degree per second, signed
    private var targets: [String: Int] = [:]
    private var requests: [[String: String]] = []
    /// Color, brightness and focus, as a CR-N500 answers them.
    private var picture: [String: String] = [
        "shooting": "fullauto", "shooting.list": "fullauto,manual", "exp": "auto", "exp.list": "auto,manual",
        "ae.brightness": "0", "ae.brightness.min": "-8", "ae.brightness.max": "8", "ae.brightness.list": "-8,-7,-6,-5,-4,-3,-2,-1,0,1,2,3,4,5,6,7,8",
        "ae.photometry": "center", "ae.photometry.list": "center,spotlight,backlight",
        "me.diaphragm.mode": "auto", "me.diaphragm.mode.list": "auto,manual", "me.diaphragm": "?", "me.diaphragm.list": "180,200,220,240,280,320,400,560,800,1100",
        "me.shutter.mode": "auto", "me.shutter.mode.list": "auto,speed", "me.shutter": "?", "me.shutter.list": "60,75,100,120,250,500,1000,2000",
        "me.gain.mode": "auto", "me.gain.mode.list": "auto,manual", "me.gain": "?", "me.gain.list": "0,15,30,60,90,120,180,240,330",
        "wb": "auto", "wb.list": "auto,manual,wb_a,wb_b,daylight,tungsten,kelvin", "wb.action.list": "one_shot_a,one_shot_b", "wb.value": "512-480",
        "focus": "auto", "focus.list": "auto,manual", "focus.action.list": "far,near,stop,one_shot",
    ]
    private var refusal = 0
    private var nonce = 1

    public init(head: VirtualPTZ? = nil, login: (user: String, password: String)? = nil) {
        self.head = head
        self.login = login
        status.zoom = status.widest
    }

    public func start(port: UInt16) {
        let s = HTTPServer(port: port, label: "Pretend Canon")
        s.handler = { [weak self] r in self?.answer(r) ?? .notFound }
        s.start()
        server = s
    }

    public func stop() { server?.stop() }

    /// Control requests carried out, oldest first.
    public var received: [[String: String]] { lock.withLock { requests } }
    /// A color, brightness or focus setting, by Canon's name without the "c.1.".
    public func pictureSetting(_ name: String) -> String? { lock.withLock { picture[name] } }
    /// Answer everything with this status from now on (0 = work normally).
    public func refuse(_ status: Int) { lock.withLock { refusal = status } }
    /// Forget the sign-in challenge handed out, as cameras do now and then.
    public func expireLogin() { lock.withLock { nonce += 1 } }
    public var position: PTZPosition { lock.withLock { status.position } }
    public var isMoving: Bool { lock.withLock { !targets.isEmpty || going.values.contains { $0 != 0 } } }

    public func advance(_ dt: Double) {
        lock.withLock {
            func step(_ axis: String, _ value: Int, _ range: ClosedRange<Int>) -> Int {
                if let t = targets[axis] {
                    let most = (speeds["\(axis).pos"] ?? 3000) * dt
                    let d = Double(t - value)
                    if abs(d) <= most { targets[axis] = nil; return t }
                    return value + Int((d < 0 ? -most : most).rounded())
                }
                return max(range.lowerBound, min(range.upperBound, value + Int(((going[axis] ?? 0) * dt).rounded())))
            }
            status.pan = step("pan", status.pan, status.panRange)
            status.tilt = step("tilt", status.tilt, status.tiltRange)
            status.zoom = step("zoom", status.zoom, status.tightest...status.widest)
            if let head { head.set(Self.view(status, on: head)) }
        }
    }

    /// Where the cropped picture sits for this aim, true to life: the widest picture is `widest`
    /// across, so turning one degree moves it as far as a real lens would.
    private static func view(_ s: CanonStatus, on head: VirtualPTZ) -> PTZPosition {
        let across = Double(s.widest) / 100 * head.wideFactor, down = across * 9 / 16
        let magnification = exp(Double(s.spotterZoom(s.zoom)) / Double(Visca.zoomMax) * log(25))
        return PTZPosition(pan: Int(Double(s.pan) / 100 / across * 2 * Double(Visca.panLimit)),
                           tilt: Int(Double(s.tilt) / 100 / down * 2 * Double(Visca.tiltMax)),
                           zoom: Int(log(magnification) / log(head.maxZoomFactor) * Double(Visca.zoomMax)))
    }

    private func answer(_ r: HTTPRequest) -> HTTPResponse {
        lock.withLock {
            if let login {
                let challenge = "Digest realm=\"Camera\", nonce=\"n\(nonce)\", algorithm=MD5, qop=\"auth\""
                let sent = RTSPAuth.params(String((r.headers["authorization"] ?? "").dropFirst(6)))
                let uri = sent["uri"] ?? ""
                let expected = RTSPAuth.md5([RTSPAuth.md5("\(login.user):Camera:\(login.password)"), "n\(nonce)", sent["nc"] ?? "",
                                             sent["cnonce"] ?? "", "auth", RTSPAuth.md5("GET:\(uri)")].joined(separator: ":"))
                guard sent["username"] == login.user, uri.hasPrefix(r.path), sent["response"] == expected else {
                    return HTTPResponse(status: 401, headers: ["WWW-Authenticate": challenge])
                }
            }
            func reply(_ code: Int, _ text: String = "") -> HTTPResponse {
                HTTPResponse(status: 200, headers: ["Content-Type": "text/plain", "livescope-status": "\(code)"], body: Data(text.utf8))
            }
            if refusal != 0 { return reply(refusal) }
            switch r.path {
            case "/-wvhttp-01-/info.cgi":
                let s = status
                return reply(0, """
                c.1.pan:=\(s.pan)
                c.1.pan.min:=\(s.panRange.lowerBound)
                c.1.pan.max:=\(s.panRange.upperBound)
                c.1.pan.speed.min:=10
                c.1.pan.speed.max:=10000
                c.1.tilt:=\(s.tilt)
                c.1.tilt.min:=\(s.tiltRange.lowerBound)
                c.1.tilt.max:=\(s.tiltRange.upperBound)
                c.1.tilt.speed.min:=10
                c.1.tilt.speed.max:=10000
                c.1.zoom:=\(s.zoom)
                c.1.zoom.min:=30
                c.1.zoom.max:=\(s.widest)
                c.1.zoom.d:=\(s.tightest)
                c.1.zoom.speed.min:=0
                c.1.zoom.speed.max:=15
                \(picture.sorted { $0.key < $1.key }.map { "c.1.\($0.key):=\($0.value)" }.joined(separator: "\n"))
                """.replacingOccurrences(of: "\n", with: "\r\n"))
            case "/-wvhttp-01-/control.cgi":
                for (name, value) in r.query where !apply(name, value) { return reply(403) }
                // Directions last: their speeds may be in the same request.
                for axis in ["pan", "tilt", "zoom"] { if let v = r.query["c.1.\(axis)"] { go(axis, v) } }
                requests.append(r.query)
                return reply(0)
            default:
                return .notFound
            }
        }
    }

    /// Takes in speeds; false for a value a real one would refuse.
    private func apply(_ name: String, _ value: String) -> Bool {
        guard name.hasPrefix("c.1.") else { return false }
        let own = String(name.dropFirst(4))
        if own == "wb.value" {
            let n = value.split(separator: "-").compactMap { Int($0) }
            guard picture["wb"] == "manual", n.count == 2, n.allSatisfy({ (0...1023).contains($0) }) else { return false }
            picture[own] = value
            return true
        }
        if let allowed = picture[own + ".list"]?.split(separator: ",").map(String.init) {
            guard allowed.contains(value) else { return false }
            if ["wb", "exp"].contains(own), picture["shooting"] == "fullauto" { return false }
            if !own.hasSuffix("action") { picture[own] = value }
            return true
        }
        let parts = name.dropFirst(4).split(separator: ".").map(String.init)
        guard let axis = parts.first, ["pan", "tilt", "zoom"].contains(axis) else { return false }
        if parts.count == 1 {
            let words = ["pan": ["left", "right", "stop"], "tilt": ["up", "down", "stop"], "zoom": ["tele", "wide", "stop"]][axis]!
            guard let n = Int(value) else { return words.contains(value) }
            return (axis == "pan" ? status.panRange : axis == "tilt" ? status.tiltRange : 30...status.widest).contains(n)
        }
        if parts.count == 4 { return axis != "zoom" && parts[1] == "speed" && parts[2] == "mode" && value == "manual" }
        guard parts.count == 3, parts[1] == "speed", let n = Double(value),
              axis == "zoom" ? (0...15).contains(n) : (10...10000).contains(n) else { return false }
        speeds["\(axis).\(parts[2])"] = axis == "zoom" ? 100 + n * 100 : n
        return true
    }

    private func go(_ axis: String, _ value: String) {
        targets[axis] = nil
        going[axis] = 0
        let speed = speeds["\(axis).dir"] ?? 0
        switch value {
        case "stop": break
        case "right", "up", "wide": going[axis] = speed
        case "left", "down", "tele": going[axis] = -speed
        default: targets[axis] = Int(value)
        }
    }
}
