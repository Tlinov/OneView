import AppKit
import Foundation
@testable import OneView
import Testing
@preconcurrency import WebKit

@Suite(.serialized)
struct SVGZoomTransactionIntegrationTests {
    @MainActor
    @Test func livePinchUsesOneStableCompositorUntilTheExactVectorFrameCommits() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: false)
        defer { harness.cleanUp() }
        let anchor = CGPoint(x: 100, y: 50)

        harness.pinch(.began, magnification: 0.1, anchor: anchor)
        for magnification in [CGFloat(0.03), -0.03 / 1.03, 0.03, -0.03 / 1.03] {
            harness.pinch(.changed, magnification: magnification, anchor: anchor)
            try await harness.expectStableLiveCompositor()
        }

        let target = harness.scrollView.presentationMagnification
        harness.pinch(.ended, magnification: 0, anchor: anchor)
        #expect(await harness.observeBufferAndExactTarget(target))

        let expectedSize = CGSize(width: 400 * target, height: 200 * target)
        #expect(abs(harness.presentation.canvasView.frame.width - expectedSize.width) < 0.001)
        #expect(abs(harness.presentation.canvasView.frame.height - expectedSize.height) < 0.001)
        let expectedOrigin = CGPoint(
            x: expectedSize.width * 0.25 - harness.viewport.width * 0.25,
            y: expectedSize.height * 0.25 - harness.viewport.height * 0.25
        )
        #expect(abs(harness.scrollView.contentView.bounds.origin.x - expectedOrigin.x) < 0.5)
        #expect(abs(harness.scrollView.contentView.bounds.origin.y - expectedOrigin.y) < 0.5)
        let metrics = try await harness.viewportMetrics()
        #expect(abs(metrics.width - 400) < 1)
        #expect(abs(metrics.height - 200) < 1)
    }

    @MainActor
    @Test func rapidPinchReversalCoalescesToOneExactWebKitSurface() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: true)
        defer { harness.cleanUp() }
        let firstTime = try await harness.smilPosition()
        let anchor = CGPoint(x: 160, y: 80)

        harness.pinch(.began, magnification: 0.5, anchor: anchor)
        harness.pinch(.ended, magnification: 0, anchor: anchor)
        harness.pinch(.began, magnification: -0.1, anchor: anchor)
        let finalTarget = harness.scrollView.presentationMagnification
        harness.pinch(.ended, magnification: 0, anchor: anchor)

        #expect(await harness.waitForExactTarget(finalTarget))
        let webViews = harness.presentation.canvasView.subviews.compactMap { $0 as? WKWebView }
        #expect(webViews.count == 1)
        #expect(abs(harness.presentation.canvasView.frame.width - 400 * finalTarget) < 0.001)
        #expect(abs(harness.presentation.canvasView.frame.height - 200 * finalTarget) < 0.001)
        try await Task.sleep(for: .milliseconds(80))
        #expect(try await abs(harness.smilPosition() - firstTime) > 0.01)
    }

    @MainActor
    @Test func livePinchScalesTheWindowAndCommittedSVGAsOneSurface() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: false)
        defer { harness.cleanUp() }
        harness.enableWindowResizing()
        let anchor = CGPoint(x: 100, y: 50)

        harness.pinch(.began, magnification: 0.1, anchor: anchor)
        let target = harness.scrollView.presentationMagnification
        let liveRect = harness.presentation.canvasView.convert(
            harness.presentation.canvasView.bounds,
            to: harness.scrollView
        )
        harness.expectCoversWindow(liveRect.size)
        #expect(harness.presentation.canvasView.frame.size == harness.viewport)
        #expect(abs(harness.presentation.canvasView.renderingMagnification - 1) < 0.001)

        harness.pinch(.ended, magnification: 0, anchor: anchor)
        #expect(await harness.observeBufferAndExactTarget(target))
        harness.expectCoversWindow(harness.presentation.canvasView.frame.size)
    }

    @MainActor
    @Test func twentyAlternatingPinchesLeaveOneExactSurfaceAndNoBuffer() async throws {
        let harness = try await SVGZoomHarness.make(
            autoplay: false,
            readinessPolicy: SVGReadinessPolicy(
                navigationTimeout: .seconds(8),
                firstFrameTimeout: .seconds(2),
                zoomTimeout: .seconds(10),
                rollbackTimeout: .milliseconds(750)
            )
        )
        defer { harness.cleanUp() }
        let anchor = CGPoint(x: 120, y: 70)

        for index in 0 ..< 20 {
            let magnification = index.isMultiple(of: 2) ? CGFloat(0.08) : -0.04
            harness.pinch(.began, magnification: magnification, anchor: anchor)
            let target = harness.scrollView.presentationMagnification
            harness.pinch(.ended, magnification: 0, anchor: anchor)
            #expect(await harness.waitForExactTarget(target, timeout: .seconds(12)))
        }

        #expect(harness.presentation.canvasView.subviews.count == 2)
        #expect(
            harness.presentation.canvasView.subviews.compactMap { $0 as? WKWebView }.count == 1
        )
    }
}
