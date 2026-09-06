import AppKit
@testable import OneView
import Testing
@preconcurrency import WebKit

extension SVGZoomTransactionIntegrationTests {
    @MainActor
    @Test func exactTargetUsesOneReceiptAndOneUndisplayedProofSnapshot() async throws {
        var snapshotCount = 0
        var receiptCount = 0
        let probe = WebKitFrameProbe(
            snapshotStarter: { webView, _, completion in
                snapshotCount += 1
                completion(.success(NSImage(size: webView.bounds.size)))
            },
            asyncJavaScriptStarter: { _, _, _, completion in
                receiptCount += 1
                completion(.success(["width": 160, "height": 80]))
            }
        )
        let harness = SVGViewportControllerHarness(frameProbe: probe)

        harness.controller.beginMagnification()
        harness.controller.apply(1.2, centeredAt: CGPoint(x: 120, y: 60))
        harness.controller.apply(1.5, centeredAt: CGPoint(x: 120, y: 60))
        #expect(harness.webView.magnification == 1.5)
        #expect(receiptCount == 0)
        #expect(snapshotCount == 0)
        #expect(!harness.controller.hasRecoveryCover)
        harness.controller.endMagnification()
        try await waitUntil { harness.controller.phase == .stable }

        #expect(harness.controller.committedMagnification == 1.5)
        #expect(receiptCount == 1)
        #expect(snapshotCount == 1)
        #expect(!harness.controller.hasRecoveryCover)
    }

    @MainActor
    @Test func webKitPointQuantizationDoesNotTurnACommittedScaleIntoRecovery() async throws {
        let target: CGFloat = 0.1725
        let probe = WebKitFrameProbe(
            snapshotStarter: { webView, _, completion in
                completion(.success(NSImage(size: webView.bounds.size)))
            },
            asyncJavaScriptStarter: { webView, _, _, completion in
                completion(.success([
                    "width": (webView.bounds.width - 0.4) / target,
                    "height": (webView.bounds.height - 1.01) / target,
                ]))
            }
        )
        let harness = SVGViewportControllerHarness(frameProbe: probe)

        harness.controller.beginMagnification()
        harness.controller.apply(target, centeredAt: CGPoint(x: 120, y: 60))
        harness.controller.endMagnification()
        try await waitUntil { harness.controller.phase == .stable }

        #expect(harness.controller.committedMagnification == target)
        #expect(!harness.controller.hasRecoveryCover)
    }

    @MainActor
    @Test func rejectedTargetUsesOnlyTheLastStableFrameDuringRecovery() async throws {
        var snapshotCount = 0
        var receiptCount = 0
        var recoveryRequests = 0
        let probe = WebKitFrameProbe(
            snapshotStarter: { webView, _, completion in
                snapshotCount += 1
                completion(.success(NSImage(size: webView.bounds.size)))
            },
            asyncJavaScriptStarter: { _, _, _, completion in
                receiptCount += 1
                if receiptCount == 1 {
                    completion(.failure(PresentationPreparationError.timedOut))
                } else {
                    completion(.success(["width": 160, "height": 80]))
                }
            }
        )
        let harness = SVGViewportControllerHarness(
            frameProbe: probe,
            recoveryRequest: { recoveryRequests += 1 }
        )
        harness.controller.commitInitialFrame(
            NSImage(size: harness.webView.bounds.size),
            magnification: 1
        )

        harness.controller.beginMagnification()
        harness.controller.apply(1.5, centeredAt: CGPoint(x: 120, y: 60))
        harness.controller.endMagnification()
        try await waitUntil { harness.controller.phase == .recovering }

        #expect(recoveryRequests == 1)
        #expect(harness.controller.hasRecoveryCover)
        #expect(harness.canvasView.subviews.count == 3)

        try await harness.controller.completeRecovery(centeredAt: CGPoint(x: 120, y: 60))

        #expect(harness.controller.phase == .stable)
        #expect(harness.controller.committedMagnification == 1.5)
        #expect(receiptCount == 2)
        #expect(snapshotCount == 2)
        #expect(!harness.controller.hasRecoveryCover)
        #expect(harness.canvasView.subviews.count == 2)
    }

    @MainActor
    @Test func settlementUsesWebKitsLogicalViewportDuringAWindowMorph() async throws {
        let probe = WebKitFrameProbe(
            snapshotStarter: { webView, _, completion in
                completion(.success(NSImage(size: webView.bounds.size)))
            },
            asyncJavaScriptStarter: { _, _, _, completion in
                completion(.success(["width": 160, "height": 80]))
            }
        )
        let harness = SVGViewportControllerHarness(frameProbe: probe)
        harness.canvasView.imageCanvasWindowSurfaceTransitionDidChange(
            .active(.init(revision: 1, targetViewport: CGSize(width: 240, height: 120)))
        )
        harness.canvasView.frame.size = CGSize(width: 300, height: 150)
        harness.canvasView.layoutSubtreeIfNeeded()
        #expect(harness.webView.bounds.size == CGSize(width: 240, height: 120))
        #expect(harness.webView.layer?.affineTransform().isIdentity == false)

        harness.controller.beginMagnification()
        harness.controller.apply(1.5, centeredAt: CGPoint(x: 120, y: 60))
        harness.controller.endMagnification()
        try await waitUntil { harness.controller.phase == .stable }

        #expect(harness.controller.committedMagnification == 1.5)
        #expect(!harness.controller.hasRecoveryCover)
    }

