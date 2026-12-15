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
        #expect(abs(harness.presentation.canvasView.renderingScale - target) < 0.001)
        let fillsResponsiveViewport = try await harness.documentFillsVisibleViewport()
        #expect(fillsResponsiveViewport)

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
            #expect(
                abs(harness.presentation.canvasView.renderingScale - expectedTarget)
                    < 0.001
            )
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
        #expect(abs(metrics.width - harness.logicalRendererViewport.width) <= harness.logicalViewportTolerance)
        #expect(abs(metrics.height - harness.logicalRendererViewport.height) <= harness.logicalViewportTolerance)
    }

    @MainActor
    @Test func livePinchCommitsEveryVectorTargetWithoutAnOuterTransform() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: false)
        defer { harness.cleanUp() }
        let anchor = CGPoint(x: 100, y: 50)

        harness.pinch(.began, magnification: 0.1, anchor: anchor)
        try await Task.sleep(for: .milliseconds(20))
        for magnification in [CGFloat(0.03), -0.03 / 1.03, 0.03, -0.03 / 1.03] {
            harness.pinch(.changed, magnification: magnification, anchor: anchor)
            harness.scrollView.flushMagnificationGesture()
            try await Task.sleep(for: .milliseconds(20))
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
        #expect(abs(metrics.width - harness.logicalRendererViewport.width) <= harness.logicalViewportTolerance)
        #expect(abs(metrics.height - harness.logicalRendererViewport.height) <= harness.logicalViewportTolerance)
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
}

