import AppKit
@testable import OneView
import Testing

extension SVGZoomTransactionIntegrationTests {
    @MainActor
    @Test func fractionalNativeViewportKeepsRenderedAnchorScaleAndPaintContinuous() async throws {
        let harness = try await SVGZoomHarness.makeLandmarks()
        defer { harness.cleanUp() }
        let baseline = try await svgRenderedScreenLandmarks(in: harness)
        let backing = harness.window.backingScaleFactor
        #expect(baseline.pixelSize == CGSize(width: 400 * backing, height: 200 * backing))
        let maximumError = ReleasePerformanceBudgets.shared.manifest.interaction.maximumAnchorErrorPhysicalPixels
        let initialAnchor = harness.screenPoint(atNormalizedDocumentPosition: CGPoint(x: 0.82, y: 0.23))
        #expect(Double(abs(baseline.red.x - initialAnchor.x * backing)) <= maximumError)
        #expect(Double(abs(baseline.red.y - initialAnchor.y * backing)) <= maximumError)
        for target in [CGFloat(1.0368), 1.103, 1.010001, 1.099999] {
            let canvas = harness.presentation.canvasView
            let anchor = CGPoint(x: canvas.bounds.width * 0.82, y: canvas.bounds.height * 0.23)
            harness.pinch(
                .began, magnification: target / harness.scrollView.presentationMagnification - 1, anchor: anchor
            )
            try await harness.expectLiveVectorTarget(target)
            try await canvas.imageCanvasConfirmWindowFrame(
                ImageCanvasWindowFrameRequest(rendererSize: canvas.bounds.size, documentRect: canvas.bounds)
            )
            let live = try await svgRenderedScreenLandmarks(in: harness)
            #expect(harness.scrollView.contentSize == harness.viewport)
            #expect(Double(abs(live.red.x - baseline.red.x)) <= maximumError)
            #expect(Double(abs(live.red.y - baseline.red.y)) <= maximumError)
            let horizontalScaleError = (live.green.x - live.red.x) - (baseline.green.x - baseline.red.x) * target
            let verticalScaleError = (live.green.y - live.red.y) - (baseline.green.y - baseline.red.y) * target
            #expect(Double(abs(horizontalScaleError)) <= maximumError)
            #expect(Double(abs(verticalScaleError)) <= maximumError)
            #expect(canvas.renderingView.layer?.affineTransform().isIdentity == true)
            let interior = canvas.bounds.insetBy(dx: 1 / backing, dy: 1 / backing)
            #expect(try await svgSnapshotHasWhitePerimeter(harness.visibleSnapshot(rectangle: interior)))
            harness.pinch(.ended, magnification: 0, anchor: anchor)
            try #require(await harness.waitForExactTarget(target))
            let settled = try await svgRenderedScreenLandmarks(in: harness)
            #expect(Double(abs(settled.red.x - live.red.x)) <= maximumError)
            #expect(Double(abs(settled.red.y - live.red.y)) <= maximumError)
        }
    }

    @MainActor
    @Test func authoredRootTransformDoesNotInvalidateTheLogicalLayoutReceipt() async throws {
        let harness = try await SVGZoomHarness.makeLandmarks(rootTransform: "translate(1px, 2px) rotate(0.2deg)")
        defer { harness.cleanUp() }
        let authoredTransform = try await harness.presentation.evaluateInSVGDocument(
            "getComputedStyle(document.documentElement).transform"
        )
        #expect(authoredTransform as? String != "none")
        _ = try await svgRenderedLandmarks(harness.visibleSnapshot())
        let canvas = harness.presentation.canvasView
        try await canvas.imageCanvasConfirmWindowFrame(
            ImageCanvasWindowFrameRequest(rendererSize: canvas.bounds.size, documentRect: canvas.bounds)
        )
    }
}
