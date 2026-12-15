import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import VideoToolbox

/// The switcher's program output, coming into this Mac as a video input (for example a
/// Blackmagic DeckLink input, which macOS lists like a camera).
///
/// Spotter only watches. Some inputs give nothing, or refuse with an error, unless they're asked
/// the right way, so Spotter tries several ways one after another (`Attempt`), keeps the first
/// that gives a picture, and writes down what happened each time (`details`). A format that gives
/// no picture can't be giving another app one either, so changing it can't spoil anyone's picture.
///
/// With a `format` chosen in Setup ("1080i59.94"), Spotter asks for exactly that and nothing else.
public final class ProgramFeedSource: NSObject, VideoSource, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    public let inputName: String
    /// The format to ask for ("1080i59.94"), or empty to work it out.
    public let format: String
    public var onFrame: ((CVPixelBuffer) -> Void)?
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "spotter.program-feed")
    private let lock = NSLock()
    private var _status = "Not started"
    private var _live = false
    private var _details: [String] = []
    private var stopped = false
    private var lastFrameAt = Date.distantPast
    private var watchdog: Timer?
    private var errorObserver: NSObjectProtocol?

    // Touched only on `queue`.
    private struct Attempt { var format: AVCaptureDevice.Format; var ownLayout: Bool }
    private var device: AVCaptureDevice?
    private var originalFormat: AVCaptureDevice.Format?
    private var attempts: [Attempt] = []
    private var attemptIndex = -1
    private var attemptStartedAt = Date.distantPast
    private var gotPicture = false
    private var dropped = 0
    private var unreadable = 0
    private var runtimeError: String?
    private var restAfterAllFailedUntil = Date.distantPast
    private var transfer: VTPixelTransferSession?
    private var pool: CVPixelBufferPool?
    private let shrinkLock = NSLock()

    // Blackmagic's driver, tried first for DeckLink inputs (touched on `queue`, except the
    // picture counters, which the driver's own thread updates under `lock`).
    private enum DirectState { case notTried, running(since: Date), done }
    private var directState = DirectState.notTried
    private var direct: DeckLinkDirect?
    private var directError: String?
    private var directPictures = 0
    private var directNoSignalAt = Date.distantPast
    private var directLastAt = Date.distantPast
    private var driverNoted = false
    static let directWait: TimeInterval = 8

    static let width = 640, height = 360
    static let wait: TimeInterval = 5

    public init(inputName: String, format: String = "") {
        self.inputName = inputName
        self.format = format
        super.init()
    }

    public var status: String { lock.withLock { _status } }
    public var isLive: Bool { lock.withLock { _live } }
    /// What happened at each try, newest last, for the Setup page and the log.
    public var details: [String] { lock.withLock { _details } }

    /// The Mac's video inputs, by name.
    public static func availableInputs() -> [String] {
        let mac = devices().map(\.localizedName)
        let driver = DeckLinkDirect.inputNames().filter { d in
            !mac.contains { DeckLinkDirect.normalized($0) == DeckLinkDirect.normalized(d) }
        }
        return mac + driver
    }

    /// The formats this input offers, as people write them ("1080i59.94"), the usual ones first.
    public static func formatChoices(for inputName: String) -> [String] {
        if DeckLinkDirect.has(inputName) { return VideoFormatInfo.sorted(DeckLinkDirect.formats(inputName)) }
        guard let d = devices().first(where: { $0.localizedName == inputName }) else { return [] }
        return VideoFormatInfo.sorted(d.formats.map { info($0).label })
    }

    /// For tests: use a pretend DeckLink driver (scripts/fake-decklink.sh builds one).
    public static func useDeckLinkDriver(at path: String) { DeckLinkDirect.useDriver(at: path) }

    static func devices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.external, .builtInWideAngleCamera, .continuityCamera],
                                         mediaType: .video, position: .unspecified).devices
    }

    public func start() {
        lock.withLock { stopped = false }
        errorObserver = NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] n in
            let e = n.userInfo?[AVCaptureSessionErrorKey] as? NSError
            self?.queue.async { self?.runtimeError = e.map(Self.describe) ?? "unknown error" }
        }
        AVCaptureDevice.requestAccess(for: .video) { [weak self] ok in
            guard let self, !self.lock.withLock({ self.stopped }) else { return }
            guard ok else {
                self.set("Spotter isn't allowed to use this Mac's video inputs (System Settings → Privacy → Camera).", false)
                return
            }
            self.queue.async { self.check() }
        }
        DispatchQueue.main.async { [weak self] in
            self?.watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                self?.queue.async { self?.check() }
            }
        }
    }

    public func stop() {
        lock.withLock { stopped = true }
        DispatchQueue.main.async { [weak self] in self?.watchdog?.invalidate() }
        if let o = errorObserver { NotificationCenter.default.removeObserver(o) }
        queue.async { [weak self] in
            guard let self else { return }
            self.direct?.close()
            self.direct = nil
            self.session.stopRunning()
            if !self.gotPicture { self.restoreFormat() }
        }
        set("Stopped", false)
    }

    private func set(_ s: String, _ live: Bool) { lock.withLock { _status = s; _live = live } }
    private func note(_ s: String) { lock.withLock { _details.append(s); if _details.count > 40 { _details.removeFirst() } } }

    /// Once a second, on `queue`: start, move on to the next way of asking, or notice pictures stopping.
    private func check() {
        guard !lock.withLock({ stopped }) else { return }
        if direct != nil {
            checkDirect()
            return
        }
        if !driverNoted {
            driverNoted = true
            noteDriver()
        }
        if case .notTried = directState, attemptIndex < 0, Date() >= restAfterAllFailedUntil, DeckLinkDirect.has(inputName) {
            startDirect()
            return
        }
        guard let device = device ?? findDevice() else {
            if let e = directError {
                set(e.contains("another app") ? anotherAppStatus : "\(inputName): \(e). Trying again in a minute.", false)
            }
            directState = .notTried
            restAfterAllFailedUntil = Date().addingTimeInterval(60)
            return
        }
        let error = runtimeError
        runtimeError = nil
        if gotPicture {
            if let error {
                note("Stopped with an error while watching: \(error). Starting again.")
                begin(attemptIndex)
            } else if Date().timeIntervalSince(lock.withLock({ lastFrameAt })) > Self.wait {
                set("No picture from \(inputName). Is the switcher's output plugged in?", false)
            }
            return
        }
        if attemptIndex < 0 {
            if Date() < restAfterAllFailedUntil { return }
            prepare(device)
            if attempts.isEmpty {
                let offered = VideoFormatInfo.sorted(device.formats.map { Self.info($0).label }).joined(separator: ", ")
                note("\(inputName) doesn't offer \(format) (it offers: \(offered)).")
                set("\(inputName) doesn't offer \(format). Choose another format in Setup, or Automatic. Trying again in a minute.", false)
                directState = .notTried
                restAfterAllFailedUntil = Date().addingTimeInterval(60)
                return
            }
            begin(0)
            return
        }
        let waited = Date().timeIntervalSince(attemptStartedAt)
        if error == nil && waited < Self.wait { return }
        let a = attempts[attemptIndex]
        if let error {
            note("Try \(attemptIndex + 1) (\(Self.describe(a))): the input refused: \(error)")
        } else if unreadable > 0 {
            note("Try \(attemptIndex + 1) (\(Self.describe(a))): pictures came but Spotter couldn't read them")
        } else if dropped > 0 {
            note("Try \(attemptIndex + 1) (\(Self.describe(a))): pictures came but were dropped (\(dropped))")
        } else {
            note("Try \(attemptIndex + 1) (\(Self.describe(a))): no picture in \(Int(Self.wait)) seconds")
        }
        if attemptIndex + 1 < attempts.count {
            begin(attemptIndex + 1)
        } else {
            session.stopRunning()
            restoreFormat()
            attemptIndex = -1
            directState = .notTried
            restAfterAllFailedUntil = Date().addingTimeInterval(60)
            let refused = error != nil
            if let e = directError, e.contains("another app") {
                set(anotherAppStatus, false)
                note("Tried \(attempts.count + 1) ways with no picture. Trying again in a minute.")
                return
            }
            if refused {
                set("\(inputName) refused every way Spotter asked for its picture. Details are below; trying again in a minute.", false)
            } else if format.isEmpty {
                set("No picture from \(inputName) in any of its formats. Is the switcher's output plugged in? Trying again in a minute.", false)
            } else {
                set("No picture from \(inputName) as \(format). \(Self.wrongFormatHint) Trying again in a minute.", false)
            }
            note("Tried \(attempts.count) ways with no picture. Trying again in a minute.")
        }
    }

    // MARK: Blackmagic's driver

    static let wrongFormatHint = "If the switcher sends a different format, change Format in Setup or set it to Automatic."

    /// Once per start: what Blackmagic's driver is and lists, so a problem can be told apart from here.
    private func noteDriver() {
        let names = DeckLinkDirect.inputNames()
        if DeckLinkDirect.driverPresent {
            note("Blackmagic's driver (\(DeckLinkDirect.driverNote)) lists: \(names.isEmpty ? "no inputs" : names.joined(separator: ", ")).")
        } else if ["decklink", "ultrastudio", "blackmagic"].contains(where: inputName.lowercased().contains) {
            note("Blackmagic's driver: \(DeckLinkDirect.driverNote).")
        }
    }

    private func startDirect() {
        var ask: String?
        if !format.isEmpty {
            let offered = DeckLinkDirect.formats(inputName)
            guard let match = VideoFormatInfo.nearest(format, in: offered) else {
                let e = "it has no \(format) format (it has: \(VideoFormatInfo.sorted(offered).joined(separator: ", ")))"
                directError = e
                directState = .done
                note("Through Blackmagic's driver: \(e)")
                return
            }
            ask = match
        }
        let d = DeckLinkDirect()
        d.onFrame = { [weak self] pb, noSignal in self?.directFrame(pb, noSignal) }
        d.onNote = { [weak self] m in self?.note("Blackmagic's driver: \(m)") }
        lock.withLock { directPictures = 0; directNoSignalAt = .distantPast }
        if let e = d.open(inputName, format: ask) {
            directError = e
            directState = .done
            note("Through Blackmagic's driver: \(e)")
            return
        }
        directError = nil
        direct = d
        directState = .running(since: Date())
        set("Asking \(inputName) for its picture\(format.isEmpty ? "" : " as \(format)") through Blackmagic's driver…", false)
    }

    private var anotherAppStatus: String {
        "Another app is using \(inputName), and Blackmagic's driver lets only one app at a time read an input. "
            + "Give Spotter its own input (a spare switcher output into a free DeckLink input), or stop the other app using this one. "
            + "Trying again in a minute."
    }

    private var noSignalStatus: String {
        format.isEmpty
            ? "Blackmagic's driver says nothing is coming into \(inputName). Is the switcher's output plugged in?"
            : "Blackmagic's driver gets no picture from \(inputName) as \(format). \(Self.wrongFormatHint)"
    }

    private func checkDirect() {
        let (pictures, noSignalAt) = lock.withLock { (directPictures, directNoSignalAt) }
        let noSignal = Date().timeIntervalSince(noSignalAt) < 2
        if gotPicture {
            if noSignal {
                set(noSignalStatus, false)
            } else if Date().timeIntervalSince(lock.withLock({ lastFrameAt })) > Self.wait {
                set("No picture from \(inputName). Is the switcher's output plugged in?", false)
            } else if !isLive {
                set("Watching \(inputName) through Blackmagic's driver", true)
            }
            return
        }
        if pictures > 0 {
            gotPicture = true
            note("Picture coming in through Blackmagic's driver.")
            set("Watching \(inputName) through Blackmagic's driver", true)
            return
        }
        if noSignal {
            set(noSignalStatus, false)
            return
        }
        guard case .running(let since) = directState, Date().timeIntervalSince(since) >= Self.directWait else { return }
        note("Through Blackmagic's driver: no picture in \(Int(Self.directWait)) seconds")
        direct?.close()
        direct = nil
        directState = .done
    }

    /// On the driver's own thread. The picture is only valid during this call.
    private func directFrame(_ pb: CVPixelBuffer, _ noSignal: Bool) {
        let now = Date()
        let skip = lock.withLock { () -> Bool in
            if noSignal { directNoSignalAt = now; return true }
            if now.timeIntervalSince(directLastAt) < 0.1 { return true }
            directLastAt = now
            return false
        }
        if skip { return }
        guard let small = shrink(pb) else { return }
        lock.withLock { lastFrameAt = now; directPictures += 1 }
        onFrame?(small)
    }

    // MARK: macOS's webcam system

    private func findDevice() -> AVCaptureDevice? {
        guard let d = Self.devices().first(where: { $0.localizedName == inputName }) else {
            set("Can't find \(inputName.isEmpty ? "the video input" : inputName) on this Mac.", false)
            return nil
        }
        device = d
        originalFormat = d.activeFormat
        let list = d.formats.map { "\(Self.info($0).label) \(Self.layout($0))" }
        note("\(inputName) offers: \(list.joined(separator: ", ")). It's set to \(Self.info(d.activeFormat).label) \(Self.layout(d.activeFormat)).")
        return d
    }

    /// The ways to ask, most likely to work first: the input's own format and picture layout,
    /// then the same format shrunk by macOS, then its other formats nearest 1080i59.94.
    /// With a chosen format: only that format (each picture layout the input lists it in).
    private func prepare(_ device: AVCaptureDevice) {
        if !format.isEmpty {
            let matching = device.formats.filter { Self.info($0).matches(format) }
            attempts = matching.map { Attempt(format: $0, ownLayout: true) }
                + matching.prefix(1).map { Attempt(format: $0, ownLayout: false) }
            return
        }
        let current = originalFormat ?? device.activeFormat
        let others = VideoFormatInfo.tryOrder(device.formats.map(Self.info), current: device.formats.firstIndex(of: current))
            .map { device.formats[$0] }
        attempts = [Attempt(format: current, ownLayout: true), Attempt(format: current, ownLayout: false)]
            + others.map { Attempt(format: $0, ownLayout: true) }
    }

    private func begin(_ i: Int) {
        guard let device else { return }
        attemptIndex = i
        attemptStartedAt = Date()
        dropped = 0
        unreadable = 0
        let a = attempts[i]
        session.stopRunning()
        session.beginConfiguration()
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else { throw Refusal("the Mac wouldn't add it to a capture session") }
            session.addInput(input)
            // Adding the input can change its format; set the one this try is for.
            if device.activeFormat != a.format {
                try device.lockForConfiguration()
                device.activeFormat = a.format
                device.unlockForConfiguration()
            }
            let output = AVCaptureVideoDataOutput()
            // An empty dictionary means "as the input makes them": Spotter shrinks them itself.
            output.videoSettings = a.ownLayout ? [:] : [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Self.width, kCVPixelBufferHeightKey as String: Self.height]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(output) else { throw Refusal("the Mac wouldn't let Spotter take pictures from it") }
            session.addOutput(output)
            session.commitConfiguration()
        } catch {
            session.commitConfiguration()
            runtimeError = Self.describe(error as NSError)
            return
        }
        session.startRunning()
        set("Asking \(inputName) for its picture (try \(i + 1) of \(attempts.count): \(Self.describe(a)))…", false)
    }

    private func restoreFormat() {
        guard let device, let originalFormat, device.activeFormat != originalFormat,
              (try? device.lockForConfiguration()) != nil else { return }
        device.activeFormat = originalFormat
        device.unlockForConfiguration()
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        guard let small = shrink(pb) else { unreadable += 1; return }
        lock.withLock { lastFrameAt = Date() }
        if !gotPicture {
            gotPicture = true
            let a = attempts.indices.contains(attemptIndex) ? attempts[attemptIndex] : nil
            note("Picture coming in\(a.map { " (\(Self.describe($0)))" } ?? "").")
            set("Watching \(inputName)", true)
        } else if !isLive {
            set("Watching \(inputName)", true)
        }
        onFrame?(small)
    }

    public func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        dropped += 1
    }

    /// Any picture layout the input sends, as a small BGRA picture.
    private func shrink(_ pb: CVPixelBuffer) -> CVPixelBuffer? {
        shrinkLock.lock()
        defer { shrinkLock.unlock() }
        if CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA,
           CVPixelBufferGetWidth(pb) == Self.width, CVPixelBufferGetHeight(pb) == Self.height { return pb }
        if transfer == nil {
            VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
            if let t = transfer { VTSessionSetProperty(t, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Letterbox) }
        }
        if pool == nil {
            let attrs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                        kCVPixelBufferWidthKey as String: Self.width, kCVPixelBufferHeightKey as String: Self.height,
                                        kCVPixelBufferIOSurfacePropertiesKey as String: [:]]
            CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
        }
        guard let transfer, let pool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let out, VTPixelTransferSessionTransferImage(transfer, from: pb, to: out) == noErr else { return nil }
        return out
    }

    private struct Refusal: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    private static func describe(_ a: Attempt) -> String {
        "\(info(a.format).label) \(layout(a.format)), \(a.ownLayout ? "its own picture layout" : "shrunk by macOS")"
    }

    /// An error with its codes, so a vague "couldn't be completed" can still be looked up.
    static func describe(_ e: NSError) -> String {
        var s = "\(e.localizedDescription) [\(e.domain) \(e.code)"
        if let u = e.userInfo[NSUnderlyingErrorKey] as? NSError { s += ", from \(u.domain) \(u.code)" }
        if let r = e.localizedFailureReason { s += ": \(r)" }
        return s + "]"
    }

    /// The picture layout's four-letter code, e.g. "2vuy" or "v210".
    static func layout(_ f: AVCaptureDevice.Format) -> String {
        let c = CMFormatDescriptionGetMediaSubType(f.formatDescription)
        let chars = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((c >> $0) & 0xff))) }
        return "(" + String(chars).trimmingCharacters(in: .whitespaces) + ")"
    }

    static func info(_ f: AVCaptureDevice.Format) -> VideoFormatInfo {
        let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        let fields = CMFormatDescriptionGetExtension(f.formatDescription, extensionKey: kCMFormatDescriptionExtension_FieldCount) as? Int
        let rate = f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
        return VideoFormatInfo(width: Int(d.width), height: Int(d.height), maxRate: rate, interlaced: fields == 2)
    }
}

