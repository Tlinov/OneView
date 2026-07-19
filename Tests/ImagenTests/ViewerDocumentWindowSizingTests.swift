import AppKit
@testable import Imagen
import Testing

struct ViewerDocumentWindowSizingTests {
    @MainActor
    @Test func equalPageGeometryPreservesTheWindowAcrossNavigation() {
        let window = makeWindow()
        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        let assetID = URL(fileURLWithPath: "/tmp/document.pdf")
        let pageSize = CGSize(width: 595, height: 842)

        sizer.fit(
            window: window,
            assetID: assetID,
            sourceGeometry: .points(pageSize),
            display: display
        )
        let fittedFrame = window.frame

        #expect(sizer.zoom(window: window, factor: 2, display: display) != nil)
        let zoomedFrame = window.frame
        #expect(zoomedFrame != fittedFrame)

        sizer.fit(
            window: window,
            assetID: assetID,
            sourceGeometry: .points(pageSize),
            display: display
        )

        #expect(window.frame == zoomedFrame)
    }

    @MainActor
    @Test func differentPageGeometryRefitsTheWindow() {
        let window = makeWindow()
        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        let assetID = URL(fileURLWithPath: "/tmp/mixed-pages.pdf")

        sizer.fit(
            window: window,
            assetID: assetID,
            sourceGeometry: .points(CGSize(width: 595, height: 842)),
            display: display
        )
        sizer.fit(
            window: window,
            assetID: assetID,
            sourceGeometry: .points(CGSize(width: 842, height: 595)),
            display: display
        )

        let contentSize = window.contentRect(forFrameRect: window.frame).size
        #expect(abs(contentSize.width / contentSize.height - 842.0 / 595.0) < 0.001)
        #expect(display.visibleFrame.contains(window.frame))
    }

    @MainActor
    private func makeWindow() -> NSWindow {
        NSWindow(
            contentRect: CGRect(x: 400, y: 300, width: 640, height: 480),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
    }
}
