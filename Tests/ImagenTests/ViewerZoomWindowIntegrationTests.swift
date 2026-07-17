import AppKit
@testable import Imagen
import Testing

struct ViewerZoomWindowIntegrationTests {
    @MainActor
    @Test func minimumWindowKeepsAPortraitCanvasFittedWhenZoomingOut() {
        let window = NSWindow(
            contentRect: CGRect(x: 200, y: 200, width: 800, height: 500),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let scrollView = ImageCanvasScrollView(frame: window.contentView?.bounds ?? .zero)
        let imageSize = CGSize(width: 332, height: 568)
        scrollView.documentView = NSView(frame: CGRect(origin: .zero, size: imageSize))
        scrollView.imagePointSize = imageSize
        window.contentView = scrollView

        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        sizer.fit(
            window: window,
            presentationID: .asset(URL(fileURLWithPath: "/tmp/portrait.png")),
            sourceGeometry: .pixels(imageSize),
            display: display
        )
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()
        let fittedFrame = window.frame
        scrollView.resizeWindow = { factor in
            sizer.zoom(window: window, factor: factor, display: display)
        }

        scrollView.zoom(by: 0.8)
        scrollView.layoutSubtreeIfNeeded()

        let fittedMagnification = ImageDisplayGeometry.fittedMagnification(
            imageSize: imageSize,
            viewport: scrollView.contentSize
        )
        #expect(window.frame == fittedFrame)
        #expect(abs(scrollView.magnification - fittedMagnification) < 0.001)
    }
}
