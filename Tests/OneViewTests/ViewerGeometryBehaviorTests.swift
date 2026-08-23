import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

@MainActor
struct ViewerGeometryBehaviorTests {
    @Test func approvedDefaultRefitsEachNeighbor() {
        let preferences = OneViewPreferences()
        let controller = ViewerPresentationGeometryController(preferences: preferences)
        let window = makeWindow()
        let display = makeDisplay()
        let browsingSessionID = UUID()

        controller.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/landscape.png"),
            browsingSessionID: browsingSessionID,
            sourceGeometry: .pixels(CGSize(width: 1200, height: 800)),
            display: display
        )
        let firstFrame = window.frame
        controller.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/wide.png"),
            browsingSessionID: browsingSessionID,
            sourceGeometry: .pixels(CGSize(width: 1800, height: 300)),
            display: display
        )

        let contentSize = window.contentRect(forFrameRect: window.frame).size
        #expect(preferences.windowBrowsingBehavior == .fitEachFile)
        #expect(window.frame != firstFrame)
        #expect(abs(contentSize.width / contentSize.height - 6) < 0.01)
    }

    @Test func keepSizeAppliesOnlyInsideOneBrowsingSession() {
        let preferences = OneViewPreferences()
        preferences.windowBrowsingBehavior = .keepSize
        let controller = ViewerPresentationGeometryController(preferences: preferences)
        let window = makeWindow()
        let display = makeDisplay()
        let firstSession = UUID()

        controller.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/first.png"),
            browsingSessionID: firstSession,
            sourceGeometry: .pixels(CGSize(width: 800, height: 500)),
            display: display
        )
        let firstFrame = window.frame
        controller.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/neighbor.png"),
            browsingSessionID: firstSession,
            sourceGeometry: .pixels(CGSize(width: 1800, height: 300)),
            display: display
        )
        #expect(window.frame == firstFrame)

        controller.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/new-open.png"),
            browsingSessionID: UUID(),
            sourceGeometry: .pixels(CGSize(width: 300, height: 1200)),
            display: display
        )
        #expect(window.frame != firstFrame)
    }

    @Test func failureKeepsTheLastUsefulWindowSize() {
        let controller = ViewerPresentationGeometryController()
        let window = makeWindow()
        let display = makeDisplay()
        controller.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/visible.png"),
            browsingSessionID: UUID(),
            sourceGeometry: .pixels(CGSize(width: 1200, height: 800)),
            display: display
        )
        let usefulFrame = window.frame

        controller.fitFailure(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/broken.png"),
            browsingSessionID: UUID(),
            display: display
        )

        #expect(window.frame == usefulFrame)
    }

    @Test func canvasOnlyZoomLeavesMediaAndTextWindowGeometryAlone() {
        let preferences = OneViewPreferences()
        preferences.zoomBehavior = .canvasOnly
        let controller = ViewerPresentationGeometryController(preferences: preferences)
        let window = makeWindow()
        let display = makeDisplay()
        controller.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/image.png"),
            sourceGeometry: .pixels(CGSize(width: 800, height: 500)),
            display: display
        )
        let mediaFrame = window.frame

        #expect(
            scaleViewerWindow(controller, window: window, factor: 1.25, display: display) == nil
        )
        #expect(window.frame == mediaFrame)

        controller.fitTextDocument(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/readme.md"),
            display: display
        )
        let textFrame = window.frame
        #expect(controller.planTextDocumentScale(
            window: window,
            magnification: 1.25,
            display: display
        ) == nil)
        #expect(window.frame == textFrame)
    }

    private func makeWindow() -> NSWindow {
        NSWindow(
            contentRect: CGRect(x: 200, y: 200, width: 800, height: 500),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
    }

    private func makeDisplay() -> ViewerDisplayContext {
        ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 2400, height: 1800),
            backingScale: 1
        )
    }
}
