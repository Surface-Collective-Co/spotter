import CoreVideo
import DeckLinkBridge
import Foundation

/// Watches a DeckLink input through Blackmagic's own driver, the way ProPresenter and OBS do,
/// rather than through macOS's webcam system (which some Macs' DeckLink setups refuse).
final class DeckLinkDirect: @unchecked Sendable {
    /// Each picture, wrapped without copying: use it before returning. `noSignal` when nothing comes in.
    var onFrame: ((CVPixelBuffer, Bool) -> Void)?
    var onNote: ((String) -> Void)?
    private var handle: OpaquePointer?

    static var driverPresent: Bool { dl_driver_present() }

    /// The driver's state in plain words ("version 14.5", "not installed on this Mac", …).
    static var driverNote: String { take(dl_driver_note()) ?? "unknown" }

    /// For tests: load a pretend driver from this folder (scripts/fake-decklink.sh builds one).
    static func useDriver(at path: String) { dl_use_framework(path) }

    /// The driver's input names ("DeckLink Quad (8)"), in order.
    static func inputNames() -> [String] {
        lines(dl_input_names()).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The formats an input can take in, as people write them ("1080i59.94").
    static func formats(_ name: String) -> [String] { lines(dl_input_formats(name)) }

    private static func take(_ p: UnsafeMutablePointer<CChar>?) -> String? {
        guard let p else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    private static func lines(_ p: UnsafeMutablePointer<CChar>?) -> [String] {
        (take(p) ?? "").split(separator: "\n").map(String.init)
    }

    /// macOS calls an input "Blackmagic DeckLink Quad (8)", the driver "DeckLink Quad (8)".
    static func normalized(_ name: String) -> String {
        var s = name.lowercased()
        if s.hasPrefix("blackmagic ") { s.removeFirst("blackmagic ".count) }
        return s
    }

    static func has(_ name: String) -> Bool {
        inputNames().contains { normalized($0) == normalized(name) }
    }

    /// Starts watching: in `format` if one is given (one of `formats`), otherwise following
    /// whatever is coming in. Returns a plain reason if it can't.
    func open(_ name: String, format: String? = nil) -> String? {
        var err = [CChar](repeating: 0, count: 512)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        handle = dl_open(name, format, ctx, { ctx, bytes, w, h, rowBytes, format, noSignal in
            guard let ctx, let bytes else { return }
            let me = Unmanaged<DeckLinkDirect>.fromOpaque(ctx).takeUnretainedValue()
            var pb: CVPixelBuffer?
            CVPixelBufferCreateWithBytes(nil, w, h, OSType(format), UnsafeMutableRawPointer(mutating: bytes), rowBytes,
                                         nil, nil, nil, &pb)
            if let pb { me.onFrame?(pb, noSignal) }
        }, { ctx, message in
            guard let ctx, let message else { return }
            Unmanaged<DeckLinkDirect>.fromOpaque(ctx).takeUnretainedValue().onNote?(String(cString: message))
        }, &err, Int32(err.count))
        return handle == nil ? String(cString: err) : nil
    }

    func close() {
        if let handle { dl_close(handle) }
        handle = nil
    }

    deinit { close() }
}
