import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing

struct ViewerDocumentWindowSizingTests {
    @MainActor
    @Test func equalPageGeometryPreservesTheWindowAcrossNavigation() {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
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

        #expect(scaleViewerWindow(sizer, window: window, factor: 2, display: display) != nil)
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
    @Test func differentPageGeometryPreservesTheWindow() {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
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
        let firstPageFrame = window.frame
        sizer.fit(
            window: window,
            assetID: assetID,
            sourceGeometry: .points(CGSize(width: 842, height: 595)),
            display: display
        )

        #expect(window.frame == firstPageFrame)
    }

    @MainActor
    @Test func preparingDifferentChromeNeverChangesTheVisibleGeometry() throws {
        let window = makeWindow()
        let sizer = ViewerPresentationGeometryController()
        sizer.configureChrome(shown: true, presentation: nil)
        let frame = window.frame
        let visibleViewport = try sizer.mediaViewport(in: #require(window.contentView?.bounds.size))
        let prepared = try #require(sizer.preparationContentSize(
            window: window,
            sourceGeometry: .points(CGSize(width: 300, height: 600)),
            browsingSessionID: UUID(),
            reservedHeight: 80,
            display: ViewerDisplayContext(
                visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000), backingScale: 1
            )
        ))
        #expect(prepared == CGSize(width: 360, height: 720))
        #expect(sizer.interfaceHeight == 44)
        #expect(try sizer.mediaViewport(in: #require(window.contentView?.bounds.size)) == visibleViewport)
        #expect(window.frame == frame)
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
