import AppKit
import SwiftUI

@main
struct SpotterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @State private var updates = Updates()

    var body: some Scene {
        WindowGroup("Spotter") {
            MainView()
                .environment(model)
                .environment(updates)
                .frame(minWidth: 820, minHeight: 560)
                .preferredColorScheme(.dark)
                .onAppear {
                    delegate.model = model
                    model.start()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updates.checkNow() }
            }
        }

        Window("Spotter Service", id: "service") {
            ServiceDesk()
                .environment(model)
                .frame(minWidth: 640, minHeight: 520)
                .preferredColorScheme(.dark)
        }

        Window("Spotter Learn", id: "learn") {
            LearnView()
                .environment(model)
                .frame(minWidth: 720, minHeight: 520)
                .preferredColorScheme(.dark)
        }

        Window("Spotter Setup", id: "setup") {
            SetupView()
                .environment(model)
                .environment(updates)
                .frame(minWidth: 780, minHeight: 520)
                .preferredColorScheme(.dark)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // For checking the layout: SPOTTER_TEST_WINDOW=820x560 opens the main window at that size.
        guard let spec = ProcessInfo.processInfo.environment["SPOTTER_TEST_WINDOW"] else { return }
        let parts = spec.split(separator: "x").compactMap { Double($0) }
        guard parts.count == 2 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.title != "Spotter Setup" }) else { return }
            w.setContentSize(NSSize(width: parts[0], height: parts[1]))
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { model?.shutdown() }
        // Give the stop commands a moment to reach the cameras.
        Thread.sleep(forTimeInterval: 0.3)
    }
}
