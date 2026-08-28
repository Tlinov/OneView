import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

extension ViewerGeometryControllerTests {
    @MainActor
    @Test func fullScreenKeepsTheReadableTextFloorWhileAppKitOwnsTheWindowFrame() throws {
        let window = TextScaleFullScreenTestWindow(
            contentRect: CGRect(x: 200, y: 200, width: 800, height: 500),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let sizer = ViewerPresentationGeometryController()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1800, height: 1400),
            backingScale: 2
        )
        sizer.fitTextDocument(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/full-screen-floor.md"),
            display: display
        )
        let minimumMagnification = try #require(sizer.resolveTextDocumentMagnification(
            window: window,
            requestedMagnification: 0.1,
            display: display
        ))
        window.setFrame(display.visibleFrame, display: false)
        window.reportsFullScreen = true
        let fullScreenFrame = window.frame

        let plan = try #require(sizer.planTextDocumentScale(
            window: window,
            magnification: 0.1,
            display: display
        ))
        #expect(plan.sourceFrame == fullScreenFrame)
        #expect(plan.targetFrame == fullScreenFrame)
        #expect(plan.documentMagnification == minimumMagnification)
        #expect(plan.appKitOwnsWindowFrame)

        let committed = try #require(sizer.commitTextDocumentScale(
            window: window,
            plan: plan,
            display: display
        ))
        #expect(window.frame == fullScreenFrame)
        #expect(committed.documentMagnification == minimumMagnification)

        window.reportsFullScreen = false
        #expect(sizer.commitTextDocumentScale(
            window: window,
            plan: plan,
            display: display
        ) == nil)
    }
}

@MainActor
private final class TextScaleFullScreenTestWindow: NSWindow {
    var reportsFullScreen = false

    override var styleMask: NSWindow.StyleMask {
        get {
            reportsFullScreen ? super.styleMask.union(.fullScreen) : super.styleMask
        }
        set {
            super.styleMask = reportsFullScreen ? newValue.subtracting(.fullScreen) : newValue
        }
    }
}
