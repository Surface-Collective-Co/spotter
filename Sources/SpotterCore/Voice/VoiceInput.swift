@preconcurrency import AVFoundation
import Foundation
import Speech

/// Hears one sound input (a comms bodypack into a USB adapter or the Mac's jack) and turns it into
/// words, on this Mac only. Nothing is recorded, saved or sent anywhere.
///
/// It listens to the chosen input itself, so the Mac's own sound settings stay as they are.
public final class VoiceInput: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    public struct Device: Identifiable, Hashable, Sendable {
        public var id: String
        public var name: String
        public init(id: String, name: String) { self.id = id; self.name = name }
    }

    public enum Event: Sendable {
        /// The recognizer's newest guess for one stretch of listening. A new `stretch` starts afresh.
        case heard(stretch: Int, text: String, isFinal: Bool)
        /// How loud the input is, in decibels (0 is as loud as it goes).
        case level(Double)
        case problem(String)
        case listening
    }

    /// Below this the input is as good as silent.
    public static let silence = -50.0
    /// A stretch is started afresh after this long, at a quiet moment.
    static let stretchLength = 45.0

    public static func devices() -> [Device] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.map { Device(id: $0.uniqueID, name: $0.localizedName) }
    }

    private let onEvent: @Sendable (Event) -> Void
    private let queue = DispatchQueue(label: "spotter.voice")
    private var session: AVCaptureSession?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var stretch = 0
    private var stretchStarted = 0.0
    private var lastLoud = 0.0
    private var lastText = ""
    private var textChangedAt = 0.0
    private var failing = false
    private var hints: [String] = []
    private var running = false
    private var filePlayer: Task<Void, Never>?
    private var lastLevelSent = 0.0
    private var recentRestarts: [Double] = []

    public init(onEvent: @escaping @Sendable (Event) -> Void) {
        self.onEvent = onEvent
    }

    deinit { session?.stopRunning() }

    /// Whether Spotter may listen and turn speech into words. Asks the first time.
    public static func requestPermission(needsMicrophone: Bool) async -> String? {
        let speech = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        guard speech == .authorized else {
            return "Spotter isn't allowed to recognize speech. Allow it in System Settings → Privacy & Security → Speech Recognition."
        }
        guard needsMicrophone else { return nil }
        let mic = await AVCaptureDevice.requestAccess(for: .audio)
        return mic ? nil : "Spotter isn't allowed to listen to sound inputs. Allow it in System Settings → Privacy & Security → Microphone."
    }

    /// Starts listening to this input (its unique id), or to a sound file played as if live (for tests).
    public func start(deviceID: String, file: URL? = nil, hints: [String]) {
        queue.async { [self] in
            stopHere()
            self.hints = Array(hints.prefix(100))
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")) else {
                onEvent(.problem("This Mac can't recognize English speech.")); return
            }
            guard recognizer.supportsOnDeviceRecognition else {
                onEvent(.problem("This Mac can't recognize speech by itself, and Spotter never sends sound away. "
                                 + "Check System Settings → Keyboard → Dictation, then try again."))
                return
            }
            self.recognizer = recognizer
            running = true
            startStretch()
            if let file {
                playFile(file)
            } else {
                guard let device = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio,
                                                                    position: .unspecified).devices.first(where: { $0.uniqueID == deviceID })
                else {
                    running = false
                    onEvent(.problem("That sound input isn't plugged in. Choose it again in Setup → Director's voice."))
                    return
                }
                do {
                    let s = AVCaptureSession()
                    let input = try AVCaptureDeviceInput(device: device)
                    let output = AVCaptureAudioDataOutput()
                    guard s.canAddInput(input), s.canAddOutput(output) else { throw VoiceError.cantUse }
                    s.addInput(input)
                    s.addOutput(output)
                    output.setSampleBufferDelegate(self, queue: queue)
                    s.startRunning()
                    session = s
                } catch {
                    running = false
                    onEvent(.problem("Spotter couldn't listen to \(device.localizedName)."))
                    return
                }
            }
            onEvent(.listening)
        }
    }

    public func updateHints(_ hints: [String]) {
        queue.async { [self] in self.hints = Array(hints.prefix(100)) }
    }

    public func stop() { queue.async { [self] in stopHere() } }

    enum VoiceError: Error { case cantUse }

    private func stopHere() {
        running = false
        filePlayer?.cancel()
        filePlayer = nil
        session?.stopRunning()
        session = nil
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// A fresh stretch of listening. The old one is told the sound has ended, and its last words still arrive.
    private func startStretch() {
        guard running, let recognizer else { return }
        let old = request
        stretch += 1
        let mine = stretch
        let r = SFSpeechAudioBufferRecognitionRequest()
        r.requiresOnDeviceRecognition = true
        r.shouldReportPartialResults = true
        r.contextualStrings = hints
        r.taskHint = .confirmation
        r.addsPunctuation = false
        request = r
        stretchStarted = now
        lastText = ""
        task = recognizer.recognitionTask(with: r) { [weak self] result, error in
            guard let self else { return }
            self.queue.async {
                if let result {
                    let text = result.bestTranscription.formattedString
                    if mine == self.stretch, text != self.lastText { self.lastText = text; self.textChangedAt = self.now }
                    if self.failing { self.failing = false; self.onEvent(.listening) }
                    self.onEvent(.heard(stretch: mine, text: text, isFinal: result.isFinal))
                }
                if (error != nil || result?.isFinal == true), mine == self.stretch { self.restartSoon() }
            }
        }
        old?.endAudio()
    }

    /// The recognizer stopped by itself (silence, or an error): carry on, without spinning.
    private func restartSoon() {
        let t = now
        recentRestarts = recentRestarts.filter { t - $0 < 10 } + [t]
        let wait = recentRestarts.count > 5 ? 2.0 : 0
        // Stopping over and over with nothing heard: something's wrong, so say so (and keep trying).
        if recentRestarts.count > 5, lastText.isEmpty, !failing {
            failing = true
            onEvent(.problem("Speech recognition keeps stopping on this Mac. Check System Settings → Keyboard → Dictation, and that the sound input still works."))
        }
        queue.asyncAfter(deadline: .now() + wait) { [self] in startStretch() }
    }

    private func heardSound(level: Double) {
        let t = now
        if level > Self.silence { lastLoud = t }
        if t - lastLevelSent > 0.1 { lastLevelSent = t; onEvent(.level(level)) }
        // Start afresh at a quiet moment once something has been said, so stretches stay short.
        let quietFor = t - lastLoud
        if !lastText.isEmpty, quietFor > 1.5 {
            startStretch()
        } else if t - stretchStarted > Self.stretchLength, t - textChangedAt > 1.2 {
            // A noisy line never goes quiet: start afresh anyway, but only between words, so a call isn't split.
            startStretch()
        }
    }

    // MARK: Live input

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard running else { return }
        request?.appendAudioSampleBuffer(sampleBuffer)
        let levels = connection.audioChannels.map { Double($0.averagePowerLevel) }
        heardSound(level: levels.max() ?? -160)
    }

    // MARK: A file, as if live

    private func playFile(_ url: URL) {
        filePlayer = Task.detached { [weak self] in
            guard let file = try? AVAudioFile(forReading: url) else {
                self?.onEvent(.problem("Couldn't read \(url.lastPathComponent).")); return
            }
            let format = file.processingFormat
            let chunk = AVAudioFrameCount(format.sampleRate / 10)
            while !Task.isCancelled {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
                      (try? file.read(into: buffer, frameCount: chunk)) != nil, buffer.frameLength > 0 else { break }
                let level = Self.level(of: buffer)
                self?.queue.async {
                    guard let self, self.running else { return }
                    self.request?.append(buffer)
                    self.heardSound(level: level)
                }
                try? await Task.sleep(nanoseconds: UInt64(Double(buffer.frameLength) / format.sampleRate * 1_000_000_000))
            }
            // The file is over: a little silence lets the last words finish.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            self?.queue.async { self?.request?.endAudio() }
        }
    }

    static func level(of buffer: AVAudioPCMBuffer) -> Double {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return -160 }
        var sum: Float = 0
        let n = Int(buffer.frameLength)
        for i in 0..<n { sum += data[0][i] * data[0][i] }
        let rms = (sum / Float(n)).squareRoot()
        return rms > 0 ? Double(20 * log10(rms)) : -160
    }
}
