import Foundation

/// Safe pan, tilt, and zoom operating bounds learned from watching the operators.
/// When set on a camera, automatic following and searching stay inside these bounds
/// (unless a volunteer explicitly taps someone outside them).
public struct CameraBoundsConfig: Codable, Equatable, Hashable, Sendable {
    public var panMin: Int
    public var panMax: Int
    public var tiltMin: Int
    public var tiltMax: Int
    public var zoomMin: Int
    public var zoomMax: Int

    public init(panMin: Int, panMax: Int, tiltMin: Int, tiltMax: Int, zoomMin: Int, zoomMax: Int) {
        self.panMin = min(panMin, panMax)
        self.panMax = max(panMin, panMax)
        self.tiltMin = min(tiltMin, tiltMax)
        self.tiltMax = max(tiltMin, tiltMax)
        self.zoomMin = max(0, min(Visca.zoomMax, min(zoomMin, zoomMax)))
        self.zoomMax = max(0, min(Visca.zoomMax, max(zoomMin, zoomMax)))
    }

    enum CodingKeys: String, CodingKey { case panMin, panMax, tiltMin, tiltMax, zoomMin, zoomMax }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            panMin: (try? c.decodeIfPresent(Int.self, forKey: .panMin)) ?? -Visca.panLimit,
            panMax: (try? c.decodeIfPresent(Int.self, forKey: .panMax)) ?? Visca.panLimit,
            tiltMin: (try? c.decodeIfPresent(Int.self, forKey: .tiltMin)) ?? Visca.tiltMin,
            tiltMax: (try? c.decodeIfPresent(Int.self, forKey: .tiltMax)) ?? Visca.tiltMax,
            zoomMin: (try? c.decodeIfPresent(Int.self, forKey: .zoomMin)) ?? 0,
            zoomMax: (try? c.decodeIfPresent(Int.self, forKey: .zoomMax)) ?? Visca.zoomMax)
    }
}

/// A pan region in the room where operators consistently move faster or gentler than average.
public struct LearnedSpeedZone: Codable, Equatable, Hashable, Sendable {
    public var pan: Int
    public var radius: Int
    public var speedScale: Double

    public init(pan: Int, radius: Int = 1280, speedScale: Double) {
        self.pan = pan
        self.radius = max(160, radius)
        self.speedScale = max(0.5, min(1.35, speedScale))
    }

    enum CodingKeys: String, CodingKey { case pan, radius, speedScale }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            pan: (try? c.decodeIfPresent(Int.self, forKey: .pan)) ?? 0,
            radius: (try? c.decodeIfPresent(Int.self, forKey: .radius)) ?? 1280,
            speedScale: (try? c.decodeIfPresent(Double.self, forKey: .speedScale)) ?? 1.0)
    }
}

/// Learned camera motion speeds, smoothness, patience, speed zones, and main action spot.
public struct LearnedMotionConfig: Codable, Equatable, Hashable, Sendable {
    public var onAirMaxSpeed: Double
    public var onAirAcceleration: Double
    public var onAirSmoothness: Double
    public var onAirZoomSpeed: Double
    public var relaxedMaxSpeed: Double
    public var relaxedAcceleration: Double
    public var relaxedSmoothness: Double
    public var glideSpeed: Double
    public var panStart: Double?
    public var speedZones: [LearnedSpeedZone]
    /// ServiceMode rawValue -> speed multiplier (0.65...1.30) learned from operators.
    public var modeSpeedScales: [String: Double]
    public var actionPan: Int?
    public var actionTilt: Int?
    public var actionZoom: Int?

    public init(onAirMaxSpeed: Double = FramingStyle.onAir.maxSpeed,
                onAirAcceleration: Double = FramingStyle.onAir.acceleration,
                onAirSmoothness: Double = FramingStyle.onAir.smoothness,
                onAirZoomSpeed: Double = FramingStyle.onAir.zoomSpeed,
                relaxedMaxSpeed: Double = FramingStyle.relaxed.maxSpeed,
                relaxedAcceleration: Double = FramingStyle.relaxed.acceleration,
                relaxedSmoothness: Double = FramingStyle.relaxed.smoothness,
                glideSpeed: Double = 0.3,
                panStart: Double? = nil,
                speedZones: [LearnedSpeedZone] = [],
                modeSpeedScales: [String: Double] = [:],
                actionPan: Int? = nil,
                actionTilt: Int? = nil,
                actionZoom: Int? = nil) {
        self.onAirMaxSpeed = max(0.15, min(0.50, onAirMaxSpeed))
        self.onAirAcceleration = max(0.4, min(1.5, onAirAcceleration))
        self.onAirSmoothness = max(1.2, min(4.5, onAirSmoothness))
        self.onAirZoomSpeed = max(0.06, min(0.25, onAirZoomSpeed))
        self.relaxedMaxSpeed = max(0.35, min(0.95, relaxedMaxSpeed))
        self.relaxedAcceleration = max(0.8, min(2.5, relaxedAcceleration))
        self.relaxedSmoothness = max(2.5, min(8.0, relaxedSmoothness))
        self.glideSpeed = max(0.18, min(0.75, glideSpeed))
        self.panStart = panStart.map { max(0.08, min(0.22, $0)) }
        self.speedZones = speedZones
        self.modeSpeedScales = modeSpeedScales.mapValues { max(0.65, min(1.30, $0)) }
        self.actionPan = actionPan
        self.actionTilt = actionTilt
        self.actionZoom = actionZoom
    }

