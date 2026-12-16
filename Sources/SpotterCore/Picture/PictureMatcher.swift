import Foundation

/// Adjusts one camera until its picture looks like another's: change a little, look, and go on
/// from what that did. It works from the pictures themselves, so the cameras don't have to be the
/// same make, and it puts everything back if it can't make them closer.
public struct PictureMatcher: Sendable {
    /// What it may change.
    public enum Part: Sendable { case brightness, color, strength }

    public enum Outcome: Equatable, Sendable {
        /// Close enough that a cut between them won't jump.
        case matched
        /// Closer than before, but still different.
        case closer(String)
        /// Nothing helped, so the camera was put back how it was.
        case noBetter
        /// Something got in the way. `putBack` says whether the camera was put back.
        case stopped(String, putBack: Bool)
    }

    public struct Result: Equatable, Sendable {
        public var outcome: Outcome
        /// How the camera was set before, for undo.
        public var before: PictureSettings?
        public var start: PictureDifference?
        public var end: PictureDifference?
    }

    public enum Stop: Equatable, Sendable {
        /// Stop and put the camera back.
        case putBack(String)
        /// Stop and leave it: it's on the screen now, so nothing may jump.
        case leave(String)
    }

    public var camera: PictureControlling
    /// Reads both pictures now (this camera, the other). nil when one of them has no picture.
    public var look: @Sendable () async -> (this: PictureReading, other: PictureReading)?
    /// A reason to stop, checked before every change.
    public var shouldStop: @Sendable () async -> Stop?
    /// Time for a change to show in the picture.
    public var settle: Double
    public var progress: @Sendable (String) async -> Void
    public var parts: Set<Part>
    /// What to say when there's nothing to look at any more.
    public var lost: String

    public init(camera: PictureControlling, settle: Double = 1.6, parts: Set<Part> = [.brightness, .color, .strength],
                lost: String = "One of the pictures is missing or too dark to compare.",
                look: @escaping @Sendable () async -> (this: PictureReading, other: PictureReading)?,
                shouldStop: @escaping @Sendable () async -> Stop? = { nil },
                progress: @escaping @Sendable (String) async -> Void = { _ in }) {
        self.camera = camera; self.settle = settle; self.look = look; self.shouldStop = shouldStop; self.progress = progress
        self.parts = parts; self.lost = lost
    }

    private struct Interrupted: Error { let stop: Stop }

    public func run() async -> Result {
        let first: PictureState
        do { first = try await camera.readPicture() } catch {
            return Result(outcome: .stopped(error.localizedDescription, putBack: true))
        }
        var result = Result(outcome: .noBetter, before: first.settings)
        do {
            let start = try await difference(waiting: false)
            result.start = start
            result.end = start
            if start.isClose { result.outcome = .matched; return result }
            if parts.contains(.brightness) { try await brightness(rounds: 6) }
            if parts.contains(.color) { try await color() }
            if parts.contains(.strength) { try await strength() }
            // Color changes shift the brightness a little.
            if parts.contains(.brightness) { try await brightness(rounds: 2) }
            let end = try await difference(waiting: true)
            guard end.size < start.size * 0.9 else {
                try? await putBack(first.settings)
                return result
            }
            result.end = end
            result.outcome = end.isClose ? .matched : .closer(end.words ?? "nearly the same")
        } catch let i as Interrupted {
            switch i.stop {
            case .putBack(let why):
                let ok = (try? await putBack(first.settings)) != nil
                result.outcome = .stopped(why, putBack: ok)
            case .leave(let why):
                result.outcome = .stopped(why, putBack: false)
            }
        } catch {
            let ok = (try? await putBack(first.settings)) != nil
            result.outcome = .stopped(error.localizedDescription, putBack: ok)
        }
        return result
    }

    /// In a task of its own: after someone presses Stop, this one is cancelled and can't send.
    private func putBack(_ was: PictureSettings) async throws {
        let camera = camera
        try await Task { try await camera.putBack(was) }.value
    }

