import AppKit

@MainActor
enum NativeEvidenceApplication {
    static func present(_ window: NSWindow) {
        let application = NSApplication.shared
        _ = application.setActivationPolicy(.regular)
        application.activate()
        window.orderFrontRegardless()
        window.makeKey()
    }

    static func activate() {
        let application = NSApplication.shared
        _ = application.setActivationPolicy(.regular)
        application.activate()
    }
}
