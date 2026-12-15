import CoreGraphics
import Foundation

/// How much of the room a camera sees at each zoom, measured by the room survey. Turns "the piano
/// is at the lower left of this picture" into an exact camera position.
///
/// The picture's width in pan units is `panUnitsPerWidth × exp(zoomSlope × zoom)` (and the same
/// for height and tilt), which is how a zoom lens behaves to a good approximation.
public struct LensCalibration: Codable, Hashable, Sendable {
    /// Pan units across the whole picture at the widest zoom.
    public var panUnitsPerWidth: Double
    /// Tilt units from top to bottom of the picture at the widest zoom.
    public var tiltUnitsPerHeight: Double
    /// Natural log of how the picture shrinks per zoom unit (negative).
    public var zoomSlope: Double
    /// +1 when a higher pan value turns the view to the right; -1 when it turns it left.
    public var panSign: Int
    /// +1 when a higher tilt value turns the view up; -1 when it turns it down.
    public var tiltSign: Int

    public init(panUnitsPerWidth: Double, tiltUnitsPerHeight: Double, zoomSlope: Double, panSign: Int = 1, tiltSign: Int = 1) {
        self.panUnitsPerWidth = panUnitsPerWidth; self.tiltUnitsPerHeight = tiltUnitsPerHeight
        self.zoomSlope = zoomSlope; self.panSign = panSign; self.tiltSign = tiltSign
    }

    /// What Spotter assumed before measuring: a 25x lens about 60° wide, pan to the right and
    /// tilt up as numbers grow.
    public static let marshallGuess = LensCalibration(
        panUnitsPerWidth: 60 * Visca.unitsPerDegree, tiltUnitsPerHeight: 60 * 9 / 16 * Visca.unitsPerDegree,
        zoomSlope: -log(25.0) / Double(Visca.zoomMax))

    /// Field of view at this zoom as a fraction of the widest (1 = fully wide).
    public func fieldOfViewFraction(zoom: Int) -> Double {
        exp(zoomSlope * Double(max(0, min(Visca.zoomMax, zoom))))
    }

    public func panUnitsAcross(zoom: Int) -> Double { panUnitsPerWidth * fieldOfViewFraction(zoom: zoom) }
    public func tiltUnitsDown(zoom: Int) -> Double { tiltUnitsPerHeight * fieldOfViewFraction(zoom: zoom) }

    /// The zoom that gives this field of view (as a fraction of the widest).
    public func zoom(forFieldOfView fraction: Double) -> Int {
        guard zoomSlope < 0, fraction > 0 else { return 0 }
        return max(0, min(Visca.zoomMax, Int((log(min(1, fraction)) / zoomSlope).rounded())))
    }

    /// Where the camera is aimed across the stage, in widths of its widest picture.
    public func stageX(pan: Int) -> Double { Double(panSign * pan) / panUnitsPerWidth }

    /// One measurement: moving the camera by `panUnits` at `zoom` slid the picture by
    /// `shift` of its width (signed: positive = the picture's contents moved right).
    public struct Measurement: Equatable, Sendable {
        public var zoom: Int
        public var units: Int
        public var shift: Double
        public init(zoom: Int, units: Int, shift: Double) { self.zoom = zoom; self.units = units; self.shift = shift }
        /// Units across one whole picture, from this measurement.
        var unitsPerPicture: Double? { abs(shift) > 0.005 && units != 0 ? abs(Double(units) / shift) : nil }
    }

