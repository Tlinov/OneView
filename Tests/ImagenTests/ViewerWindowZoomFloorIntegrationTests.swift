import AppKit
@testable import Imagen
import Testing

struct ViewerWindowZoomFloorIntegrationTests {
    @MainActor
    @Test func retinaPortraitAtMinimumWidthCannotShrinkBelowItsFittedWindow() {
        let fixture = RetinaPortraitWindowFixture()
        let fittedFrame = fixture.window.frame

        #expect(fixture.sizer.zoom(
            window: fixture.window,
            factor: 0.8,
            display: fixture.display
        ) == nil)
        #expect(fixture.window.frame == fittedFrame)
    }

    @MainActor
    @Test func fitOwnsTheZoomFloorWhenHostingMutatesTheWindowConstraint() {
        let fixture = RetinaPortraitWindowFixture()
        let fittedFrame = fixture.window.frame
        fixture.window.contentMinSize = .zero

        #expect(fixture.sizer.zoom(
            window: fixture.window,
            factor: 0.8,
            display: fixture.display
        ) == nil)
        #expect(fixture.window.frame == fittedFrame)
    }

    @MainActor
    @Test func repeatedRetinaZoomReturnsExactlyToTheFittedWindow() {
        let fixture = RetinaPortraitWindowFixture()
        let fittedFrame = fixture.window.frame

        for _ in 0 ..< 4 {
            _ = fixture.sizer.zoom(window: fixture.window, factor: 1.25, display: fixture.display)
        }
        for _ in 0 ..< 4 {
            _ = fixture.sizer.zoom(window: fixture.window, factor: 0.8, display: fixture.display)
        }

        #expect(fixture.window.frame == fittedFrame)
    }

    @MainActor
    @Test func retinaRoundingGapDoesNotConsumeTheFirstWindowZoom() {
        let fixture = RetinaPortraitWindowFixture()
        let imageSize = CGSize(width: 297.5, height: 421)
        let canvas = ImageCanvasScrollView(frame: fixture.window.contentView?.bounds ?? .zero)
        canvas.documentView = NSView(frame: CGRect(origin: .zero, size: imageSize))
        canvas.imagePointSize = imageSize
        fixture.window.contentView = canvas
        canvas.layoutSubtreeIfNeeded()
        canvas.fitImage()
        canvas.resizeWindow = { factor in
            fixture.sizer.zoom(
                window: fixture.window,
                factor: factor,
                display: fixture.display
            )?.contentSize
        }
        let fittedFrame = fixture.window.frame

        canvas.zoom(by: 1.25)

        #expect(fixture.window.frame.width > fittedFrame.width)
        #expect(fixture.window.frame.height > fittedFrame.height)
    }
}

@MainActor
private struct RetinaPortraitWindowFixture {
    let window = NSWindow(
        contentRect: CGRect(x: 200, y: 200, width: 800, height: 500),
        styleMask: [.titled, .resizable, .fullSizeContentView],
        backing: .buffered,
        defer: false
    )
    let sizer = ViewerPresentationGeometryController()
    let display = ViewerDisplayContext(
        visibleFrame: CGRect(x: 0, y: 25, width: 1800, height: 1125),
        backingScale: 2
    )

    init() {
        sizer.fit(
            window: window,
            assetID: URL(fileURLWithPath: "/tmp/retina-portrait.png"),
            sourceGeometry: .pixels(CGSize(width: 595, height: 842)),
            display: display
        )
    }
}
