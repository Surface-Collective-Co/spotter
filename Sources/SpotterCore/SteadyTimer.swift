import AppKit

extension Timer {
    /// A repeating timer on the main thread that keeps going while a mouse button is held down or a
    /// menu is open. A plain `scheduledTimer` stops then, which froze the picture and the ON AIR
    /// labels for as long as someone held the joystick.
    public static func steady(every seconds: TimeInterval, _ tick: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: true) { _ in MainActor.assumeIsolated { tick() } }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}