/// What Spotter needs to know about one of an input's video formats.
struct VideoFormatInfo: Equatable {
    var width: Int
    var height: Int
    var maxRate: Double
    var interlaced: Bool

    /// Pictures (or fields, when interlaced) a second, as people write it: "1080i59.94".
    var label: String {
        let r = interlaced && maxRate < 31 ? maxRate * 2 : maxRate
        let rs = abs(r - r.rounded()) < 0.005 ? String(Int(r.rounded())) : String(format: "%.2f", r)
        return "\(height)\(interlaced ? "i" : "p")\(rs)"
    }

    /// The rate as written in the label (fields a second when interlaced).
    var labelRate: Double { interlaced && maxRate < 31 ? maxRate * 2 : maxRate }

    /// "1080i59.94" taken apart.
    static func parse(_ label: String) -> (height: Int, interlaced: Bool, rate: Double)? {
        guard let scan = label.firstIndex(where: { $0 == "i" || $0 == "p" }),
              let height = Int(label[..<scan]), let rate = Double(label[label.index(after: scan)...]) else { return nil }
        return (height, label[scan] == "i", rate)
    }

    /// Whether two labels mean the same format. macOS rounds 59.94 to 60, so rates within half count.
    static func same(_ a: String, _ b: String) -> Bool {
        guard let x = parse(a), let y = parse(b) else { return a == b }
        return x.height == y.height && x.interlaced == y.interlaced && abs(x.rate - y.rate) < 0.5
    }

