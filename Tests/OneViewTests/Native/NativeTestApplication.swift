import AppKit

@MainActor
enum NativeTestApplication {
    private static var scheduledRunLoop = false

    /// Keeps native evidence attached to WindowServer while the test host
    /// remains unable to take the user's foreground focus.
    static func prepareForVisibleEvidence() {
        let application = NSApplication.shared
        _ = application.setActivationPolicy(.prohibited)
        guard !application.isRunning, !scheduledRunLoop else { return }
        scheduledRunLoop = true
        // AppKit can stop an inner CFRunLoop when an event arrives. Swift's
        // async-main loop then exits with unfinished tests (swiftlang/swift#91716).
        // Native tests need the same NSApplication event-loop owner as the app.
        // Enter from CFRunLoop, not a main-queue block: that block would hold
        // the serial queue and prevent async test continuations from running.
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
            MainActor.assumeIsolated { application.run() }
        }
    }

    static func present(_ window: NSWindow) {
        prepareForVisibleEvidence()
        window.orderFrontRegardless()
    }
}
