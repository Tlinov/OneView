import AppKit
import Testing

@Suite(.serialized)
struct NativeTestApplicationTests {
    @MainActor
    @Test func visibleNativeEvidenceLeavesTheTestHostInTheBackground() {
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

        #expect(window.isVisible)
        #expect(window.screen != nil)
        #expect(application.activationPolicy() == .prohibited)
        #expect(!application.isActive)
        #expect(!window.isKeyWindow)
    }
}