    func matches(_ label: String) -> Bool { Self.same(self.label, label) }

    /// The offered label that means `wanted`: the exact one if it's there, else the nearest rate.
    static func nearest(_ wanted: String, in offered: [String]) -> String? {
        if offered.contains(wanted) { return wanted }
        guard let w = parse(wanted) else { return nil }
        return offered.filter { same($0, wanted) }
            .min { abs((parse($0)?.rate ?? 0) - w.rate) < abs((parse($1)?.rate ?? 0) - w.rate) }
    }

    /// For a menu: no repeats, 1080 first, then 720, then the rest; faster rates first.
    static func sorted(_ labels: [String]) -> [String] {
        func key(_ l: String) -> (Int, Int, Double, Int) {
            guard let p = parse(l) else { return (9, 0, 0, 0) }
            let rank = p.height == 1080 ? 0 : p.height == 720 ? 1 : 2
            return (rank, -p.height, -p.rate, p.interlaced ? 0 : 1)
        }
        var seen = Set<String>()
        return labels.filter { seen.insert($0).inserted }.sorted { key($0) < key($1) }
    }

    /// Church video in the US is 1080i59.94 almost everywhere, so formats nearest that come first.
    /// The current format (already tried) is left out.
    static func tryOrder(_ formats: [VideoFormatInfo], current: Int?) -> [Int] {
        func ntsc(_ r: Double) -> Bool { abs(r - 29.97) < 0.1 || abs(r - 59.94) < 0.1 }
        func score(_ f: VideoFormatInfo) -> Int {
            var s = 0
            if f.height == 1080 { s += 8 }
            if f.width == 1920 { s += 4 }
            if ntsc(f.maxRate) { s += 2 }
            if f.interlaced { s += 1 }
            return s
        }
        var seen: [VideoFormatInfo] = []
        return formats.indices
            .filter { $0 != current }
            .sorted { (score(formats[$0]), -$0) > (score(formats[$1]), -$1) }
            .filter { i in
                // The same format listed twice (different pixel layouts) only needs one try.
                if seen.contains(formats[i]) || (current.map { formats[$0] == formats[i] } ?? false) { return false }
                seen.append(formats[i]); return true
            }
    }
}

public extension Thumb {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// A tiny grey copy of a picture.
    init?(_ frame: CVPixelBuffer) {
        self.init(CIImage(cvPixelBuffer: frame))
    }

    init?(_ image: CIImage) {
        let e = image.extent
        guard e.width > 0, e.height > 0 else { return nil }
        let w = Self.width, h = Self.height
        let scaled = image
            .transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(w) / e.width, y: CGFloat(h) / e.height))
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        Self.context.render(scaled, toBitmap: &bytes, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                            format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        // RGBA rows come out top row first.
        var luma = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            luma[i] = (0.299 * Float(bytes[i * 4]) + 0.587 * Float(bytes[i * 4 + 1]) + 0.114 * Float(bytes[i * 4 + 2])) / 255
        }
        self.init(luma: luma)
    }
}
