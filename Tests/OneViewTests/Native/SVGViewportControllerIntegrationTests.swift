import AppKit
@testable import OneView
import Testing
@preconcurrency import WebKit

@MainActor
struct SVGViewportControllerIntegrationTests {
    @Test func everyZoomPacketIsAppliedAndCommittedSynchronously() {
        let harness = SVGViewportControllerHarness()
        harness.controller.beginMagnification()

        for target in [CGFloat(1.1), 1.35, 1.2, 1.7, 1.45] {
            harness.controller.apply(target, centeredAt: CGPoint(x: 120, y: 60))
            #expect(harness.controller.phase == .interacting)
            #expect(harness.controller.intendedMagnification == target)
            #expect(harness.webView.magnification == target)
            #expect(harness.canvasView.subviews.count == 2)
        }

        harness.controller.endMagnification()
        #expect(harness.controller.phase == .stable)
        #expect(harness.controller.committedMagnification == 1.45)
    }

    @Test func endingZoomCreatesNoAsynchronousSettlementSurface() async throws {
        let harness = SVGViewportControllerHarness()
        harness.controller.beginMagnification()
        for index in 0 ..< 100 {
            let target = 1 + CGFloat(index) / 100
            harness.controller.apply(target, centeredAt: .zero)
        }
        harness.controller.endMagnification()

        let committed = harness.controller.committedMagnification
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.controller.phase == .stable)
        #expect(harness.controller.committedMagnification == committed)
        #expect(harness.webView.magnification == committed)
        #expect(harness.canvasView.subviews.count == 2)
    }

    @Test func explicitWebContentRecoveryRestoresTheLastIntendedScale() {
        let harness = SVGViewportControllerHarness()
        harness.controller.beginMagnification()
        harness.controller.apply(2, centeredAt: .zero)
        harness.controller.beginExternalRecovery()

        harness.webView.setMagnification(1, centeredAt: .zero)
        harness.controller.apply(1.75, centeredAt: .zero)
        #expect(harness.controller.phase == .recovering)
        #expect(harness.webView.magnification == 1)

        harness.controller.presentationDidBecomeReady()
        #expect(harness.controller.phase == .stable)
        #expect(harness.controller.intendedMagnification == 1.75)
        #expect(harness.controller.committedMagnification == 1.75)
        #expect(harness.webView.magnification == 1.75)
        #expect(harness.canvasView.subviews.count == 2)
    }

    @Test func invalidationPreventsStaleZoomPacketsFromChangingWebKit() {
        let harness = SVGViewportControllerHarness()
        harness.controller.invalidate()
        harness.controller.beginMagnification()
        harness.controller.apply(3, centeredAt: .zero)
        harness.controller.endMagnification()

        #expect(harness.webView.magnification == 1)
        #expect(harness.controller.phase == .stable)
        #expect(harness.controller.committedMagnification == 1)
    }
}

@MainActor
private final class SVGViewportControllerHarness {
    let webView: WKWebView
    let canvasView: SVGCanvasView
    let controller: SVGViewportController

    init() {
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 240, height: 120))
        canvasView = SVGCanvasView(webView: webView)
        canvasView.frame = CGRect(x: 0, y: 0, width: 240, height: 120)
        canvasView.layoutSubtreeIfNeeded()
        controller = SVGViewportController(webView: webView)
        canvasView.viewportController = controller
        controller.presentationDidBecomeReady()
    }
}
