import CoreGraphics
import Foundation
import ImageIO

/// What one picture shows: how big the main person is, how much room is above their head, and
/// where they sit across the picture.
public struct ShotReading: Codable, Equatable, Sendable {
    public var size: ShotSize
    /// Where the bottom of the picture cuts the person, in torsos below the neck (nil for nobody).
    public var cutTorsos: Double?
    /// Space above the head, as a fraction of the picture height (negative: the head is cut off).
    public var headroom: Double?
    /// The person's middle across the picture (0 = left edge).
    public var x: Double?
    /// Which way they face (-1 left … +1 right).
    public var facing: Double
    /// Everyone found in the picture.
    public var people: Int
    /// The main person's neck to hips, in picture heights.
    public var torso: Double?
    /// "knees" or "ankles" when the bottom of the picture cuts right through them.
    public var cutAt: String?

    public init(size: ShotSize, cutTorsos: Double? = nil, headroom: Double? = nil, x: Double? = nil,
                facing: Double = 0, people: Int = 0, torso: Double? = nil, cutAt: String? = nil) {
        self.size = size; self.cutTorsos = cutTorsos; self.headroom = headroom; self.x = x
        self.facing = facing; self.people = people; self.torso = torso; self.cutAt = cutAt
    }

    /// Nobody to frame: a wide or room shot.
    public var hasPerson: Bool { cutTorsos != nil }

    /// Less, normal or more headroom than this size's preset.
    public var headroomChoice: Headroom? {
        guard let h = headroom, size != .wide else { return nil }
        let r = h / size.headroom
        return r < 0.75 ? .less : r > 1.35 ? .more : .normal
    }

    /// Centre, left third or right third.
    public var placement: Placement? {
        guard let x, size != .wide else { return nil }
        return x < 0.43 ? .leftThird : x > 0.57 ? .rightThird : .centre
    }

    /// e.g. "Cowboy, centred, normal headroom".
    public var summary: String {
        var parts = [size.shortName]
        if let p = placement { parts.append(p == .centre ? "centred" : p == .leftThird ? "on the left third" : "on the right third") }
        if let h = headroomChoice { parts.append(h.label.lowercased()) }
        return parts.joined(separator: ", ")
    }
}

/// Reads shots from pictures the camera took. Never moves anything.
public enum ShotReader {
    /// A person counts as small (the shot is wide) when their torso is less than this much of
    /// the picture height.
    public static let smallTorso = 0.09

    /// A person whose whole body (head to feet) fills less than this share of the picture height
    /// is in a wide shot, not a full one.
    public static let fullFill = 0.75
    /// With at least this many people of about the same size, the shot is of a group or the
    /// room (wide), not of one person.
    public static let crowd = 4

    /// Picks the person the operator was framing and measures the shot around them.
    /// `stage` (with the camera's position and lens) prefers people on the stage.
    public static func read(_ found: [Detection], stage: StageZone? = nil, cameraAt: PTZPosition? = nil,
                            lens: LensCalibration = .marshallGuess) -> ShotReading {
        var candidates: [(box: CGRect, body: BodyMeasure, pose: BodyPoints?)] = []
        for d in found {
            // The backs of the front rows: cut off by the bottom of the picture with their head
            // in its lower half. Never the subject, and not counted.
            if d.box.maxY > 0.97 && d.box.minY > 0.5 { continue }
            guard let body = BodyMeasure.measure(box: d.box, pose: d.pose), body.torso > 0.01 else { continue }
            candidates.append((d.box, body, d.pose))
        }
        let people = candidates.count
        if let stage {
            let onStage = candidates.filter { stage.contains(box: $0.box, cameraAt: cameraAt, lens: lens) }
            if !onStage.isEmpty { candidates = onStage }
        }
        // The biggest person, favouring the middle of the picture (where operators put the subject).
        guard let main = candidates.max(by: { score(($0.box, $0.body)) < score(($1.box, $1.body)) }) else {
            return ShotReading(size: .wide, people: people)
        }
        let subject = FramingSubject(box: main.box, body: main.body)
        let torso = main.body.torso
        let cut = (1 - subject.neckY) / torso
        var size = ShotSize.classify(cutBelowNeck: cut)
        // Small in the picture, or the whole body with lots of room around it: wide.
        let wholeBody = (BodyMeasure.headTopAboveNeck + 2.95) * torso
        if torso < smallTorso || (cut > 2.6 && wholeBody < fullFill) { size = .wide }
        // A crowd of people about the same size: a group or room shot.
        let torsos = candidates.map(\.body.torso).sorted(by: >)
        if torsos.count >= crowd + 2 || (torsos.count >= crowd && torsos[0] < 1.6 * torsos[1]) { size = .wide }
        var cutAt: String?
        if let pose = main.pose {
            if pose.knees.contains(where: { $0.y > 0.92 }) { cutAt = "knees" }
            else if pose.ankles.contains(where: { $0.y > 0.94 }) { cutAt = "ankles" }
        }
        return ShotReading(size: size, cutTorsos: cut, headroom: subject.headTop, x: main.box.midX,
                           facing: main.body.facing, people: people, torso: torso, cutAt: cutAt)
    }

    static func score(_ c: (box: CGRect, body: BodyMeasure)) -> Double {
        c.body.torso * (1 - 0.8 * abs(c.box.midX - 0.5))
    }

    /// Reads a JPEG. `detector` should find poses on every picture (`PersonDetector(poseEvery: 1)`).
    public static func read(jpeg: Data, detector: PersonDetector, stage: StageZone? = nil, cameraAt: PTZPosition? = nil,
                            lens: LensCalibration = .marshallGuess) -> ShotReading? {
        inspect(jpeg: jpeg, detector: detector, stage: stage, cameraAt: cameraAt, lens: lens)?.reading
    }

    /// Reads both the overall shot framing and the individual people in `found` (skipping front-row backs).
    public static func inspect(_ found: [Detection], stage: StageZone? = nil, cameraAt: PTZPosition? = nil,
                               lens: LensCalibration = .marshallGuess) -> (reading: ShotReading, people: [LearnPerson]) {
        let reading = read(found, stage: stage, cameraAt: cameraAt, lens: lens)
        var people: [LearnPerson] = []
        for d in found {
            if d.box.maxY > 0.97 && d.box.minY > 0.5 { continue }
            guard let body = BodyMeasure.measure(box: d.box, pose: d.pose), body.torso > 0.01 else { continue }
            people.append(LearnPerson(x: d.box.midX, y: d.box.midY, bottom: d.box.maxY, height: d.box.height,
                                      torso: body.torso, facing: body.facing))
        }
        return (reading, people)
    }

    /// Reads both shot framing and detected people from a JPEG.
    public static func inspect(jpeg: Data, detector: PersonDetector, stage: StageZone? = nil, cameraAt: PTZPosition? = nil,
                               lens: LensCalibration = .marshallGuess) -> (reading: ShotReading, people: [LearnPerson])? {
        guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return inspect(detector.detect(in: image), stage: stage, cameraAt: cameraAt, lens: lens)
    }
}
