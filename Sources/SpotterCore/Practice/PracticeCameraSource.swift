import AVFoundation
import CoreImage
import CoreVideo
import Foundation

/// The practice camera: this Mac's own webcam, with a pretend pan/tilt/zoom made by
/// cropping. Lets someone try following at home by walking around in front of the Mac.
public final class PracticeCameraSource: NSObject, VideoSource, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    public let head: VirtualPTZ
    public var onFrame: ((CVPixelBuffer) -> Void)?
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "spotter.practice")
    private let renderer = FrameCropper(width: 1280, height: 720)
    private var lastTime: Double?
    private let lock = NSLock()
    private var _status = "Not started"
    private var _live = false
    private var stopped = false

    public init(head: VirtualPTZ) {
        self.head = head
        super.init()
    }

    public var status: String { lock.withLock { _status } }
    public var isLive: Bool { lock.withLock { _live } }

    public func start() {
        lock.withLock { stopped = false }
        // For testing: a still picture instead of the webcam (e.g. a stage, for the room survey).
        if let path = ProcessInfo.processInfo.environment["SPOTTER_PRACTICE_PICTURE"], let image = CIImage(contentsOf: URL(fileURLWithPath: path)) {
            showPicture(image)
            return
        }
        AVCaptureDevice.requestAccess(for: .video) { [weak self] ok in
            guard let self else { return }
            guard !self.lock.withLock({ self.stopped }) else { return }
            guard ok else { self.set("Spotter isn't allowed to use this Mac's camera (System Settings → Privacy → Camera).", false); return }
            self.queue.async { self.configure() }
        }
    }

    public func stop() {
        lock.withLock { stopped = true }
        queue.async { [weak self] in self?.session.stopRunning() }
        set("Stopped", false)
    }

    private func set(_ s: String, _ live: Bool) { lock.withLock { _status = s; _live = live } }

    private func showPicture(_ image: CIImage) {
        queue.async { [weak self] in
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Practice picture")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            var last = ProcessInfo.processInfo.systemUptime
            while let self, !self.lock.withLock({ self.stopped }) {
                let now = ProcessInfo.processInfo.systemUptime
                self.head.advance(min(0.2, now - last))
                last = now
                if let out = self.renderer.crop(self.head.picture.shown(image), to: self.head.cropRect) {
                    self.set("Live (practice picture)", true)
                    self.onFrame?(out)
                }
                Thread.sleep(forTimeInterval: 1.0 / 15)
            }
        }
    }

    private func configure() {
        guard !lock.withLock({ stopped }) else { return }
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else {
            set("This Mac has no camera to practise with.", false)
            return
        }
        session.beginConfiguration()
        session.sessionPreset = session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high
        if session.canAddInput(input) { session.addInput(input) }
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        session.startRunning()
        set("Starting this Mac's camera…", false)
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let t = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        let dt = lastTime.map { max(0, min(0.2, t - $0)) } ?? 0
        lastTime = t
        head.advance(dt)
        // Mirror so it feels like a mirror to the person practising.
        guard let out = renderer.crop(head.picture.shown(CIImage(cvPixelBuffer: pb)), to: head.cropRect, mirror: true) else { return }
        set("Live (practice camera)", true)
        onFrame?(out)
    }
}

/// Crops and scales a picture into a fixed-size BGRA buffer, using the GPU.
public final class FrameCropper: @unchecked Sendable {
    public let width: Int, height: Int
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var pool: CVPixelBufferPool?

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
        let attrs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                                      kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                                      kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
    }

    /// `rect` is normalised with a top-left origin.
    public func crop(_ src: CVPixelBuffer, to rect: CGRect, mirror: Bool = false) -> CVPixelBuffer? {
        let image = CIImage(cvPixelBuffer: src)
        return crop(image, to: rect, mirror: mirror)
    }

    public func crop(_ image: CIImage, to rect: CGRect, mirror: Bool = false) -> CVPixelBuffer? {
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let out else { return nil }
        let e = image.extent
        var r = rect
        if mirror { r.origin.x = 1 - rect.maxX }
        // CoreImage has a bottom-left origin.
        let cropRect = CGRect(x: e.minX + r.minX * e.width, y: e.minY + (1 - r.maxY) * e.height,
                              width: r.width * e.width, height: r.height * e.height)
        var img = image.cropped(to: cropRect)
            .transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(width) / cropRect.width, y: CGFloat(height) / cropRect.height))
        if mirror {
            img = img.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -CGFloat(width), y: 0))
        }
        context.render(img, to: out)
        return out
    }
}
