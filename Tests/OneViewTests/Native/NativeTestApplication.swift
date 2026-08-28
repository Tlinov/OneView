import AppKit

@MainActor
enum NativeTestApplication {
    /// Keeps native evidence attached to WindowServer while the test host
    /// remains unable to take the user's foreground focus.
    static func prepareForVisibleEvidence() {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
    }

    static func present(_ window: NSWindow) {
        prepareForVisibleEvidence()
        window.orderFrontRegardless()
    }
}
