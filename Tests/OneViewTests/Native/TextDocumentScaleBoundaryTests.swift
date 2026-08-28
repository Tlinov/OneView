import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

extension ViewerGeometryControllerTests {
    @MainActor
    @Test func fullScreenLeavesTextWindowGeometryEntirelyToAppKit() {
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
        window.setFrame(display.visibleFrame, display: false)
        window.reportsFullScreen = true
        let fullScreenFrame = window.frame

        #expect(sizer.resolveWindowMagnification(
            window: window,
            requestedMagnification: 0.1,
            display: display
        ) == nil)
        #expect(sizer.planWindowScale(
            window: window,
            magnification: 0.1,
            display: display
        ) == nil)
        #expect(window.frame == fullScreenFrame)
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
