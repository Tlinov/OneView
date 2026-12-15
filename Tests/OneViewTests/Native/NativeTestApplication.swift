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
        var previousForeground = NSWorkspace.shared.frontmostApplication
        var focusObservers: [NSObjectProtocol] = []
        defer {
            for observer in focusObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            let ownsForeground = NSWorkspace.shared.frontmostApplication?.processIdentifier
                == ProcessInfo.processInfo.processIdentifier
            let restoresForeground = ownsForeground
                && previousForeground?.processIdentifier != ProcessInfo.processInfo.processIdentifier
            if restoresForeground, let previousForeground {
                application.yieldActivation(to: previousForeground)
            }
            _ = application.setActivationPolicy(previousPolicy)
            if restoresForeground {
                _ = previousForeground?.activate(options: [])
            }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        if !application.isRunning {
            prepareForVisibleEvidence()
            while !application.isRunning {
                guard ContinuousClock.now < deadline else {
                    throw InputFocusError.keyWindowUnavailable(inputFocusDiagnostic(window))
                }
                await Task.yield()
            }
            previousForeground = NSWorkspace.shared.frontmostApplication
        }
        guard application.setActivationPolicy(.accessory) else {
            throw InputFocusError.activationPolicyRejected
        }
        // A CLI test host has no foreground donor for cooperative activation.
        // Input acceptance explicitly owns focus only for this restored scope.
        application.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        while !application.isActive || application.keyWindow !== window || !window.isKeyWindow {
            guard ContinuousClock.now < deadline else {
                throw InputFocusError.keyWindowUnavailable(inputFocusDiagnostic(window))
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        let reclaimFocus: @Sendable (Notification) -> Void = { [weak window] _ in
            MainActor.assumeIsolated {
                guard let window, window.isVisible else { return }
                application.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            }
        }
        focusObservers = [
            (NSApplication.didResignActiveNotification, application as AnyObject),
            (NSWindow.didResignKeyNotification, window as AnyObject),
        ].map { NotificationCenter.default.addObserver(forName: $0.0, object: $0.1, queue: .main, using: reclaimFocus) }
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
