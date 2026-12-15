import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

extension ViewerWindowMorphIntegrationTests {
    @MainActor
    @Test func fullScreenLeavesTheCurrentWindowShapeUntouched() {
        let window = ReportedFullScreenWindow(
            contentRect: CGRect(x: 200, y: 200, width: 700, height: 480),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let controller = ViewerPresentationGeometryController(shouldReduceMotion: { false })
        controller.attach(to: window)
        let browsingSessionID = UUID()
        _ = controller.fitPresentedImage(
            .asset(URL(fileURLWithPath: "/tmp/full-screen-first.png")),
            sourceGeometry: .points(CGSize(width: 700, height: 480)),
            browsingSessionID: browsingSessionID
        )
        NativeTestApplication.order(window)
        window.reportsFullScreen = true
        let frame = window.frame
        let preparationViewport = controller.preparationContentSize(
            window: window,
            sourceGeometry: .points(CGSize(width: 360, height: 900)),
            browsingSessionID: browsingSessionID
        )
        let contentSize = window.contentRect(forFrameRect: frame).size
        #expect(preparationViewport == contentSize)

        let viewport = controller.fitPresentedImage(
            .asset(URL(fileURLWithPath: "/tmp/full-screen-second.png")),
            sourceGeometry: .points(CGSize(width: 360, height: 900)),
            browsingSessionID: browsingSessionID
        )

        #expect(window.frame == frame)
        #expect(viewport == window.contentRect(forFrameRect: frame).size)
    }
}

@MainActor
private final class ReportedFullScreenWindow: NSWindow {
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
