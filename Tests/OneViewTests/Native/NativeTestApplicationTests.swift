import AppKit
import Testing

@Suite(.serialized)
struct NativeTestApplicationTests {
    @MainActor
    @Test func visibleNativeEvidenceLeavesTheTestHostInTheBackground() async throws {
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
}
