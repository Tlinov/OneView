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

    /// Input acceptance uses an actual key window and restores the user's app
    /// when the scoped native responder journey finishes, including failures.
    static func withInputFocus<Result>(
        in window: NSWindow, operation: @MainActor () async throws -> Result
    ) async throws -> Result {
        let application = NSApplication.shared
        let previousPolicy = application.activationPolicy()
        let previousForeground = NSWorkspace.shared.frontmostApplication
        defer {
            let ownsForeground = NSWorkspace.shared.frontmostApplication?.processIdentifier
                == ProcessInfo.processInfo.processIdentifier
            _ = application.setActivationPolicy(previousPolicy)
            if ownsForeground, previousForeground?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                _ = previousForeground?.activate(options: [])
            }
        }
        guard application.setActivationPolicy(.accessory) else {
            throw InputFocusError.activationPolicyRejected
        }
        window.makeKeyAndOrderFront(nil)
        // Establish the native responder window directly. Application
        // activation is cooperative and need not grant foreground ownership.
        window.makeKey()
        await Task.yield()
        if application.keyWindow !== window {
            application.activate()
            window.makeKeyAndOrderFront(nil)
            window.makeKey()
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while application.keyWindow !== window || !window.isKeyWindow {
            guard ContinuousClock.now < deadline else {
                throw InputFocusError.keyWindowUnavailable(inputFocusDiagnostic(window))
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        return try await operation()
    }

    private static func inputFocusDiagnostic(_ window: NSWindow) -> String {
        let application = NSApplication.shared
        let mode = String(describing: CFRunLoopCopyCurrentMode(CFRunLoopGetMain()))
        return "running=\(application.isRunning), scheduled=\(scheduledRunLoop), active=\(application.isActive), "
            + "policy=\(application.activationPolicy().rawValue), canKey=\(window.canBecomeKey), "
            + "visible=\(window.isVisible), isKey=\(window.isKeyWindow), "
            + "keyWindow=\(String(describing: application.keyWindow?.windowNumber)), "
            + "window=\(window.windowNumber), mode=\(mode), "
            + "foreground=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil")"
    }

    private enum InputFocusError: Error {
        case activationPolicyRejected
        case keyWindowUnavailable(String)
    }
}
