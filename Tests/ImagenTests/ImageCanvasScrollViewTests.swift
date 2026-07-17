import AppKit
@testable import Imagen
import Testing

struct ImageCanvasScrollViewTests {
    @MainActor
    @Test func singleMediaCanvasDoesNotRubberBandAtItsEdges() {
        let scrollView = ImageCanvasScrollView()

        #expect(scrollView.horizontalScrollElasticity == .none)
        #expect(scrollView.verticalScrollElasticity == .none)
        #expect(scrollView.allowsMagnification)
    }

    @MainActor
    @Test func scrollPanningStartsOnlyAfterEnteringDetailZoom() {
        let scrollView = makeScrollView()

        #expect(!scrollView.allowsScrollPanning)

        scrollView.changeMagnification(by: 1.25)
        #expect(scrollView.allowsScrollPanning)

        scrollView.fitImage()
        #expect(!scrollView.allowsScrollPanning)
    }

    @MainActor
    @Test func zoomInReversesCanvasZoomStepByStepBeforeGrowingTheWindow() {
        let scrollView = makeScrollView()
        let fittedMagnification = scrollView.magnification
        scrollView.changeMagnification(by: 0.8)
        scrollView.changeMagnification(by: 0.8)
        let shrunkenMagnification = scrollView.magnification
        var resizeFactors: [CGFloat] = []
        scrollView.resizeWindow = { factor in
            resizeFactors.append(factor)
            return true
        }

        scrollView.zoom(by: 1.25)

        #expect(resizeFactors.isEmpty)
        #expect(abs(scrollView.magnification - shrunkenMagnification * 1.25) < 0.001)
        #expect(scrollView.magnification < fittedMagnification)

        scrollView.zoom(by: 1.25)

        #expect(resizeFactors.isEmpty)
        #expect(abs(scrollView.magnification - fittedMagnification) < 0.001)

        scrollView.zoom(by: 1.25)

        #expect(resizeFactors == [1.25])
    }

    @MainActor
    @Test func zoomOutRestoresAnEnlargedCanvasBeforeShrinkingTheWindow() {
        let scrollView = makeScrollView()
        let fittedMagnification = scrollView.magnification
        scrollView.changeMagnification(by: 1.25)
        var resizeFactors: [CGFloat] = []
        scrollView.resizeWindow = { factor in
            resizeFactors.append(factor)
            return true
        }

        scrollView.zoom(by: 0.8)

        #expect(resizeFactors.isEmpty)
        #expect(abs(scrollView.magnification - fittedMagnification) < 0.001)

        scrollView.zoom(by: 0.8)

        #expect(resizeFactors == [0.8])
    }

    @MainActor
    @Test func actualSizeToggleReturnsToTheFittedCanvas() {
        let scrollView = makeScrollView(imageSize: CGSize(width: 1200, height: 800))
        let fittedMagnification = scrollView.magnification

        scrollView.toggleActualSize()
        #expect(scrollView.magnification == 1)

        scrollView.toggleActualSize()
        #expect(scrollView.magnification == fittedMagnification)
    }

    @MainActor
    private func makeScrollView(imageSize: CGSize = CGSize(width: 600, height: 400)) -> ImageCanvasScrollView {
        let scrollView = ImageCanvasScrollView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        scrollView.documentView = NSView(frame: CGRect(origin: .zero, size: imageSize))
        scrollView.imagePointSize = imageSize
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()
        return scrollView
    }
}