    private func difference(waiting: Bool) async throws -> PictureDifference {
        if waiting { try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000)) }
        try await checkStop()
        guard let l = await look() else {
            try await checkStop()
            throw Interrupted(stop: .putBack(lost))
        }
        return PictureDifference(l.this, from: l.other)
    }

    private func checkStop() async throws {
        if let stop = await shouldStop() { throw Interrupted(stop: stop) }
        if Task.isCancelled { throw Interrupted(stop: .putBack("Stopped.")) }
    }

    private func set(_ change: PictureChange) async throws {
        try await checkStop()
        try await camera.change(change)
    }

    /// Steps the control that makes this camera brighter or darker until the two agree.
    private func brightness(rounds: Int) async throws {
        let now = try await camera.readPicture()
        // Shutter is left alone: it changes how movement looks.
        guard let v = [PictureValue.brightness, .iris, .gain].first(where: { v in
            // In "you set the iris" the camera makes up for the iris itself.
            now.canChange(v) && (v != .iris || now.settings.exposure == .manual)
        }), let scale = now.options.scale(v), let value = now.settings[v] else { return }
        await progress("Matching the brightness…")
        var at = scale.index(of: value)
        var d = try await difference(waiting: rounds < 6)
        for _ in 0..<rounds {
            guard abs(d.brightness) >= PictureDifference.brightnessNoticed * 0.3 else { return }
            let jump = max(1, min(3, Int((abs(d.brightness) / 0.35).rounded())))
                * (scale.values.count > 60 ? scale.values.count / 30 : 1)
            let next = max(0, min(scale.values.count - 1, at + (d.brightness > 0 ? -jump : jump)))
            guard next != at else { return }
            try await set(.value(v, scale.value(at: next)))
            let after = try await difference(waiting: true)
            if abs(after.brightness) >= abs(d.brightness) {
                try await set(.value(v, scale.value(at: at)))  // no better: the step before was the closest
                return
            }
            at = next
            d = after
        }
    }

    private func color() async throws {
        var now = try await camera.readPicture()
        guard now.options.scale(.red) != nil, now.options.scale(.blue) != nil else { return }
        var d = try await difference(waiting: true)
        guard d.colorSize >= 0.8 else { return }
        await progress(parts == [.color] ? "Adjusting the color…" : "Matching the color…")
        if now.settings.whiteBalance != .manual {
            guard now.options.whiteBalances.contains(.manual) else { return }
            // Automatic color would undo every change.
            try await set(.whiteBalance(.manual))
            d = try await difference(waiting: true)
            now = try await camera.readPicture()
        }
        guard let rs = now.options.scale(.red), let bs = now.options.scale(.blue),
              now.canChange(.red), now.canChange(.blue), let r0 = now.settings.red, let b0 = now.settings.blue else { return }
        var red = rs.index(of: r0), blue = bs.index(of: b0)
        var best = (red: red, blue: blue, size: d.colorSize)
        // What one place on each scale does, in doublings. A first guess, then learned from what happens.
        var perRed = 1.0 / Double(rs.values.count), perBlue = 1.0 / Double(bs.values.count)
        func jump(_ error: Double, _ per: Double, _ count: Int) -> Int {
            let j = -error / per * 0.8
            let most = Double(count) / 5
            return Int(max(-most, min(most, j)).rounded())
        }
        func learned(_ per: Double, moved: Int, changed: Double, count: Int) -> Double {
            guard abs(moved) >= 2 else { return per }
            let seen = changed / Double(moved), guess = 1.0 / Double(count)
            return seen > 0 ? max(guess / 4, min(guess * 4, seen)) : per
        }
        for _ in 0..<8 {
            if abs(d.red) < PictureDifference.colorNoticed * 0.5 && abs(d.blue) < PictureDifference.colorNoticed * 0.5 { break }
            let nr = max(0, min(rs.values.count - 1, red + jump(d.red, perRed, rs.values.count)))
            let nb = max(0, min(bs.values.count - 1, blue + jump(d.blue, perBlue, bs.values.count)))
            guard nr != red || nb != blue else { break }
            if nr != red { try await set(.value(.red, rs.value(at: nr))) }
            if nb != blue { try await set(.value(.blue, bs.value(at: nb))) }
            let after = try await difference(waiting: true)
            perRed = learned(perRed, moved: nr - red, changed: after.red - d.red, count: rs.values.count)
            perBlue = learned(perBlue, moved: nb - blue, changed: after.blue - d.blue, count: bs.values.count)
            red = nr; blue = nb; d = after
            if d.colorSize < best.size { best = (red, blue, d.colorSize) }
        }
        if best.red != red { try await set(.value(.red, rs.value(at: best.red))) }
        if best.blue != blue { try await set(.value(.blue, bs.value(at: best.blue))) }
    }

    private func strength() async throws {
        let now = try await camera.readPicture()
        guard now.canChange(.colorStrength), let scale = now.options.scale(.colorStrength), let value = now.settings.colorStrength else { return }
        var at = scale.index(of: value)
        var d = try await difference(waiting: true)
        guard abs(d.strength) >= PictureDifference.strengthNoticed else { return }
        await progress("Matching how strong the colors are…")
        let jump = max(1, scale.values.count / 15)
        for _ in 0..<4 {
            guard abs(d.strength) >= PictureDifference.strengthNoticed * 0.8 else { return }
            let next = max(0, min(scale.values.count - 1, at + (d.strength > 0 ? -jump : jump)))
            guard next != at else { return }
            try await set(.value(.colorStrength, scale.value(at: next)))
            let after = try await difference(waiting: true)
            if abs(after.strength) >= abs(d.strength) {
                try await set(.value(.colorStrength, scale.value(at: at)))
                return
            }
            at = next
            d = after
        }
    }
}
