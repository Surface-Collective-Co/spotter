import Foundation
import SpotterCore

/// Auto-find: looking around the network for cameras and switchers, and adding them.
extension AppModel {
    /// Is this device already set up in Spotter?
    func alreadyAdded(_ d: FoundDevice) -> Bool {
        switch d.kind {
        case .camera: return settings.cameras.contains { $0.host == d.host }
        case .switcher: return settings.switcher.host == d.host && settings.switcher.enabled
        case .recorder: return settings.recording.hyperDecks.contains { $0.host == d.host }
        case .encoder: return settings.recording.encoderHost == d.host
        }
    }

    func isOnFactoryPassword(_ id: UUID) -> Bool {
        settings.factoryPasswordCameras.contains(id.uuidString)
    }

    // MARK: - Through Claude

    func findDevicesForClaude(_ a: ToolArgs) async -> ToolResult {
        if a.has("scan_on_start"), let on = a.bool("scan_on_start") { setScanOnLaunch(on) }
        if a.bool("look_again") != false { await findDevices() }
        let list: [[String: Any]] = discoveredDevices.enumerated().map { i, d in
            ["number": i + 1, "kind": d.kind.rawValue,
             "address": d.host, "detail": d.detail, "already_added": alreadyAdded(d)]
        }
        return .json([
            "scanned": lastScanRange ?? NSNull(),
            "note": lastScanNote ?? "",
            "scans_on_start": settings.discovery.scanOnLaunch,
            "devices": list,
            "how_to_add": "Add one with add_found_device, giving its address or number.",
        ])
    }

    func addFoundDeviceForClaude(_ a: ToolArgs) throws -> ToolResult {
        guard let key = a.string("device"), !key.isEmpty else { throw EditProblem("Say which device to add (its address or number).") }
        let device: FoundDevice?
        if let n = a.int("device") ?? Int(key), n >= 1, n <= discoveredDevices.count {
            device = discoveredDevices[n - 1]
        } else {
            device = discoveredDevices.first { $0.host == key }
        }
        guard let d = device else {
            throw EditProblem("No found device matches \"\(key)\". Run find_devices first, then use an address or number from the list.")
        }
        var said = addFoundDevice(d)
        if d.kind == .camera, let name = a.string("name"), !name.isEmpty,
           var cam = settings.cameras.last, cam.host == d.host {
            let before = cam.name
            cam.name = name
            updateCamera(cam, restart: false)
            said = said.replacingOccurrences(of: "Added \(before)", with: "Added \(name)")
        }
        return .text(said)
    }
}