    /// Fits the lens from pan and tilt measurements. Needs at least one usable pan and one usable
    /// tilt measurement; with pan measurements at two or more zooms it also fits the zoom curve.
    public static func fit(pan: [Measurement], tilt: [Measurement], guess: LensCalibration = .marshallGuess) -> LensCalibration? {
        let p = pan.compactMap { m in m.unitsPerPicture.map { (zoom: Double(m.zoom), log: log($0), m: m) } }
        let t = tilt.compactMap { m in m.unitsPerPicture.map { (zoom: Double(m.zoom), log: log($0), m: m) } }
        guard !p.isEmpty, !t.isEmpty else { return nil }
        var slope = guess.zoomSlope
        let zooms = Set(p.map(\.zoom))
        if zooms.count >= 2 {
            let mz = p.map(\.zoom).reduce(0, +) / Double(p.count)
            let ml = p.map(\.log).reduce(0, +) / Double(p.count)
            let num = p.map { ($0.zoom - mz) * ($0.log - ml) }.reduce(0, +)
            let den = p.map { ($0.zoom - mz) * ($0.zoom - mz) }.reduce(0, +)
            if den > 0, num / den < 0 { slope = num / den }
        }
        // Each measurement says what the widest picture is, once its zoom is taken out.
        let panWide = exp(p.map { $0.log - slope * $0.zoom }.reduce(0, +) / Double(p.count))
        let tiltWide = exp(t.map { $0.log - slope * $0.zoom }.reduce(0, +) / Double(t.count))
        // Turning right slides the picture's contents left.
        let panRight = p.map { Double($0.m.units) * $0.m.shift }.reduce(0, +) < 0
        // Turning up slides the contents down (picture y grows downward).
        let tiltUp = t.map { Double($0.m.units) * $0.m.shift }.reduce(0, +) > 0
        return LensCalibration(panUnitsPerWidth: panWide, tiltUnitsPerHeight: tiltWide, zoomSlope: slope,
                               panSign: panRight ? 1 : -1, tiltSign: tiltUp ? 1 : -1)
    }

    enum CodingKeys: String, CodingKey { case panUnitsPerWidth, tiltUnitsPerHeight, zoomSlope, panSign, tiltSign }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let g = Self.marshallGuess
        panUnitsPerWidth = (try? c.decodeIfPresent(Double.self, forKey: .panUnitsPerWidth)) ?? g.panUnitsPerWidth
        tiltUnitsPerHeight = (try? c.decodeIfPresent(Double.self, forKey: .tiltUnitsPerHeight)) ?? g.tiltUnitsPerHeight
        zoomSlope = (try? c.decodeIfPresent(Double.self, forKey: .zoomSlope)) ?? g.zoomSlope
        panSign = (try? c.decodeIfPresent(Int.self, forKey: .panSign)) ?? 1
        tiltSign = (try? c.decodeIfPresent(Int.self, forKey: .tiltSign)) ?? 1
    }
}

/// Something the survey found in the room, at a camera position.
public struct FoundThing: Equatable, Sendable {
    public var name: String
    public var kind: PlaceKind
    /// Where the camera points to put it in the middle of the picture.
    public var pan: Int
    public var tilt: Int
    /// Its size in camera units (pan units across, tilt units down).
    public var width: Double
    public var height: Double
    public var facesShow: Bool
    /// How far from the middle of its picture it was (0 = dead centre, 0.7 = corner); nearer the
    /// middle is more trustworthy.
    public var offCentre: Double

    public init(name: String, kind: PlaceKind, pan: Int, tilt: Int, width: Double, height: Double,
                facesShow: Bool = false, offCentre: Double = 0) {
        self.name = name; self.kind = kind; self.pan = pan; self.tilt = tilt; self.width = width
        self.height = height; self.facesShow = facesShow; self.offCentre = offCentre
    }
}

/// A person seen during the warm-up, at a camera position.
public struct PersonSighting: Equatable, Sendable {
    public var pan: Int
    public var tilt: Int
    /// Height of their upper-body box, in tilt units.
    public var height: Double
    public var t: Double
    public init(pan: Int, tilt: Int, height: Double, t: Double) { self.pan = pan; self.tilt = tilt; self.height = height; self.t = t }
}

/// A place people stood during the warm-up.
public struct PersonSpot: Equatable, Sendable {
    public var pan: Int
    public var tilt: Int
    public var height: Double
    public var sightings: Int
}

/// The room survey's arithmetic. The app moves the cameras and asks Claude; everything that can
/// be worked out on paper is here, and tested.
public enum RoomSurvey {
    /// Two finds closer than this (3°) are the same thing.
    public static let sameThing = 3 * Visca.unitsPerDegree

