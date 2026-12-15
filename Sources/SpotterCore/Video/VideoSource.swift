import CoreVideo
import Foundation

/// Something that produces camera pictures.
public protocol VideoSource: AnyObject {
    /// Called on a background queue for every new picture.
    var onFrame: ((CVPixelBuffer) -> Void)? { get set }
    /// A short plain-language status, e.g. "Live" or "Can't reach the camera".
    var status: String { get }
    var isLive: Bool { get }
    func start()
    func stop()
}

/// Plays a camera's RTSP stream, decoding it, and reconnects on its own if it drops.
public final class RTSPVideoSource: VideoSource, @unchecked Sendable {
    public let url: RTSPURL
    public var onFrame: ((CVPixelBuffer) -> Void)?
    private let lock = NSLock()
    private var _status = "Not started"
    private var _isLive = false
    private var running = false
    private var client: RTSPClient?
    private var decoder: VideoDecoder?
    private var firstTimestamp: UInt32?
    private var lastFrameAt = Date.distantPast
    private var watchdog: Task<Void, Never>?

    public init(url: RTSPURL) { self.url = url }

    public var status: String { lock.withLock { _status } }
    public var isLive: Bool { lock.withLock { _isLive } }

    public func start() {
        let already: Bool = lock.withLock { let r = running; running = true; return r }
        guard !already else { return }
        watchdog = Task { [weak self] in await self?.runLoop() }
    }

    public func stop() {
        lock.withLock { running = false; _isLive = false; _status = "Stopped" }
        watchdog?.cancel()
        client?.stop()
    }

    private func setStatus(_ s: String, live: Bool) { lock.withLock { _status = s; _isLive = live } }

    private func runLoop() async {
        var delay: UInt64 = 1
        while lock.withLock({ running }) && !Task.isCancelled {
            setStatus("Connecting to video…", live: false)
            let c = RTSPClient(url: url)
            let closed = AsyncFlag()
            c.onClose = { _ in closed.set() }
            c.onAccessUnit = { [weak self] au, video in self?.deliver(au, video) }
            lock.withLock { client = c; decoder = nil; firstTimestamp = nil; lastFrameAt = Date() }
            do {
                try await c.play()
                setStatus("Waiting for the first picture…", live: false)
                delay = 1
                // Stay here until the connection closes or pictures stop arriving.
                while lock.withLock({ running }) && !Task.isCancelled && !closed.isSet {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    let quiet = Date().timeIntervalSince(lock.withLock { lastFrameAt })
                    if quiet > 6 { setStatus("Video stopped; reconnecting…", live: false); break }
                }
                c.stop()
            } catch {
                c.stop()
                setStatus((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, live: false)
            }
            guard lock.withLock({ running }) && !Task.isCancelled else { break }
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            delay = min(delay * 2, 10)
        }
    }

    private func deliver(_ au: AccessUnit, _ video: SDPVideo) {
        let d: VideoDecoder = lock.withLock {
            if let decoder { return decoder }
            let nd = VideoDecoder(codec: video.codec, parameterSets: video.parameterSets)
            nd.onFrame = { [weak self] image, _ in
                guard let self else { return }
                self.lock.withLock { self.lastFrameAt = Date(); self._isLive = true; self._status = "Live" }
                self.onFrame?(image)
            }
            decoder = nd
            return nd
        }
        let first: UInt32 = lock.withLock {
            if firstTimestamp == nil { firstTimestamp = au.timestamp }
            return firstTimestamp!
        }
        d.decode(au, seconds: Double(au.timestamp &- first) / 90000)
    }
}

/// A flag that can be set from any thread.
final class AsyncFlag: @unchecked Sendable {
    private var value = false
    private let lock = NSLock()
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

/// Works out which RTSP address a camera serves, trying the paths Marshall uses.
public enum StreamFinder {
    /// Smaller H.264 streams first: they are plenty for following people and cheap to decode.
    public static func candidates(host: String) -> [String] {
        [
            "rtsp://\(host):8557/h264",   // Marshall CV630-IP family, stream 2 (1080p H.264)
            "rtsp://\(host):554/live/av1", // Marshall CV605 family, sub stream
            "rtsp://\(host):554/live/av0", // Marshall CV605 family, main stream
            "rtsp://\(host):8556/h264",   // CV630-IP stream 3 (640x360)
            "rtsp://\(host):8554/hevc",   // CV630-IP main (4K H.265)
            "rtsp://\(host):554/1",
            "rtsp://\(host):554/2",
            "rtsp://\(host):554/stream1",
        ]
    }

    public static let defaultLogins: [(String, String)] = [("admin", "9999"), ("admin", "admin")]

    public struct Found: Sendable, Equatable {
        public var url: String
        public var user: String?
        public var password: String?
        public var codec: VideoCodec
    }

    /// Tries each address (and the factory logins, unless a login is given). Returns the first that works.
    public static func find(host: String, user: String?, password: String?) async -> Result<Found, RTSPError> {
        let logins: [(String?, String?)] = (user?.isEmpty == false) ? [(user, password)] : defaultLogins.map { ($0.0, $0.1) }
        var lastError = RTSPError.cannotConnect("no answer")
        for candidate in candidates(host: host) {
            for (u, p) in logins {
                guard let url = RTSPURL(candidate, user: u, password: p) else { continue }
                do {
                    let v = try await RTSPClient(url: url).describeOnly(timeout: 2)
                    return .success(Found(url: candidate, user: u, password: p, codec: v.codec))
                } catch let e as RTSPError {
                    lastError = e
                    if case .cannotConnect = e { break }  // port closed: other logins won't help
                } catch {
                    break
                }
            }
        }
        return .failure(lastError)
    }
}
