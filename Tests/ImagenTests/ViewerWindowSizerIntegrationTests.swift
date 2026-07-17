import AppKit
@testable import Imagen
import Testing

struct ViewerWindowSizerIntegrationTests {
    @MainActor
    @Test func fitsARealWindowAgainstOneAndTwoXDisplays() {
        let window = makeWindow()
        let sizer = ViewerWindowSizer()
        let retinaDisplay = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 975),
            backingScale: 2
        )

        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/image.tiff"),
            imagePixelSize: CGSize(width: 1920, height: 1080),
            display: retinaDisplay
        )

        let retinaContentSize = window.contentRect(forFrameRect: window.frame).size
        #expect(retinaContentSize == CGSize(width: 960, height: 540))
        #expect(retinaDisplay.visibleFrame.contains(window.frame))

        let standardDisplay = ViewerDisplayContext(
            visibleFrame: CGRect(x: 1600, y: 0, width: 1024, height: 768),
            backingScale: 1
        )
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/image.tiff"),
            imagePixelSize: CGSize(width: 1920, height: 1080),
            display: standardDisplay
        )

        #expect(standardDisplay.visibleFrame.contains(window.frame))
        #expect(window.frame.width > retinaContentSize.width)
        #expect(abs(window.frame.width / window.frame.height - 16.0 / 9.0) < 0.01)
    }

    @MainActor
    @Test func zoomFillsTheSyntheticDisplayUsingARealWindow() {
        let window = makeWindow()
        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/image.png"),
            imagePixelSize: CGSize(width: 800, height: 500),
            display: display
        )

        #expect(sizer.zoom(window: window, factor: 2, display: display))
        #expect(window.frame == display.visibleFrame)
    }

    @MainActor
    @Test func refitsARealWindowWhenNavigationChangesTheImageShape() {
        let window = makeWindow()
        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 1
        )

        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/landscape.png"),
            imagePixelSize: CGSize(width: 1200, height: 800),
            display: display
        )
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/wide.png"),
            imagePixelSize: CGSize(width: 2290, height: 120),
            display: display
        )

        let contentSize = window.contentRect(forFrameRect: window.frame).size
        #expect(abs(contentSize.width / contentSize.height - 2290.0 / 120.0) < 0.05)
        #expect(contentSize.width == display.visibleFrame.width)
        #expect(contentSize.height < ViewerWindowSizingPolicy.minimumViewport.height)
    }

    @MainActor
    @Test func textDocumentsRestoreAComfortableCanvasAfterTinyMedia() {
        let window = makeWindow()
        let sizer = ViewerWindowSizer()
        let display = ViewerDisplayContext(
            visibleFrame: CGRect(x: 0, y: 25, width: 1600, height: 1000),
            backingScale: 2
        )
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/extreme.png"),
            imagePixelSize: CGSize(width: 100, height: 2000),
            display: display
        )
        sizer.fitTextDocument(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/readme.md"),
            display: display
        )

        let contentSize = window.contentRect(forFrameRect: window.frame).size
        #expect(contentSize == CGSize(width: 960, height: 760))
        #expect(window.contentMinSize == CGSize(width: 520, height: 360))
        #expect(display.visibleFrame.contains(window.frame))
    }

    @MainActor
    private func makeWindow() -> NSWindow {
        NSWindow(
            contentRect: CGRect(x: 200, y: 200, width: 800, height: 500),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
    }
}
