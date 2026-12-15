import AppKit
import Testing

@Suite(.serialized)
struct NativeTestApplicationTests {
    private enum InputAcceptanceFailure: Error {
        case expected
    }

    @MainActor
    @Test func visibleNativeEvidenceLeavesTheTestHostInTheBackground() async throws {
        let application = NSApplication.shared
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 240, height: 160),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            window.orderOut(nil)
            window.close()
        }

        NativeTestApplication.present(window)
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
    }

    @MainActor
    @Test func inputAcceptanceRestoresPolicyAndForegroundAfterFailure() async throws {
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
