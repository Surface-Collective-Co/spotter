import Foundation

/// Where Claude reaches each setting. Every stored setting is listed here, either with the tool
/// that changes it or with the reason it stays on the Mac. `ConnectorCoverageTests` fails when a
/// new setting is added without an entry, so the connector keeps up with the app.
public enum ConnectorCoverage {
    public enum Reach: Equatable {
        /// Changed with this tool (and shown by get_spotter).
        case tool(String)
        /// Not changed through Claude, for this reason (in plain words for the person).
        case onTheMac(String)
        /// Kept by Spotter itself (ids, bookkeeping), not something anyone sets.
        case internalOnly
    }

    static let pairing = "Pairing phones, turning on the phone and Claude connection, and signing Claude in happen on the Mac (Setup → Phone), so nobody can let themselves in, or lock Claude out, from a chat."

    /// "Type.property" → where it's reached.
    public static let fields: [String: Reach] = [
        // Spotter's settings
        "SpotterSettings.cameras": .tool("change_camera"),
        "SpotterSettings.jobs": .tool("set_camera_job"),
        "SpotterSettings.followFraming": .tool("set_camera_job"),
        "SpotterSettings.switcher": .tool("change_switcher"),
        "SpotterSettings.mode": .tool("set_service_moment"),
        "SpotterSettings.recoveryShots": .tool("change_service_settings"),
        "SpotterSettings.cues": .tool("set_service_cues"),
        "SpotterSettings.worshipHoldSeconds": .tool("change_service_settings"),
        "SpotterSettings.proPresenterAddress": .tool("change_service_settings"),
        "SpotterSettings.cueSync": .tool("change_service_settings"),
        "SpotterSettings.remoteControl": .tool("change_service_settings"),
        "SpotterSettings.companion": .onTheMac(pairing),
        "SpotterSettings.ai": .tool("change_service_settings"),
        "SpotterSettings.programFeed": .tool("change_service_settings"),
        "SpotterSettings.learn": .tool("learn_mode"),
        "LearnConfig.quietLearning": .tool("learn_mode"),
        "LearnConfig.adoptChanges": .tool("learn_mode"),
        "SpotterSettings.directorPreferences": .tool("change_service_settings"),
        "LearnedDirectorConfig.cameraWeights": .tool("change_service_settings"),
        "LearnedDirectorConfig.transitionWeights": .tool("change_service_settings"),
        "LearnedDirectorConfig.modeHoldSeconds": .tool("change_service_settings"),
        "SpotterSettings.discovery": .tool("find_devices"),
        "DiscoveryConfig.scanOnLaunch": .tool("find_devices"),
        "SpotterSettings.factoryPasswordCameras": .internalOnly,
        "SpotterSettings.recording": .tool("change_recording"),
        "RecordingConfig.hyperDecks": .tool("change_recording"),
        "RecordingConfig.atemRecords": .tool("change_recording"),
        "RecordingConfig.atemStreams": .tool("change_recording"),
        "RecordingConfig.lowDiskMinutes": .tool("change_recording"),
        "RecordingConfig.warnsWhenSilent": .tool("change_recording"),
        "RecordingConfig.silentSeconds": .tool("change_recording"),
        "RecordingConfig.encoderHost": .tool("change_recording"),
        "RecordingConfig.encoderPort": .tool("change_recording"),
        "SpotterSettings.voice": .tool("change_voice"),
        "VoiceConfig.mode": .tool("change_voice"),
        "VoiceConfig.inputID": .tool("change_voice"),
        "VoiceConfig.inputName": .tool("change_voice"),
        "VoiceConfig.calls": .tool("change_voice"),
        "VoiceCallName.number": .tool("change_voice"),
        "VoiceCallName.name": .tool("change_voice"),
        "HyperDeckConfig.id": .internalOnly,
        "HyperDeckConfig.name": .tool("change_recording"),
        "HyperDeckConfig.host": .tool("change_recording"),
        "HyperDeckConfig.port": .tool("change_recording"),

        // Each camera
        "CameraConfig.id": .internalOnly,
        "CameraConfig.name": .tool("change_camera"),
        "CameraConfig.kind": .tool("add_camera"),
        "CameraConfig.make": .tool("change_camera"),
        "CameraConfig.host": .tool("change_camera"),
        "CameraConfig.viscaPort": .tool("change_camera"),
        "CameraConfig.framing": .tool("change_camera"),
        "CameraConfig.streamURL": .tool("change_camera"),
        "CameraConfig.username": .tool("change_camera"),
        "CameraConfig.switcherInput": .tool("change_camera"),
        "CameraConfig.maxPanSpeed": .tool("change_camera"),
        "CameraConfig.maxTiltSpeed": .tool("change_camera"),
        "CameraConfig.invertPan": .tool("change_camera"),
        "CameraConfig.invertTilt": .tool("change_camera"),
        "CameraConfig.shots": .tool("save_shot"),
        "CameraConfig.moves": .tool("save_move"),
        "CameraConfig.stageZone": .tool("change_camera"),
        "CameraConfig.framingVerticalOffset": .tool("change_camera"),
        "CameraConfig.framingSizeOffset": .tool("change_camera"),
        "CameraConfig.lens": .tool("learn_the_room"),
        "CameraConfig.idleShotID": .tool("change_camera"),
        "CameraConfig.looks": .tool("camera_looks"),
        "CameraConfig.operatingBounds": .tool("change_camera"),
        "CameraBoundsConfig.panMin": .tool("change_camera"),
        "CameraBoundsConfig.panMax": .tool("change_camera"),
        "CameraBoundsConfig.tiltMin": .tool("change_camera"),
        "CameraBoundsConfig.tiltMax": .tool("change_camera"),
        "CameraBoundsConfig.zoomMin": .tool("change_camera"),
        "CameraBoundsConfig.zoomMax": .tool("change_camera"),
        "CameraConfig.learnedMotion": .tool("change_camera"),
        "LearnedMotionConfig.onAirMaxSpeed": .tool("change_camera"),
        "LearnedMotionConfig.onAirAcceleration": .tool("change_camera"),
        "LearnedMotionConfig.onAirSmoothness": .tool("change_camera"),
        "LearnedMotionConfig.onAirZoomSpeed": .tool("change_camera"),
        "LearnedMotionConfig.relaxedMaxSpeed": .tool("change_camera"),
        "LearnedMotionConfig.relaxedAcceleration": .tool("change_camera"),
        "LearnedMotionConfig.relaxedSmoothness": .tool("change_camera"),
        "LearnedMotionConfig.glideSpeed": .tool("change_camera"),
        "LearnedMotionConfig.panStart": .tool("change_camera"),
        "LearnedMotionConfig.speedZones": .tool("change_camera"),
        "LearnedMotionConfig.modeSpeedScales": .tool("change_camera"),
        "LearnedMotionConfig.actionPan": .tool("change_camera"),
        "LearnedMotionConfig.actionTilt": .tool("change_camera"),
        "LearnedMotionConfig.actionZoom": .tool("change_camera"),
        "LearnedSpeedZone.pan": .tool("change_camera"),
        "LearnedSpeedZone.radius": .tool("change_camera"),
        "LearnedSpeedZone.speedScale": .tool("change_camera"),

        // Color and brightness: a saved look holds whatever the camera was set to
        "SavedLook.id": .internalOnly,
        "SavedLook.name": .tool("camera_looks"),
        "SavedLook.picture": .tool("camera_looks"),
        "PictureSettings.whiteBalance": .tool("change_camera_picture"),
        "PictureSettings.exposure": .tool("change_camera_picture"),
        "PictureSettings.backlight": .tool("change_camera_picture"),
        "PictureSettings.warmth": .tool("change_camera_picture"),
        "PictureSettings.tint": .tool("change_camera_picture"),
        "PictureSettings.red": .tool("change_camera_picture"),
        "PictureSettings.blue": .tool("change_camera_picture"),
        "PictureSettings.colorStrength": .tool("change_camera_picture"),
        "PictureSettings.brightness": .tool("change_camera_picture"),
        "PictureSettings.iris": .tool("change_camera_picture"),
        "PictureSettings.shutter": .tool("change_camera_picture"),
        "PictureSettings.gain": .tool("change_camera_picture"),

        // A camera's stage area
        "StageZone.minX": .tool("change_camera"),
        "StageZone.maxX": .tool("change_camera"),
        "StageZone.minY": .tool("change_camera"),
        "StageZone.maxY": .tool("change_camera"),
        "StageZone.pinned": .tool("change_camera"),

        // Saved shots, moves and cues
        "SavedShot.id": .internalOnly,
        "SavedShot.name": .tool("rename_shot"),
        "SavedShot.position": .tool("save_shot"),
        "SavedShot.place": .tool("save_shot"),
        "SavedMove.id": .internalOnly,
        "SavedMove.name": .tool("save_move"),
        "SavedMove.start": .tool("save_move"),
        "SavedMove.end": .tool("save_move"),
        "SavedMove.seconds": .tool("save_move"),
        "SavedMove.ending": .tool("save_move"),
        "ServiceCue.id": .internalOnly,
        "ServiceCue.title": .tool("set_service_cues"),
        "ServiceCue.mode": .tool("set_service_cues"),
        "ServiceCue.shot": .tool("set_service_cues"),
        "ServiceCue.move": .tool("set_service_cues"),
        "ServiceCue.planningItemID": .onTheMac("Importing from Planning Center needs its secret key, so it's done on the Mac (Service desk → Import plan). Claude can still write the cue list itself."),
        "ServiceCue.presentation": .tool("run_cues"),
        "ServiceCue.presentationID": .tool("run_cues"),
        "ServiceCue.slide": .tool("run_cues"),

        // Switcher
        "SwitcherConfig.enabled": .tool("change_switcher"),
        "SwitcherConfig.make": .tool("change_switcher"),
        "SwitcherConfig.host": .tool("change_switcher"),
        "SwitcherConfig.port": .tool("change_switcher"),
        "SwitcherConfig.me": .tool("change_switcher"),
        "SwitcherConfig.tallyPort": .tool("change_switcher"),
        "SwitcherConfig.smoothTakes": .tool("change_switcher"),
        "SwitcherConfig.transitionFrames": .tool("change_switcher"),
        "SwitcherConfig.extraSources": .tool("change_switcher"),
        "SwitcherConfig.lowerThirdKey": .tool("change_switcher"),
        "SwitcherConfig.extraKeys": .tool("change_switcher"),
        "SwitcherConfig.autoSwitchWorship": .tool("change_switcher"),
        "SwitcherConfig.autoSwitchInvitation": .tool("change_switcher"),
        "SwitcherConfig.modeBasedTransitions": .tool("change_switcher"),
        "SwitcherConfig.holdCamerasOnInput": .tool("change_switcher"),
        "SwitcherConfig.keyRepair": .tool("change_switcher"),
        "KeyRepairConfig.enabled": .tool("change_switcher"),
        "KeyRepairConfig.key": .tool("change_switcher"),
        "KeyRepairConfig.blend": .tool("change_switcher"),
        "KeyRepairConfig.input": .tool("change_switcher"),
        "KeyRepairConfig.controlBank": .tool("change_switcher"),
        "KeyRepairConfig.controlNumber": .tool("change_switcher"),
        "KeyRepairConfig.atemLook": .tool("change_switcher"),

        // Following ProPresenter
        "CueSyncConfig.enabled": .tool("change_service_settings"),
        "CueSyncConfig.host": .internalOnly,  // the old way of giving ProPresenter's address
        "CueSyncConfig.port": .internalOnly,
        "CueSyncConfig.worshipKeywords": .tool("change_service_settings"),
        "CueSyncConfig.preachingKeywords": .tool("change_service_settings"),
        "CueSyncConfig.announcementsKeywords": .tool("change_service_settings"),
        "CueSyncConfig.prayerKeywords": .tool("change_service_settings"),
        "CueSyncConfig.invitationKeywords": .tool("change_service_settings"),
        "CueSyncConfig.worshipKeyer": .tool("change_service_settings"),

        // The rest
        "RemoteControlConfig.enabled": .tool("change_service_settings"),
        "RemoteControlConfig.port": .tool("change_service_settings"),
        "ProgramFeedConfig.enabled": .tool("change_service_settings"),
        "ProgramFeedConfig.input": .tool("change_service_settings"),
        "ProgramFeedConfig.format": .tool("change_service_settings"),
        "ClaudeConfig.monthlyCapDollars": .tool("change_service_settings"),
        "ClaudeConfig.spent": .internalOnly,
        "CompanionConfig.enabled": .onTheMac(pairing),
        "CompanionConfig.port": .onTheMac(pairing),
        "CompanionConfig.devices": .onTheMac(pairing),
        "CompanionConfig.anywhere": .onTheMac(pairing),
        "CompanionConfig.relayURL": .onTheMac(pairing),
        "CompanionConfig.siteID": .onTheMac(pairing),
        "CompanionConfig.claudeGrants": .onTheMac(pairing),
    ]

    /// Things that aren't stored settings but stay on the Mac too, for get_spotter to say.
    public static let alsoOnTheMac = [
        "Where an ATEM, Web Presenter or Streaming Encoder streams to, and its stream key, are set with Blackmagic's own software. Spotter never keeps the key.",
        "Camera passwords and the Claude key for Spotter's own AI features are typed on the Mac, so they never pass through a chat.",
    ]

    /// Plain list for get_spotter: what Claude can't do, and why.
    public static var notThroughClaude: [String] {
        var reasons: [String] = []
        for case .onTheMac(let why) in fields.values.sorted(by: { "\($0)" < "\($1)" }) where !reasons.contains(why) {
            reasons.append(why)
        }
        return reasons + alsoOnTheMac
    }
}