    /// The camera position that puts `point` (fractions of the picture, top-left origin) in the
    /// middle of the picture, for a picture taken at `at`.
    public static func position(of point: CGPoint, at p: PTZPosition, lens: LensCalibration) -> (pan: Int, tilt: Int) {
        let pan = Double(p.pan) + Double(lens.panSign) * (point.x - 0.5) * lens.panUnitsAcross(zoom: p.zoom)
        let tilt = Double(p.tilt) - Double(lens.tiltSign) * (point.y - 0.5) * lens.tiltUnitsDown(zoom: p.zoom)
        return (clampPan(Int(pan.rounded())), clampTilt(Int(tilt.rounded())))
    }

    /// Where a camera position appears in a picture taken at `at` (may be outside 0...1).
    public static func point(ofPan pan: Int, tilt: Int, at p: PTZPosition, lens: LensCalibration) -> CGPoint {
        CGPoint(x: 0.5 + Double(lens.panSign) * Double(pan - p.pan) / lens.panUnitsAcross(zoom: p.zoom),
                y: 0.5 - Double(lens.tiltSign) * Double(tilt - p.tilt) / lens.tiltUnitsDown(zoom: p.zoom))
    }

    static func clampPan(_ v: Int) -> Int { max(-Visca.panLimit, min(Visca.panLimit, v)) }
    static func clampTilt(_ v: Int) -> Int { max(Visca.tiltMin, min(Visca.tiltMax, v)) }

    /// The part of the room to sweep: around the camera's saved shots and learned places plus one
    /// picture each way, or pan ±90° and tilt -20° to +10° when it has none.
    public static func area(around positions: [PTZPosition], lens: LensCalibration)
        -> (pan: ClosedRange<Int>, tilt: ClosedRange<Int>) {
        let d = Visca.unitsPerDegree
        guard !positions.isEmpty else {
            return (Int(-90 * d)...Int(90 * d), Int(-20 * d)...Int(10 * d))
        }
        let w = Int(lens.panUnitsAcross(zoom: 0)), h = Int(lens.tiltUnitsDown(zoom: 0))
        let pans = positions.map(\.pan), tilts = positions.map(\.tilt)
        return (clampPan(pans.min()! - w)...clampPan(pans.max()! + w), clampTilt(tilts.min()! - h)...clampTilt(tilts.max()! + h))
    }

    /// Pictures covering the area with about `overlap` of each picture shared with the next, left
    /// to right then the next row, top row first. They're taken a little zoomed in (`fieldOfView`
    /// of the widest), so small things like mic stands are big enough for Claude to place well.
    public static func sweepStops(pan: ClosedRange<Int>, tilt: ClosedRange<Int>, lens: LensCalibration,
                                  overlap: Double = 0.2, fieldOfView: Double = 0.6) -> [PTZPosition] {
        let zoom = lens.zoom(forFieldOfView: fieldOfView)
        func centres(_ r: ClosedRange<Int>, across: Double) -> [Int] {
            let span = Double(r.upperBound - r.lowerBound)
            let step = across * (1 - overlap)
            // A picture covers `across`, so the centres run from half a picture in at each end.
            let inner = max(0, span - across)
            let n = Int((inner / step).rounded(.up)) + 1
            if n == 1 { return [r.lowerBound + Int(span / 2)] }
            return (0..<n).map { r.lowerBound + Int(across / 2 + inner * Double($0) / Double(n - 1)) }
        }
        let pans = centres(pan, across: lens.panUnitsAcross(zoom: zoom))
        let tilts = centres(tilt, across: lens.tiltUnitsDown(zoom: zoom)).sorted(by: >)
        return tilts.flatMap { t in pans.map { PTZPosition(pan: $0, tilt: t, zoom: zoom) } }
    }

    /// Keeps one of each thing seen in more than one picture: the one nearest the middle of its
    /// picture, which is the most accurately placed. Two finds of the same kind are the same thing
    /// when their middles are within 3°, or within half their size of each other (a big thing
    /// placed a little differently in two pictures).
    public static func merge(_ things: [FoundThing]) -> [FoundThing] {
        var kept: [FoundThing] = []
        func same(_ a: FoundThing, _ b: FoundThing) -> Bool {
            a.kind == b.kind
                && abs(Double(a.pan - b.pan)) <= max(sameThing, (a.width + b.width) / 4)
                && abs(Double(a.tilt - b.tilt)) <= max(sameThing, (a.height + b.height) / 4)
        }
        for t in things.sorted(by: { $0.offCentre < $1.offCentre }) {
            if let i = kept.firstIndex(where: { same($0, t) }) {
                kept[i].facesShow = kept[i].facesShow || t.facesShow
            } else {
                kept.append(t)
            }
        }
        return kept
    }

