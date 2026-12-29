import AppKit
import Testing

extension Trait where Self == ConditionTrait {
    static var requiresDesktop: Self {
        .enabled(if: NativeTestApplication.desktopEnabled, "Needs a visible desktop. Run make test-ui.")
    }
}

@MainActor
enum NativeTestApplication {
    nonisolated static let desktopEnabled = ProcessInfo.processInfo.environment["ONEVIEW_TEST_DESKTOP"] == "1"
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
        order(window)
    }

    /// Ordering a fixture must not start a second event loop. AppKit's run
    /// loop changes when WebKit lays out and measures the document.
    static func order(_ window: NSWindow, asKey: Bool = false) {
        // Swift owns the fixture through close(). AppKit's default for a
        // standalone NSWindow would release it again when the pool drains.
        window.isReleasedWhenClosed = false
        if !desktopEnabled {
            let application = NSApplication.shared
            guard application.activationPolicy() == .prohibited || application.setActivationPolicy(.prohibited) else {
                Issue.record("Could not prevent test host activation")
                return
            }
            // Keep the screen, scale and layout of a real window. Set these
            // before ordering so even the first frame cannot cover the desktop.
            window.animationBehavior = .none
            window.ignoresMouseEvents = true
            window.alphaValue = 0
            window.collectionBehavior.formUnion([.transient, .ignoresCycle])
            window.orderBack(nil)
        } else if asKey {
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFrontRegardless()
        }
    }

    /// Input acceptance uses an actual key window and restores the user's app
    /// when the scoped native responder journey finishes, including failures.
    static func withInputFocus<Result>(
        in window: NSWindow, operation: @MainActor () async throws -> Result
    ) async throws -> Result {
        guard desktopEnabled else { throw InputFocusError.desktopRequired }
        let application = NSApplication.shared
        let previousPolicy = application.activationPolicy()
        var previousForeground = NSWorkspace.shared.frontmostApplication
        defer {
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

    enum InputFocusError: Error {
        case desktopRequired
        case activationPolicyRejected
        case keyWindowUnavailable(String)
    }
}
