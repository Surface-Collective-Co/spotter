import Foundation
import Observation
import Sparkle

/// Keeps Spotter up to date from the update server its release was built for.
/// Checks every few hours, downloads quietly, and installs only when Spotter quits,
/// so an update can never interrupt a service.
@Observable
@MainActor
final class Updates: NSObject, SPUUpdaterDelegate {
    /// The version that has downloaded and will install next time Spotter closes.
    private(set) var readyVersion: String?
    private(set) var lastProblem: String?

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    /// Sparkle's "install it now and reopen Spotter", kept for the Install now button.
    @ObservationIgnored private var installNowBlock: (() -> Void)?

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    var currentBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }

    /// For testing updates: SPOTTER_UPDATE_FEED=<feed address> checks there instead, straight away.
    @ObservationIgnored private let testFeed = ProcessInfo.processInfo.environment["SPOTTER_UPDATE_FEED"]

    /// Whether this copy updates itself: only release builds carry an update feed and key.
    var isOn: Bool { controller != nil }

    override init() {
        super.init()
        // Test copies (pointed at test settings) never update themselves, unless testing updates.
        guard ProcessInfo.processInfo.environment["SPOTTER_SETTINGS"] == nil || testFeed != nil else { return }
        // Copies built from the source (not a release) have no feed or key, so they don't update.
        let info = Bundle.main.infoDictionary ?? [:]
        let feed = (info["SUFeedURL"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let key = (info["SUPublicEDKey"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, testFeed != nil || !feed.isEmpty else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        if testFeed != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.controller?.updater.checkForUpdatesInBackground()
            }
        }
    }

    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        ProcessInfo.processInfo.environment["SPOTTER_UPDATE_FEED"]
    }

    /// "Install now" pressed: Spotter closes, updates and opens again by itself.
    func installNow() {
        guard let block = installNowBlock else { return }
        installNowBlock = nil
        block()
    }

    /// "Check for updates" pressed: shows Sparkle's own window with the answer.
    func checkNow() { controller?.checkForUpdates(nil) }

    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                             immediateInstallationBlock: @escaping () -> Void) -> Bool {
        let display = item.displayVersionString, build = item.versionString
        MainActor.assumeIsolated {
            // Same version name as now? Tell them apart by build number.
            readyVersion = display == currentVersion ? "\(display) (build \(build))" : display
            installNowBlock = immediateInstallationBlock
        }
        return true  // keep it for when Spotter quits
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let code = (error as NSError).code
        // "No update found" also arrives here; it isn't a problem.
        guard code != Int(SUError.noUpdateError.rawValue) else { return }
        let text = error.localizedDescription
        MainActor.assumeIsolated { lastProblem = text }
    }
}
