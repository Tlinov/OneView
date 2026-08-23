import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

@Suite(.serialized)
struct ViewerWindowChromeIntegrationTests {
    @MainActor
    @Test func windowButtonsFollowTheSharedViewerChromeState() throws {
        let viewer = ViewerModel()
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )
        let window = try #require(application.windows.first {
            !existingWindows.contains(ObjectIdentifier($0))
        })
        defer {
            window.orderOut(nil)
            window.close()
        }
        let buttons = viewerWindowButtons(in: window)

        #expect(viewer.showsChrome)
        #expect(buttons.count == 3)
        #expect(buttons.allSatisfy { !$0.isHidden })

        viewer.handlePrimaryMediaClick()

        #expect(!viewer.showsChrome)
        #expect(!buttons.contains { !$0.isHidden })

        viewer.handlePrimaryMediaClick()

        #expect(viewer.showsChrome)
        #expect(buttons.allSatisfy { !$0.isHidden })
    }

    @MainActor
    private func viewerWindowButtons(in window: NSWindow) -> [NSButton] {
        [
            NSWindow.ButtonType.closeButton,
            .miniaturizeButton,
            .zoomButton,
        ].compactMap(window.standardWindowButton)
    }
}