extension SVGZoomTransactionIntegrationTests {
    @MainActor
    @Test func livePinchKeepsTheWindowFixedUntilTheSVGSurfaceIsConfirmed() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: false)
        defer { harness.cleanUp() }
        harness.enableWindowResizing()
        let anchor = CGPoint(x: 100, y: 50)
        let initialWindowSize = harness.window.contentView?.bounds.size

        harness.pinch(.began, magnification: 0.1, anchor: anchor)
        let target = harness.scrollView.presentationMagnification
        #expect(harness.window.contentView?.bounds.size == initialWindowSize)
        #expect(harness.windowCommitCount == 0)
        #expect(harness.windowFrameConfirmationCount == 0)
        #expect(harness.scrollView.deferredWindowZoomState?.phase == .active)
        #expect(
            abs(harness.presentation.canvasView.renderingScale - target) < 0.001
        )
        #expect(abs(harness.scrollView.magnification - 1) < 0.001)
        #expect(harness.scrollView.windowTargetViewport == nil)

        harness.pinch(.ended, magnification: 0, anchor: anchor)
        #expect(await harness.waitForWindowCommit())
        let committedTarget = harness.scrollView.presentationMagnification
        #expect(abs(committedTarget - target) <= harness.physicalPixelTolerance / 200)
        #expect(await harness.waitForExactTarget(committedTarget))
        #expect(harness.windowFrameConfirmationCount == 1)
        harness.expectCoversWindow()
    }

    @MainActor
    @Test func rapidWindowGrowthAccumulatesBehindOneConfirmedNativeCommit() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: false)
        defer { harness.cleanUp() }
        harness.enableWindowResizing()
        let anchor = CGPoint(x: 100, y: 50)
        let magnifications = [CGFloat(0.04), 0.04, -0.015, 0.04]
        let initialWindowSize = harness.window.contentView?.bounds.size
        let imageSize = harness.scrollView.imagePointSize
        let pixel = 1 / max(harness.window.backingScaleFactor, 1)
        let scaleTolerance = pixel / max(imageSize.width, imageSize.height)
        var accumulatedFactor = CGFloat(1)

        harness.pinch(.began, magnification: 0, anchor: anchor)
        for magnification in magnifications {
            accumulatedFactor *= 1 + magnification
            harness.pinch(.changed, magnification: magnification, anchor: anchor)
            harness.scrollView.flushMagnificationGesture()
            let state = try #require(harness.scrollView.deferredWindowZoomState)
            let plan = try #require(state.plan)
            #expect(state.accumulatedFactor == accumulatedFactor)
            let windowFactor = plan.magnification / plan.sourceMagnification
            let residualFactor = max(accumulatedFactor / windowFactor, 1)
            let expectedTarget = max(
                plan.contentSize.width / imageSize.width, plan.contentSize.height / imageSize.height
            ) * residualFactor
            let targetSize = CGSize(width: imageSize.width * expectedTarget, height: imageSize.height * expectedTarget)
            #expect(abs(harness.scrollView.presentationMagnification - expectedTarget) <= scaleTolerance)
            #expect(harness.window.contentView?.bounds.size == initialWindowSize)
            #expect(harness.windowCommitCount == 0)
            #expect(harness.windowFrameConfirmationCount == 0)
            let canvas = harness.presentation.canvasView
            #expect(abs(canvas.frame.width - targetSize.width) <= pixel)
            #expect(abs(canvas.frame.height - targetSize.height) <= pixel)
            #expect(abs(canvas.renderingScale - expectedTarget) <= scaleTolerance)
            let surface = canvas.nativeSurfaceGeometry
            let roundedDrawable = CGSize(width: ceil(canvas.bounds.width), height: ceil(canvas.bounds.height))
            #expect(surface.rendererViewport == roundedDrawable)
            #expect(surface.visibleFrame == canvas.bounds)
            #expect(harness.scrollView.magnification == 1)
            #expect(harness.scrollView.windowTargetViewport == nil)
            #expect(canvas.renderingView.layer?.affineTransform().isIdentity == true)
        }
        let finalState = try #require(harness.scrollView.deferredWindowZoomState)
        let finalPlan = try #require(finalState.plan)
        let finalResidual = max(accumulatedFactor / (finalPlan.magnification / finalPlan.sourceMagnification), 1)
        harness.pinch(.ended, magnification: 0, anchor: anchor)

        #expect(await harness.waitForWindowCommit())
        #expect(await harness.waitForSettlement())
        let achievedViewport = harness.scrollView.contentSize
        let achievedTarget = max(
            achievedViewport.width / imageSize.width, achievedViewport.height / imageSize.height
        ) * finalResidual
        #expect(abs(achievedViewport.width - finalPlan.contentSize.width) <= pixel)
        #expect(abs(achievedViewport.height - finalPlan.contentSize.height) <= pixel)
        #expect(abs(harness.scrollView.presentationMagnification - achievedTarget) <= scaleTolerance)
        #expect(abs(harness.presentation.canvasView.renderingScale - achievedTarget) <= scaleTolerance)
        #expect(harness.windowCommitCount == 1)
        #expect(harness.windowFrameConfirmationCount == 1)
        harness.expectCoversWindow()
        #expect(harness.scrollView.magnification == 1)
        #expect(harness.presentation.canvasView.renderingView.layer?.affineTransform().isIdentity == true)
    }

    @MainActor
    @Test func confirmedWindowGrowthKeepsAnOffCenterDocumentPointUnderTheGesture() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: false)
        defer { harness.cleanUp() }
        harness.enableWindowResizing()
        let anchor = CGPoint(x: 360, y: 40)
        let documentPosition = CGPoint(x: 0.9, y: 0.2)
        let screenPointBeforeZoom = harness.screenPoint(
            atNormalizedDocumentPosition: documentPosition
        )

        harness.pinch(.began, magnification: 0.2, anchor: anchor)
        harness.pinch(.ended, magnification: 0, anchor: anchor)

        #expect(await harness.waitForWindowCommit())
        #expect(await harness.waitForSettlement())
        let screenPointAfterZoom = harness.screenPoint(
            atNormalizedDocumentPosition: documentPosition
        )
        #expect(
            abs(screenPointAfterZoom.x - screenPointBeforeZoom.x)
                <= harness.physicalPixelTolerance
        )
        #expect(
            abs(screenPointAfterZoom.y - screenPointBeforeZoom.y)
                <= harness.physicalPixelTolerance
        )
    }

    @MainActor
    @Test func everyLiveTickAndTheWindowCommitShareOneOffCenterScreenAnchor() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: false)
        defer { harness.cleanUp() }
        harness.enableWindowResizing()
        let documentPosition = CGPoint(x: 0.82, y: 0.23)
        let gestureScreenPoint = harness.screenPoint(
            atNormalizedDocumentPosition: documentPosition
        )

        harness.pinch(.began, magnification: 0, atScreenPoint: gestureScreenPoint)
        for magnification in [CGFloat(0.04), 0.03, -0.02, 0.05] {
            harness.pinch(
                .changed,
                magnification: magnification,
                atScreenPoint: gestureScreenPoint
            )
            harness.scrollView.flushMagnificationGesture()
            let livePoint = harness.screenPoint(
                atNormalizedDocumentPosition: documentPosition
            )
            #expect(
                abs(livePoint.x - gestureScreenPoint.x) <= harness.physicalPixelTolerance
            )
            #expect(
                abs(livePoint.y - gestureScreenPoint.y) <= harness.physicalPixelTolerance
            )
        }
        harness.pinch(.ended, magnification: 0, atScreenPoint: gestureScreenPoint)

        #expect(await harness.waitForWindowCommit())
        let settledPoint = harness.screenPoint(
            atNormalizedDocumentPosition: documentPosition
        )
        #expect(
            abs(settledPoint.x - gestureScreenPoint.x) <= harness.physicalPixelTolerance
        )
        #expect(
            abs(settledPoint.y - gestureScreenPoint.y) <= harness.physicalPixelTolerance
        )
    }

    @MainActor
    @Test func unconfirmedSVGFrameNeverAuthorizesWindowGrowthOrAnOverlay() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: false)
        defer { harness.cleanUp() }
        harness.enableWindowResizing()
        harness.rejectWindowFrameConfirmations()
        let initialWindowSize = harness.window.contentView?.bounds.size
        let anchor = CGPoint(x: 360, y: 180)

        harness.pinch(.began, magnification: 0.2, anchor: anchor)
        let usableCanvasTarget = harness.scrollView.presentationMagnification
        harness.pinch(.ended, magnification: 0, anchor: anchor)

        #expect(await harness.waitForRejectedWindowCommit())
        #expect(harness.window.contentView?.bounds.size == initialWindowSize)
        #expect(abs(harness.scrollView.presentationMagnification - usableCanvasTarget) < 0.001)
        #expect(abs(harness.presentation.canvasView.renderingScale - usableCanvasTarget) < 0.001)
        #expect(harness.presentation.canvasView.subviews.count == 2)
        #expect(
            harness.presentation.canvasView.subviews.compactMap { $0 as? WKWebView }.count == 1
        )
    }

    @MainActor
    @Test func reversedPinchCancelsTheStaleWindowReceiptBeforeItCanCommit() async throws {
        let harness = try await SVGZoomHarness.make(autoplay: false)
        defer { harness.cleanUp() }
        harness.enableWindowResizing()
        harness.delayWindowFrameConfirmations(by: .milliseconds(100))
        let anchor = CGPoint(x: 180, y: 90)

        harness.pinch(.began, magnification: 0.2, anchor: anchor)
        harness.pinch(.ended, magnification: 0, anchor: anchor)
        #expect(await harness.waitForWindowFrameConfirmationCount(1))

        harness.pinch(.began, magnification: -0.1, anchor: anchor)
        let finalGestureTarget = harness.scrollView.presentationMagnification
        harness.pinch(.ended, magnification: 0, anchor: anchor)

        #expect(await harness.waitForWindowCommit())
        #expect(harness.windowFrameConfirmationCount == 2)
        #expect(harness.windowCommitCount == 1)
        #expect(abs(harness.committedWindowMagnification - 1.08) < 0.001)
        #expect(
            abs(harness.scrollView.presentationMagnification - finalGestureTarget)
                <= harness.physicalPixelTolerance / 200
        )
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
            try #require(await harness.waitForExactTarget(target, timeout: .seconds(12)))
        }

        #expect(harness.presentation.canvasView.subviews.count == 2)
        #expect(
            harness.presentation.canvasView.subviews.compactMap { $0 as? WKWebView }.count == 1
        )
    }
}
