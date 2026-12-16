import CoreGraphics
import Foundation

/// A pretend pan/tilt/zoom head that works by cropping a wider picture.
/// Used for the practice camera (this Mac's webcam) and by the camera simulator.
/// It behaves like a real head: it has a top speed, eases through VISCA-style speed
/// steps, and can glide to a saved position.
public final class VirtualPTZ: PTZControl, @unchecked Sendable {
    /// Crop centre in source coordinates (0...1, top-left origin).
    private var cx = 0.5, cy = 0.5
    /// Magnification relative to the whole source picture.
    private var zoomFactor: Double
    /// The widest view shows 1/wideFactor of the source, leaving room to pan and tilt.
    public let wideFactor: Double
    /// Optical-style zoom range on top of the widest view.
    public let maxZoomFactor: Double
    /// Fraction of the source width the head can cross per second at full speed.
    public let maxPanRate: Double
    private var panSpeed = 0.0, tiltSpeed = 0.0, zoomSpeed = 0.0
    private var glide: (target: PTZPosition, speed: Double)?
    /// Color, brightness and focus, pretended too.
    public let picture = PretendPicture()
    private let lock = NSLock()
    public private(set) var commandCount = 0

    public init(wideFactor: Double = 1.0, maxZoomFactor: Double = 4.0, maxPanRate: Double = 0.5) {
        self.wideFactor = max(1, wideFactor)
        self.zoomFactor = max(1, wideFactor)
        self.maxZoomFactor = maxZoomFactor
        self.maxPanRate = maxPanRate
    }

    public func drive(pan: Double, tilt: Double) async { setDrive(pan: pan, tilt: tilt) }
    public func zoom(speed: Double) async { setZoom(speed: speed) }
    public func stopAll() async { halt() }
    public func move(to position: PTZPosition, speed: Double) async { glide(to: position, speed: speed) }
    public func driveLevels(pan: Int, tilt: Int, zoom: Int) async { setLevels(pan: pan, tilt: tilt, zoom: zoom) }

    /// Speed steps like a real head's, scaled to this pretend head (1/24 of top speed per step).
    public var profile: CameraProfile {
        let panUnits = maxPanRate * 2 * Double(Visca.panLimit) / 24
        let tiltUnits = maxPanRate * 2 * Double(Visca.tiltMax) / 24
        let zoomUnits = 1.2 / log(maxZoomFactor) * Double(Visca.zoomMax) / 8
        return CameraProfile(pan: (1...14).map { Double($0) * panUnits },
                             tilt: (1...14).map { Double($0) * tiltUnits },
                             zoom: (1...4).map { Double($0) * zoomUnits })
    }

    // Synchronous versions, for the simulator.

    public func setDrive(pan: Double, tilt: Double) {
        lock.withLock {
            if glide != nil { glide = nil }
            panSpeed = Self.quantise(pan)
            tiltSpeed = Self.quantise(tilt)
            commandCount += 1
        }
    }

    public func setLevels(pan: Int, tilt: Int, zoom: Int) {
        lock.withLock {
            glide = nil
            panSpeed = Double(max(-24, min(24, pan))) / 24
            tiltSpeed = Double(max(-24, min(24, tilt))) / 24
            zoomSpeed = Double(max(-8, min(8, zoom))) / 8
            commandCount += 1
        }
    }

    public func setZoom(speed: Double) {
        lock.withLock {
            zoomSpeed = abs(speed) < 0.02 ? 0 : Double(viscaZoomSpeed(speed) + 1) / 8 * (speed < 0 ? -1 : 1)
            commandCount += 1
        }
    }

    public func halt() {
        lock.withLock { panSpeed = 0; tiltSpeed = 0; zoomSpeed = 0; glide = nil; commandCount += 1 }
    }

    public func glide(to position: PTZPosition, speed: Double) {
        lock.withLock { glide = (position, max(0.05, speed)); panSpeed = 0; tiltSpeed = 0; zoomSpeed = 0; commandCount += 1 }
    }

    /// Glide pan/tilt only, keeping any zoom glide already under way (VISCA sends them separately).
    public func glidePanTilt(pan: Int, tilt: Int, speed: Double) {
        lock.withLock {
            let base = glide?.target ?? Self.encode(cx: cx, cy: cy, zoomFactor: zoomFactor / wideFactor, maxZoom: maxZoomFactor)
            glide = (PTZPosition(pan: pan, tilt: tilt, zoom: base.zoom), max(0.05, speed))
            panSpeed = 0; tiltSpeed = 0
            commandCount += 1
        }
    }

