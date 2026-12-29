import AppKit
import Testing

@Suite(.serialized)
struct NativeTestApplicationTests {
    private enum InputAcceptanceFailure: Error {
        case expected
    }

    @MainActor
    @Test func nativeWindowKeepsItsScreenWithoutTakingFocus() async throws {
        let application = NSApplication.shared
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 240, height: 160),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        defer {
            window.orderOut(nil)
            window.close()
        }

        NativeTestApplication.present(window)
        #expect(!window.isReleasedWhenClosed)
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while !application.isRunning, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }

        #expect(application.isRunning)
        #expect(window.isVisible)
        #expect(window.screen != nil)
        #expect(application.activationPolicy() == .prohibited)
        #expect(!application.isActive)
        #expect(!window.isKeyWindow)
        if !NativeTestApplication.desktopEnabled {
            #expect(window.alphaValue == 0)
            #expect(window.ignoresMouseEvents)
            #expect(window.animationBehavior == .none)
            #expect(window.collectionBehavior.contains([.transient, .ignoresCycle]))
        }
    }

    @MainActor
    @Test(.disabled(if: NativeTestApplication.desktopEnabled))
    func quietRunRejectsFocusEvenIfATestRequestsIt() async throws {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 240, height: 160),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        defer { window.close() }
        NativeTestApplication.order(window, asKey: true)
        #expect(!window.isReleasedWhenClosed)
        do {
            try await NativeTestApplication.withInputFocus(in: window) {}
            Issue.record("A quiet run accepted a request for focus")
        } catch NativeTestApplication.InputFocusError.desktopRequired {}
        #expect(window.alphaValue == 0)
        #expect(window.ignoresMouseEvents)
        #expect(!window.isKeyWindow)
        #expect(!NSApplication.shared.isActive)
        #expect(NSApplication.shared.activationPolicy() == .prohibited)
    }

    @MainActor
    @Test(.requiresDesktop) func inputAcceptanceRestoresPolicyAndForegroundAfterFailure() async throws {
        let application = NSApplication.shared
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 240, height: 160),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            window.orderOut(nil)
            window.close()
        }
        let previousPolicy = application.activationPolicy()
        let previousForeground = NSWorkspace.shared.frontmostApplication
        var performedInputAcceptance = false

        do {
            try await NativeTestApplication.withInputFocus(in: window) {
                #expect(application.isRunning)
                #expect(application.activationPolicy() == .accessory)
                #expect(application.isActive)
                #expect(application.keyWindow === window)
                #expect(window.isKeyWindow)
                #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier
                    == ProcessInfo.processInfo.processIdentifier)
                performedInputAcceptance = true
                throw InputAcceptanceFailure.expected
            }
            Issue.record("Input acceptance did not propagate its operation failure")
        } catch InputAcceptanceFailure.expected {}

        #expect(performedInputAcceptance)
        #expect(application.activationPolicy() == previousPolicy)
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while ContinuousClock.now < deadline {
            let foreground = NSWorkspace.shared.frontmostApplication
            let restoredForeground = previousForeground.map {
                foreground?.processIdentifier == $0.processIdentifier
            } ?? (foreground != nil && foreground?.processIdentifier != ProcessInfo.processInfo.processIdentifier)
            if restoredForeground, !application.isActive, !window.isKeyWindow {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        let foreground = try #require(NSWorkspace.shared.frontmostApplication)
        #expect(foreground.processIdentifier != ProcessInfo.processInfo.processIdentifier)
        if let previousForeground {
            #expect(foreground.processIdentifier == previousForeground.processIdentifier)
        }
        #expect(!application.isActive)
        #expect(!window.isKeyWindow)
    }
}
