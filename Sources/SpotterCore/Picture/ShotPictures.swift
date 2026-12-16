import CoreImage
import CoreVideo
import Foundation

/// A small picture of each saved shot, for its button. They stay on this Mac, next to the settings.
public final class ShotPictures: @unchecked Sendable {
    public let folder: URL
    private let maker: FramePictures = {
        let p = FramePictures()
        p.maxWidth = 320
        p.minInterval = 0
        p.quality = 0.6
        return p
    }()

    public init(settingsURL: URL) {
        folder = settingsURL.deletingLastPathComponent().appendingPathComponent("shot-pictures", isDirectory: true)
    }

    private func url(_ shot: UUID) -> URL { folder.appendingPathComponent("\(shot.uuidString).jpg") }

    public func has(_ shot: UUID) -> Bool { FileManager.default.fileExists(atPath: url(shot).path) }
    public func data(_ shot: UUID) -> Data? { try? Data(contentsOf: url(shot)) }

    @discardableResult
    public func save(_ frame: CVPixelBuffer, for shot: UUID) -> Bool {
        guard let data = maker.jpeg(for: shot, frame: frame) else { return false }
        maker.forget(shot)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url(shot), options: .atomic)
            return true
        } catch { return false }
    }

    public func remove(_ shot: UUID) { try? FileManager.default.removeItem(at: url(shot)) }

    /// Forgets pictures of shots that are gone.
    public func keepOnly(_ shots: Set<UUID>) {
        for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            guard let id = UUID(uuidString: f.deletingPathExtension().lastPathComponent), !shots.contains(id) else { continue }
            try? FileManager.default.removeItem(at: f)
        }
    }
}
