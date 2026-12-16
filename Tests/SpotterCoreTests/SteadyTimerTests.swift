import AppKit
import XCTest
@testable import SpotterCore

final class SteadyTimerTests: XCTestCase {
    /// The mode the Mac is in while a mouse button is held (a joystick, a slider) or a menu is open.
    @MainActor
    func testKeepsGoingWhileTheMouseIsHeld() {
        _ = NSApplication.shared // sets up that mode, as in the real app
        var ticks = 0
        let timer = Timer.steady(every: 0.02) { ticks += 1 }
        defer { timer.invalidate() }
        let end = Date().addingTimeInterval(0.5)
        while Date() < end { RunLoop.main.run(mode: .eventTracking, before: end) }
        XCTAssertGreaterThan(ticks, 5)
    }
}