    @MainActor
    @Test func webContentTerminationRestoresTheLatestIntendedMagnification() async throws {
        var receiptCount = 0
        let probe = WebKitFrameProbe(
            snapshotStarter: { webView, _, completion in
                completion(.success(NSImage(size: webView.bounds.size)))
            },
            asyncJavaScriptStarter: { _, _, _, completion in
                receiptCount += 1
                completion(.success(["width": 120, "height": 60]))
            }
        )
        let harness = SVGViewportControllerHarness(frameProbe: probe)
        harness.controller.commitInitialFrame(
            NSImage(size: harness.webView.bounds.size),
            magnification: 1
        )
        harness.controller.beginMagnification()
        harness.controller.apply(2, centeredAt: CGPoint(x: 120, y: 60))

        harness.controller.beginExternalRecovery()
        #expect(harness.controller.phase == .recovering)
        #expect(harness.controller.hasRecoveryCover)

        try await harness.controller.completeRecovery(centeredAt: CGPoint(x: 120, y: 60))

        #expect(receiptCount == 1)
        #expect(harness.controller.phase == .stable)
        #expect(harness.controller.committedMagnification == 2)
        #expect(harness.webView.magnification == 2)
        #expect(!harness.controller.hasRecoveryCover)
    }

    @MainActor
    @Test func recoveryCoverCropsLargeProofsAndDisplaysThemWithoutResampling() throws {
        let harness = SVGViewportControllerHarness(frameProbe: WebKitFrameProbe())
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 4096,
            pixelsHigh: 32,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let proof = NSImage(size: CGSize(width: 2048, height: 16))
        proof.addRepresentation(bitmap)
        harness.controller.commitInitialFrame(proof, magnification: 1)

        harness.controller.beginExternalRecovery()

        let cover = try #require(harness.canvasView.subviews.compactMap { $0 as? NSImageView }
            .first { $0 !== harness.canvasView.inputSurface })
        var rect = try CGRect(origin: .zero, size: #require(cover.image).size)
        let crop = try #require(cover.image?.cgImage(
            forProposedRect: &rect,
            context: nil,
            hints: nil
        ))
        #expect(crop.width == 2048)
        #expect(crop.height == 32)
        #expect(cover.imageScaling == .scaleNone)
    }

    @MainActor
    @Test func recoveryRepeatsItsProofWhenTheIntendedScaleChangesMidflight() async throws {
        var receiptCallbacks: [WebKitFrameProbe.JavaScriptCompletion] = []
        let probe = WebKitFrameProbe(
            snapshotStarter: { webView, _, completion in
                completion(.success(NSImage(size: webView.bounds.size)))
            },
            asyncJavaScriptStarter: { _, _, _, completion in
                receiptCallbacks.append(completion)
            }
        )
        let harness = SVGViewportControllerHarness(frameProbe: probe)
        harness.controller.commitInitialFrame(
            NSImage(size: harness.webView.bounds.size),
            magnification: 1
        )
        harness.controller.beginExternalRecovery()
        harness.controller.apply(1.5, centeredAt: CGPoint(x: 120, y: 60))
        let recovery = Task { @MainActor in
            try await harness.controller.completeRecovery(centeredAt: CGPoint(x: 120, y: 60))
        }
        try await waitUntil { receiptCallbacks.count == 1 }

        harness.controller.apply(2, centeredAt: CGPoint(x: 120, y: 60))
        receiptCallbacks.removeFirst()(.success(["width": 160, "height": 80]))
        try await waitUntil { receiptCallbacks.count == 1 }
        receiptCallbacks.removeFirst()(.success(["width": 120, "height": 60]))
        try await recovery.value

        #expect(harness.controller.committedMagnification == 2)
        #expect(harness.webView.magnification == 2)
        #expect(!harness.controller.hasRecoveryCover)
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(2),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        if !condition() {
            Issue.record("Timed out waiting for SVG viewport state")
        }
    }
}

@MainActor
private final class SVGViewportControllerHarness {
    let webView: WKWebView
    let canvasView: SVGCanvasView
    let controller: SVGViewportController

    init(
        frameProbe: WebKitFrameProbe,
        recoveryRequest: @escaping SVGViewportController.RecoveryRequest = {}
    ) {
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 240, height: 120))
        canvasView = SVGCanvasView(webView: webView)
        canvasView.frame = CGRect(x: 0, y: 0, width: 240, height: 120)
        canvasView.layoutSubtreeIfNeeded()
        controller = SVGViewportController(
            webView: webView,
            canvasView: canvasView,
            frameProbe: frameProbe,
            readinessPolicy: SVGReadinessPolicy(
                navigationTimeout: .milliseconds(50),
                firstFrameTimeout: .milliseconds(50),
                zoomTimeout: .seconds(2),
                rollbackTimeout: .seconds(2)
            ),
            recoveryRequest: recoveryRequest
        )
        canvasView.viewportController = controller
        controller.commitInitialFrame(
            NSImage(size: webView.bounds.size),
            magnification: webView.magnification
        )
    }
}