    enum CodingKeys: String, CodingKey {
        case onAirMaxSpeed, onAirAcceleration, onAirSmoothness, onAirZoomSpeed
        case relaxedMaxSpeed, relaxedAcceleration, relaxedSmoothness, glideSpeed
        case panStart, speedZones, modeSpeedScales, actionPan, actionTilt, actionZoom
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LearnedMotionConfig()
        self.init(
            onAirMaxSpeed: (try? c.decodeIfPresent(Double.self, forKey: .onAirMaxSpeed)) ?? d.onAirMaxSpeed,
            onAirAcceleration: (try? c.decodeIfPresent(Double.self, forKey: .onAirAcceleration)) ?? d.onAirAcceleration,
            onAirSmoothness: (try? c.decodeIfPresent(Double.self, forKey: .onAirSmoothness)) ?? d.onAirSmoothness,
            onAirZoomSpeed: (try? c.decodeIfPresent(Double.self, forKey: .onAirZoomSpeed)) ?? d.onAirZoomSpeed,
            relaxedMaxSpeed: (try? c.decodeIfPresent(Double.self, forKey: .relaxedMaxSpeed)) ?? d.relaxedMaxSpeed,
            relaxedAcceleration: (try? c.decodeIfPresent(Double.self, forKey: .relaxedAcceleration)) ?? d.relaxedAcceleration,
            relaxedSmoothness: (try? c.decodeIfPresent(Double.self, forKey: .relaxedSmoothness)) ?? d.relaxedSmoothness,
            glideSpeed: (try? c.decodeIfPresent(Double.self, forKey: .glideSpeed)) ?? d.glideSpeed,
            panStart: try? c.decodeIfPresent(Double.self, forKey: .panStart),
            speedZones: (try? c.decodeIfPresent([LearnedSpeedZone].self, forKey: .speedZones)) ?? [],
            modeSpeedScales: (try? c.decodeIfPresent([String: Double].self, forKey: .modeSpeedScales)) ?? [:],
            actionPan: try? c.decodeIfPresent(Int.self, forKey: .actionPan),
            actionTilt: try? c.decodeIfPresent(Int.self, forKey: .actionTilt),
            actionZoom: try? c.decodeIfPresent(Int.self, forKey: .actionZoom))
    }

    /// Multiplier for `maxSpeed` at `pan` and `mode`, smoothly blending from learned speed zones.
    public func speedScale(atPan pan: Int, mode: ServiceMode? = nil) -> Double {
        let modeScale = mode.flatMap { modeSpeedScales[$0.rawValue] } ?? 1.0
        guard let nearest = speedZones.min(by: { abs($0.pan - pan) < abs($1.pan - pan) }) else { return modeScale }
        let dist = abs(nearest.pan - pan)
        guard dist < nearest.radius else { return modeScale }
        let blend = 1.0 - Double(dist) / Double(nearest.radius)
        let zoneScale = 1.0 + (nearest.speedScale - 1.0) * blend
        return max(0.5, min(1.4, zoneScale * modeScale))
    }
}

/// Learned switcher preferences (camera weights, transitions, per-mode hold cadence).
public struct LearnedDirectorConfig: Codable, Equatable, Hashable, Sendable {
    /// Camera UUID string -> score bonus (0...12) for AutoDirector.
    public var cameraWeights: [String: Double]
    /// From camera UUID string -> to camera UUID string -> score bonus (0...8).
    public var transitionWeights: [String: [String: Double]]
    /// ServiceMode rawValue -> typical hold seconds (5...90).
    public var modeHoldSeconds: [String: Int]

    public init(cameraWeights: [String: Double] = [:],
                transitionWeights: [String: [String: Double]] = [:],
                modeHoldSeconds: [String: Int] = [:]) {
        self.cameraWeights = cameraWeights
        self.transitionWeights = transitionWeights
        self.modeHoldSeconds = modeHoldSeconds
    }

    enum CodingKeys: String, CodingKey { case cameraWeights, transitionWeights, modeHoldSeconds }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cameraWeights = (try? c.decodeIfPresent([String: Double].self, forKey: .cameraWeights)) ?? [:]
        transitionWeights = (try? c.decodeIfPresent([String: [String: Double]].self, forKey: .transitionWeights)) ?? [:]
        modeHoldSeconds = (try? c.decodeIfPresent([String: Int].self, forKey: .modeHoldSeconds)) ?? [:]
    }
}