    /// Glide zoom only, keeping any pan/tilt glide already under way.
    public func glideZoom(_ zoom: Int, speed: Double) {
        lock.withLock {
            let base = glide?.target ?? Self.encode(cx: cx, cy: cy, zoomFactor: zoomFactor / wideFactor, maxZoom: maxZoomFactor)
            glide = (PTZPosition(pan: base.pan, tilt: base.tilt, zoom: zoom), max(glide?.speed ?? 0.05, speed))
            zoomSpeed = 0
            commandCount += 1
        }
    }

    public func currentPosition() async -> PTZPosition? { position }

    public var position: PTZPosition {
        lock.withLock { Self.encode(cx: cx, cy: cy, zoomFactor: zoomFactor / wideFactor, maxZoom: maxZoomFactor) }
    }

    public func fieldOfViewFraction(zoom: Int) -> Double {
        1.0 / Self.decodeZoom(zoom, maxZoom: maxZoomFactor)
    }

    /// The source picture is `wideFactor` widest-pictures across.
    public func stageX(pan: Int) -> Double {
        (0.5 + Double(pan) / (2 * Double(Visca.panLimit))) * wideFactor
    }

    /// Directly set the head (used by the simulator when a VISCA absolute move arrives instantly).
    public func set(_ p: PTZPosition) {
        lock.withLock {
            let d = Self.decode(p, maxZoom: maxZoomFactor)
            cx = d.cx; cy = d.cy; zoomFactor = d.zoom * wideFactor
            clamp()
        }
    }

    /// Moves time forward.
    public func advance(_ dt: Double) {
        picture.advance(dt)
        lock.withLock {
            if let g = glide {
                var t = Self.decode(g.target, maxZoom: maxZoomFactor)
                t.zoom *= wideFactor
                let step = maxPanRate * g.speed * dt
                cx += max(-step, min(step, t.cx - cx))
                cy += max(-step, min(step, t.cy - cy))
                let zStep = 1.5 * g.speed * dt
                let lz = log(zoomFactor), lt = log(t.zoom)
                zoomFactor = exp(lz + max(-zStep, min(zStep, lt - lz)))
                if abs(t.cx - cx) < 1e-4, abs(t.cy - cy) < 1e-4, abs(lt - log(zoomFactor)) < 1e-4 { glide = nil }
            } else {
                // Angular speed is the same at any zoom, like a real head.
                cx += panSpeed * maxPanRate * dt
                cy -= tiltSpeed * maxPanRate * dt
                zoomFactor *= exp(zoomSpeed * 1.2 * dt)
            }
            clamp()
        }
    }

    /// The part of the source picture the camera sees (normalised, top-left origin).
    public var cropRect: CGRect {
        lock.withLock {
            let w = 1 / zoomFactor, h = 1 / zoomFactor
            return CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
        }
    }

    public var isMoving: Bool {
        lock.withLock { glide != nil || panSpeed != 0 || tiltSpeed != 0 || zoomSpeed != 0 }
    }

    private func clamp() {
        zoomFactor = max(wideFactor, min(wideFactor * maxZoomFactor, zoomFactor))
        let half = 0.5 / zoomFactor
        cx = max(half, min(1 - half, cx))
        cy = max(half, min(1 - half, cy))
    }

    /// Mimics the speed steps of a real camera so practice feels like the real thing.
    static func quantise(_ v: Double) -> Double {
        if abs(v) < 0.02 { return 0 }
        return Double(viscaSpeed(v, max: 24)) / 24 * (v < 0 ? -1 : 1)
    }

    static func encode(cx: Double, cy: Double, zoomFactor: Double, maxZoom: Double) -> PTZPosition {
        PTZPosition(pan: Int(((cx - 0.5) * 2 * Double(Visca.panLimit)).rounded()),
                    tilt: Int(((0.5 - cy) * 2 * Double(Visca.tiltMax)).rounded()),
                    zoom: Int((log(zoomFactor) / log(maxZoom) * Double(Visca.zoomMax)).rounded()))
    }

    static func decode(_ p: PTZPosition, maxZoom: Double) -> (cx: Double, cy: Double, zoom: Double) {
        (0.5 + Double(p.pan) / (2 * Double(Visca.panLimit)),
         0.5 - Double(p.tilt) / (2 * Double(Visca.tiltMax)),
         decodeZoom(p.zoom, maxZoom: maxZoom))
    }

    static func decodeZoom(_ z: Int, maxZoom: Double) -> Double {
        exp(Double(max(0, min(Visca.zoomMax, z))) / Double(Visca.zoomMax) * log(maxZoom))
    }
}