    static func near(_ dPan: Double, _ dTilt: Double, within: Double = sameThing) -> Bool {
        abs(dPan) <= within && abs(dTilt) <= within
    }

    /// Two shots this close (3°, and about the same zoom) are the same shot.
    public static func sameShot(_ a: PTZPosition, _ b: PTZPosition) -> Bool {
        near(Double(a.pan - b.pan), Double(a.tilt - b.tilt)) && abs(a.zoom - b.zoom) <= 800
    }

    /// The empty room's shot list, most useful first, with at most this many of each kind.
    /// Instruments and screens aren't offered from an empty room: there an instrument only shows
    /// where it was left (a guitar in its stand), so instrument shots come from the warm-up, once
    /// someone is playing.
    public static let emptyRoomList: [(kind: PlaceKind, most: Int)] = [
        (.speaker, 1), (.stageWide, 1), (.singers, 2), (.congregation, 1), (.other, 1),
    ]

    /// At most this many shots per camera from an empty room.
    public static let emptyRoomMostShots = 6

    /// The things worth trying shots of, from everything found in an empty room: only the kinds on
    /// the shot list, the most of each that the list allows, in the list's order. Of several, the
    /// biggest whole stage or seating area wins; otherwise the one seen nearest the middle of its
    /// picture, which is placed most accurately.
    public static func shotList(_ things: [FoundThing]) -> [FoundThing] {
        emptyRoomList.flatMap { entry -> [FoundThing] in
            let ofKind = things.filter { $0.kind == entry.kind }
            let best = entry.kind == .stageWide || entry.kind == .congregation
                ? ofKind.sorted { $0.width * $0.height > $1.width * $1.height }
                : ofKind.sorted { $0.offCentre < $1.offCentre }
            return Array(best.prefix(entry.most))
        }
    }

    /// Which framings to try for each kind of thing, widest first, and whether each is offered:
    /// each tighter one starts from where the wider one ended up, so a thing placed a little off
    /// is found before zooming in. The pulpit's wide framing is only a step on the way (the whole
    /// stage shot covers it).
    public static func sizes(for kind: PlaceKind) -> [(size: ShotSize, offer: Bool)] {
        switch kind {
        case .speaker: return [(.wide, false), (.medium, true), (.close, true)]
        case .singers, .other: return [(.medium, true)]
        case .stageWide, .congregation: return [(.wide, true)]
        case .instrument, .screen: return []
        }
    }

    /// How much of the picture a thing should fill at each framing.
    public static func fill(_ size: ShotSize) -> Double {
        switch size {
        case .headshot, .close: return 0.6
        case .medium: return 0.4
        case .cowboy, .full: return 0.3
        case .wide: return 0.2
        }
    }

    /// The first try at a framing: the thing in the middle, zoomed so it fills `fill(size)` of
    /// the picture (whichever of its width or height is the larger share).
    public static func framing(_ t: FoundThing, size: ShotSize, lens: LensCalibration) -> PTZPosition {
        let share = max(t.width / lens.panUnitsPerWidth, t.height / lens.tiltUnitsPerHeight)
        let fov = share > 0 ? min(1, share / fill(size)) : 1
        return PTZPosition(pan: t.pan, tilt: t.tilt, zoom: lens.zoom(forFieldOfView: fov))
    }

    /// Groups where people were seen into spots: within 3° of each other and seen at least
    /// `minimum` times. Most-used spots first.
    public static func personSpots(_ sightings: [PersonSighting], minimum: Int = 3) -> [PersonSpot] {
        var groups: [[PersonSighting]] = []
        for s in sightings {
            if let i = groups.firstIndex(where: { g in
                let c = centre(g)
                return near(Double(c.pan - s.pan), Double(c.tilt - s.tilt))
            }) {
                groups[i].append(s)
            } else {
                groups.append([s])
            }
        }
        return groups.filter { $0.count >= minimum }.map { g in
            let c = centre(g)
            return PersonSpot(pan: c.pan, tilt: c.tilt, height: median(g.map(\.height)), sightings: g.count)
        }.sorted { $0.sightings > $1.sightings }
    }

