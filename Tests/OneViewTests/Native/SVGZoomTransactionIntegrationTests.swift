import AppKit
import Foundation
@testable import OneView
import Testing
@preconcurrency import WebKit

@Suite(.serialized)
struct SVGZoomTransactionIntegrationTests {
    @MainActor
    @Test func rawPinchBurstCollapsesToOneDisplayPacedVectorCommit() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: false)
        defer { harness.cleanUp() }
        let anchor = CGPoint(x: 120, y: 60)

        harness.pinch(.began, magnification: 0, anchor: anchor)
        for _ in 0 ..< 100 {
            harness.pinch(.changed, magnification: 0.001, anchor: anchor)
        }

        #expect(harness.scrollView.presentationMagnification == 1)
        #expect(harness.presentation.canvasView.frame.size == harness.viewport)
        #expect(harness.scrollView.magnificationDisplayLink != nil)

        harness.scrollView.flushMagnificationGesture()

        let target = pow(CGFloat(1.001), 100)
        #expect(abs(harness.scrollView.presentationMagnification - target) < 0.001)
        #expect(harness.presentation.canvasView.renderingView.magnification == 1)
        #expect(try await harness.documentFillsResponsiveViewport())

        harness.pinch(.ended, magnification: 0, anchor: anchor)
        #expect(harness.scrollView.magnificationDisplayLink == nil)
        #expect(await harness.waitForExactTarget(target))
    }

    @MainActor
    @Test func everyDisplayFrameCommitsTheLatestVectorGestureIntent() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: false)
        defer { harness.cleanUp() }
        let anchor = CGPoint(x: 100, y: 50)
        let magnifications = [CGFloat(0.03), 0.03, 0.03, -0.02, 0.03]
        var expectedTarget = CGFloat(1)

        harness.pinch(.began, magnification: 0, anchor: anchor)
        for magnification in magnifications {
            expectedTarget *= 1 + magnification
            harness.pinch(.changed, magnification: magnification, anchor: anchor)
            harness.scrollView.flushMagnificationGesture()
            let expectedSize = CGSize(
                width: 400 * expectedTarget,
                height: 200 * expectedTarget
            )
            #expect(
                abs(harness.scrollView.presentationMagnification - expectedTarget) < 0.001
            )
            #expect(abs(harness.presentation.canvasView.frame.width - expectedSize.width) < 0.001)
            #expect(abs(harness.presentation.canvasView.frame.height - expectedSize.height) < 0.001)
            #expect(
                abs(harness.scrollView.presentationMagnification - expectedTarget)
                    < 0.001
            )
            #expect(harness.presentation.canvasView.renderingView.magnification == 1)
            #expect(abs(harness.scrollView.magnification - 1) < 0.001)
            #expect(harness.scrollView.windowTargetViewport == nil)
            #expect(
                harness.presentation.canvasView.renderingView.layer?
                    .affineTransform().isIdentity == true
            )
        }
        harness.pinch(.ended, magnification: 0, anchor: anchor)

        #expect(await harness.waitForExactTarget(expectedTarget))
        #expect(abs(harness.scrollView.presentationMagnification - expectedTarget) < 0.001)
        let expectedOrigin = CGPoint(
            x: 400 * expectedTarget * 0.25 - harness.viewport.width * 0.25,
            y: 200 * expectedTarget * 0.25 - harness.viewport.height * 0.25
        )
        #expect(
            abs(harness.scrollView.contentView.bounds.origin.x - expectedOrigin.x)
                <= harness.physicalPixelTolerance
        )
        #expect(
            abs(harness.scrollView.contentView.bounds.origin.y - expectedOrigin.y)
                <= harness.physicalPixelTolerance
        )
        let metrics = try await harness.viewportMetrics()
        #expect(abs(metrics.width - 400 * expectedTarget) <= harness.physicalPixelTolerance)
        #expect(abs(metrics.height - 200 * expectedTarget) <= harness.physicalPixelTolerance)
    }

    @MainActor
    @Test func livePinchCommitsEveryVectorTargetWithoutAnOuterTransform() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: false)
        defer { harness.cleanUp() }
        let anchor = CGPoint(x: 100, y: 50)

        harness.pinch(.began, magnification: 0.1, anchor: anchor)
        for magnification in [CGFloat(0.03), -0.03 / 1.03, 0.03, -0.03 / 1.03] {
            harness.pinch(.changed, magnification: magnification, anchor: anchor)
            harness.scrollView.flushMagnificationGesture()
            try await harness.expectLiveVectorTarget(
                harness.scrollView.presentationMagnification
            )
        }

        let target = harness.scrollView.presentationMagnification
        harness.pinch(.ended, magnification: 0, anchor: anchor)
        #expect(await harness.waitForExactTarget(target))

        let expectedSize = CGSize(width: 400 * target, height: 200 * target)
        #expect(abs(harness.presentation.canvasView.frame.width - expectedSize.width) < 0.001)
        #expect(abs(harness.presentation.canvasView.frame.height - expectedSize.height) < 0.001)
        let expectedOrigin = CGPoint(
            x: expectedSize.width * 0.25 - harness.viewport.width * 0.25,
            y: expectedSize.height * 0.25 - harness.viewport.height * 0.25
        )
        #expect(
            abs(harness.scrollView.contentView.bounds.origin.x - expectedOrigin.x)
                <= harness.physicalPixelTolerance
        )
        #expect(
            abs(harness.scrollView.contentView.bounds.origin.y - expectedOrigin.y)
                <= harness.physicalPixelTolerance
        )
        let metrics = try await harness.viewportMetrics()
        #expect(abs(metrics.width - 400 * target) < 1)
        #expect(abs(metrics.height - 200 * target) < 1)
    }

    @MainActor
    @Test func liveVectorDetailMatchesTheSettledFrameAtTheSameScale() async throws {
        let harness = try await SVGZoomHarness.makeVectorDetail()
        defer { harness.cleanUp() }
        let anchor = CGPoint(x: 200, y: 100)

        harness.pinch(.began, magnification: 0.5, anchor: anchor)
        let target = harness.scrollView.presentationMagnification
        try await harness.expectLiveVectorTarget(target)
        let liveFrame = try await harness.visibleSnapshot()

        harness.pinch(.ended, magnification: 0, anchor: anchor)
        #expect(await harness.waitForExactTarget(target))
        let settledFrame = try await harness.visibleSnapshot()
        let repeatedSettledFrame = try await harness.visibleSnapshot()
        let difference = try svgSnapshotDifference(liveFrame, settledFrame)
        let liveEdgeWidth = try svgEdgeTransitionWidth(liveFrame)
        let settledEdgeWidth = try svgEdgeTransitionWidth(settledFrame)
        let repeatedEdgeWidth = try svgEdgeTransitionWidth(repeatedSettledFrame)
        let settledNoise = abs(settledEdgeWidth - repeatedEdgeWidth)

        #expect(difference.mean <= 0.5)
        #expect(difference.max <= 8)
        #expect(abs(liveEdgeWidth - settledEdgeWidth) <= settledNoise + 0.5)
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
        let finalTarget = CGFloat(1.5 * 0.9)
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
        harness.expectCoversWindow(harness.presentation.canvasView.frame.size)
        #expect(harness.presentation.canvasView.renderingView.magnification == 1)
        #expect(abs(harness.scrollView.magnification - 1) < 0.001)
        #expect(harness.scrollView.windowTargetViewport == nil)

        harness.pinch(.ended, magnification: 0, anchor: anchor)
        #expect(await harness.waitForExactTarget(target))
        harness.expectCoversWindow(harness.presentation.canvasView.frame.size)
    }

    @MainActor
    @Test func rapidWindowGrowthKeepsCanvasAndWebKitAtEveryNativeTick() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: false)
        defer { harness.cleanUp() }
        harness.enableWindowResizing()
        let anchor = CGPoint(x: 100, y: 50)
        let magnifications = [CGFloat(0.04), 0.04, -0.015, 0.04]

        harness.pinch(.began, magnification: 0, anchor: anchor)
        for magnification in magnifications {
            harness.pinch(.changed, magnification: magnification, anchor: anchor)
            harness.scrollView.flushMagnificationGesture()
            harness.expectCoversWindow(harness.presentation.canvasView.frame.size)
            let target = harness.scrollView.presentationMagnification
            #expect(abs(harness.presentation.canvasView.frame.width - 400 * target) < 0.001)
            #expect(abs(harness.presentation.canvasView.frame.height - 200 * target) < 0.001)
            #expect(harness.presentation.canvasView.renderingView.magnification == 1)
            #expect(abs(harness.scrollView.magnification - 1) < 0.001)
            #expect(harness.scrollView.windowTargetViewport == nil)
            #expect(
                harness.presentation.canvasView.renderingView.layer?
                    .affineTransform().isIdentity == true
            )
        }
        let finalTarget = harness.scrollView.presentationMagnification
        harness.pinch(.ended, magnification: 0, anchor: anchor)

        #expect(await harness.waitForSettlement())
        #expect(abs(harness.scrollView.presentationMagnification - finalTarget) < 0.001)
        harness.expectCoversWindow(harness.presentation.canvasView.frame.size)
        #expect(abs(harness.scrollView.magnification - 1) < 0.001)
        #expect(harness.presentation.canvasView.renderingView.layer?.affineTransform().isIdentity == true)
    }

    @MainActor
    @Test func twentyAlternatingPinchesLeaveOneExactSurfaceAndNoBuffer() async throws {
        let harness = try await SVGZoomHarness.make(
            autoplay: false,
            readinessPolicy: SVGReadinessPolicy(
                navigationTimeout: .seconds(8),
                documentReadyTimeout: .seconds(2)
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
