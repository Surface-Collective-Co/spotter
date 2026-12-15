import CoreImage
import CoreVideo
import Darwin
import Foundation

/// Small JPEG pictures of camera frames for the phone, made at most a few times a second
/// per camera however many phones ask.
public final class FramePictures: @unchecked Sendable {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let lock = NSLock()
    private var cache: [UUID: (data: Data, at: Double)] = [:]
    public var maxWidth: CGFloat = 640
    public var minInterval = 0.25
    public var quality: CGFloat = 0.55

    public init() {}

    public func jpeg(for camera: UUID, frame: CVPixelBuffer?, now: Double = ProcessInfo.processInfo.systemUptime) -> Data? {
        if let hit = lock.withLock({ cache[camera] }), now - hit.at < minInterval { return hit.data }
        guard let frame else { return nil }
        var image = CIImage(cvPixelBuffer: frame)
        let width = image.extent.width
        if width > maxWidth, width > 0 {
            let s = maxWidth / width
            image = image.transformed(by: CGAffineTransform(scaleX: s, y: s))
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let options = [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality]
        guard let data = context.jpegRepresentation(of: image, colorSpace: space, options: options) else { return nil }
        lock.withLock { cache[camera] = (data, now) }
        return data
    }

    public func forget(_ camera: UUID) { _ = lock.withLock { cache.removeValue(forKey: camera) } }
}

/// This Mac's addresses on the local network, for the pairing link.
public enum LocalAddress {
    /// IPv4 addresses of active, non-loopback interfaces; wired and Wi-Fi (en*) first.
    public static func ipv4() -> [String] {
        var found: [(name: String, address: String)] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor {
            defer { cursor = ifa.pointee.ifa_next }
            let flags = Int32(ifa.pointee.ifa_flags)
            guard let addr = ifa.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0,
                              NI_NUMERICHOST) == 0 else { continue }
            let name = String(cString: ifa.pointee.ifa_name)
            let address = String(cString: host)
            if address.hasPrefix("169.254.") { continue }
            found.append((name, address))
        }
        return preferred(found)
    }

    static func preferred(_ found: [(name: String, address: String)]) -> [String] {
        let sorted = found.sorted { a, b in
            let ra = a.name.hasPrefix("en") ? 0 : 1, rb = b.name.hasPrefix("en") ? 0 : 1
            return ra != rb ? ra < rb : a.name < b.name
        }
        var seen = Set<String>()
        return sorted.map(\.address).filter { seen.insert($0).inserted }
    }
}