    static func centre(_ g: [PersonSighting]) -> (pan: Int, tilt: Int) {
        (Int(median(g.map { Double($0.pan) }).rounded()), Int(median(g.map { Double($0.tilt) }).rounded()))
    }

    static func median(_ v: [Double]) -> Double {
        let s = v.sorted()
        guard !s.isEmpty else { return 0 }
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// Where a person box in a picture is, as a sighting.
    public static func sighting(box: CGRect, at p: PTZPosition, lens: LensCalibration, t: Double) -> PersonSighting {
        let c = position(of: CGPoint(x: box.midX, y: box.midY), at: p, lens: lens)
        return PersonSighting(pan: c.pan, tilt: c.tilt, height: box.height * lens.tiltUnitsDown(zoom: p.zoom), t: t)
    }

    /// The first try at framing a person standing at a spot: their upper body at the framing's
    /// usual height in the picture.
    public static func framing(_ spot: PersonSpot, size: ShotSize, lens: LensCalibration) -> PTZPosition {
        let share = spot.height / lens.tiltUnitsPerHeight
        // The spot's height is an upper-body box: head to just above the hips.
        let boxTorsos = BodyMeasure.boxTopAboveNeck + BodyMeasure.boxBottomBelowNeck
        let fov = share > 0 ? min(1, share / boxTorsos * size.span.torsos / size.span.fill) : 1
        return PTZPosition(pan: spot.pan, tilt: spot.tilt, zoom: lens.zoom(forFieldOfView: fov))
    }
}

/// Claude's verdict on one framing: right as it is, or how to move.
public struct ShotCheck: Decodable, Equatable, Sendable {
    /// "good", "adjust", or "missing" (the thing isn't in the picture).
    public var verdict: String
    /// How far to move the picture's middle, as a share of the picture's width (positive = right).
    public var right: Double
    /// How far to move the picture's middle, as a share of its height (positive = down).
    public var down: Double
    /// "in", "out" or "same".
    public var zoom: String
    /// People in the seats: "none", "backs" or "faces".
    public var seats: String

    public init(verdict: String, right: Double = 0, down: Double = 0, zoom: String = "same", seats: String = "none") {
        self.verdict = verdict; self.right = right; self.down = down; self.zoom = zoom; self.seats = seats
    }
}

/// Trying a framing: Claude looks, Spotter nudges, at most `maxTries` nudges.
public struct FramingAttempt: Sendable {
    public private(set) var position: PTZPosition
    public private(set) var nudges = 0
    public private(set) var missing = false
    public let maxTries: Int
    public let lens: LensCalibration

    public init(start: PTZPosition, lens: LensCalibration, maxTries: Int = 3) {
        position = start; self.lens = lens; self.maxTries = maxTries
    }

    /// The next position to try, or nil when done (good, gone, or out of tries).
    public mutating func next(after check: ShotCheck) -> PTZPosition? {
        if check.verdict == "missing" { missing = true; return nil }
        guard check.verdict == "adjust", nudges < maxTries else { return nil }
        let right = max(-0.5, min(0.5, check.right)), down = max(-0.5, min(0.5, check.down))
        let target = RoomSurvey.position(of: CGPoint(x: 0.5 + right, y: 0.5 + down), at: position, lens: lens)
        let fov = lens.fieldOfViewFraction(zoom: position.zoom)
        let zoom: Int
        switch check.zoom {
        case "in": zoom = lens.zoom(forFieldOfView: fov * 0.75)
        case "out": zoom = lens.zoom(forFieldOfView: fov / 0.75)
        default: zoom = position.zoom
        }
        let next = PTZPosition(pan: target.pan, tilt: target.tilt, zoom: zoom)
        nudges += 1
        guard next != position else { return nil }
        position = next
        return next
    }
}
