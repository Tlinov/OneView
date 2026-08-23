import AppKit
import Foundation
@testable import OneView
import Testing
@preconcurrency import WebKit

extension SVGZoomTransactionIntegrationTests {
    @MainActor
    @Test func missingTransitionSnapshotLeavesTheExactViewportUnchanged() async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 240, height: 120))
        let canvasView = SVGCanvasView(webView: webView)
        canvasView.frame = CGRect(x: 0, y: 0, width: 240, height: 120)
        canvasView.layoutSubtreeIfNeeded()
        let probe = WebKitFrameProbe(snapshotStarter: { _, _, _ in })
        let policy = SVGReadinessPolicy(
            navigationTimeout: .milliseconds(50),
            firstFrameTimeout: .milliseconds(50),
            zoomTimeout: .milliseconds(30),
            rollbackTimeout: .milliseconds(30)
        )
        let transaction = SVGViewportTransaction(
            webView: webView,
            canvasView: canvasView,
            frameProbe: probe,
            readinessPolicy: policy
        )
        var appliedMagnifications: [CGFloat] = []
        var outcomes: [SVGViewportTransaction.Outcome] = []

        transaction.refine(
            to: 1.5,
            applyGeometry: { magnification in
                appliedMagnifications.append(magnification)
                return CGPoint(x: 120, y: 60)
            },
            completion: { outcomes.append($0) }
        )
        try await waitForOutcome(in: outcomes)

        #expect(outcomes == [.rolledBack(magnification: 1)])
        #expect(appliedMagnifications.isEmpty)
        #expect(transaction.layoutMagnification == 1)
        #expect(!transaction.needsRefinement)
        #expect(!transaction.hasTransitionBuffer)
        #expect(!transaction.hasRecoveryCover)
        #expect(!transaction.lastRefinementUsedBuffer)
    }

    @MainActor
    @Test func exactTargetUsesOneAnimationFrameReceiptAndOneProofSnapshot() async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 240, height: 120))
        let canvasView = SVGCanvasView(webView: webView)
        canvasView.frame = CGRect(x: 0, y: 0, width: 240, height: 120)
        canvasView.layoutSubtreeIfNeeded()
        var snapshotCount = 0
        var receiptCount = 0
        let probe = WebKitFrameProbe(
            snapshotStarter: { webView, _, completion in
                snapshotCount += 1
                completion(.success(NSImage(size: webView.bounds.size)))
            },
            asyncJavaScriptStarter: { _, _, _, completion in
                receiptCount += 1
                completion(.success([
                    "width": 160,
                    "height": 80,
                    "scale": 1.5,
                ]))
            }
        )
        let transaction = SVGViewportTransaction(
            webView: webView,
            canvasView: canvasView,
            frameProbe: probe,
            readinessPolicy: shortReadinessPolicy
        )
        var outcomes: [SVGViewportTransaction.Outcome] = []
        var appliedMagnifications: [CGFloat] = []

        transaction.refine(
            to: 1.5,
            applyGeometry: { magnification in
                appliedMagnifications.append(magnification)
                return CGPoint(x: 120, y: 60)
            },
            completion: { outcomes.append($0) }
        )
        try await waitForOutcome(in: outcomes)

        #expect(outcomes == [.committed(magnification: 1.5)])
        #expect(appliedMagnifications == [1.5])
        #expect(receiptCount == 1)
        #expect(snapshotCount == 2)
        #expect(!transaction.needsRefinement)
        #expect(!transaction.hasTransitionBuffer)
        #expect(!transaction.hasRecoveryCover)
    }

    @MainActor
    @Test func failedTargetProofRollsBothOwnersBackUnderTheBuffer() async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 240, height: 120))
        let canvasView = SVGCanvasView(webView: webView)
        canvasView.frame = CGRect(x: 0, y: 0, width: 240, height: 120)
        canvasView.layoutSubtreeIfNeeded()
        var receiptCount = 0
        let probe = WebKitFrameProbe(
            snapshotStarter: { webView, _, completion in
                completion(.success(NSImage(size: webView.bounds.size)))
            },
            asyncJavaScriptStarter: { _, _, _, completion in
                receiptCount += 1
                if receiptCount == 1 {
                    completion(.failure(PresentationPreparationError.timedOut))
                } else {
                    completion(.success([
                        "width": 240,
                        "height": 120,
                        "scale": 1,
                    ]))
                }
            }
        )
        let transaction = SVGViewportTransaction(
            webView: webView,
            canvasView: canvasView,
            frameProbe: probe,
            readinessPolicy: shortReadinessPolicy
        )
        var outcomes: [SVGViewportTransaction.Outcome] = []
        var appliedMagnifications: [CGFloat] = []

        transaction.refine(
            to: 1.5,
            applyGeometry: { magnification in
                appliedMagnifications.append(magnification)
                return CGPoint(x: 120, y: 60)
            },
            completion: { outcomes.append($0) }
        )
        try await waitForOutcome(in: outcomes)

        #expect(outcomes == [.rolledBack(magnification: 1)])
        #expect(appliedMagnifications == [1.5, 1])
        #expect(receiptCount == 2)
        #expect(transaction.layoutMagnification == 1)
        #expect(!transaction.needsRefinement)
        #expect(!transaction.hasTransitionBuffer)
        #expect(!transaction.hasRecoveryCover)
    }

    @MainActor
    @Test func failedRetargetRestoresTheEarlierUncommittedMutation() async throws {
        var receiptCount = 0
        let probe = WebKitFrameProbe(
            snapshotStarter: { webView, _, completion in
                completion(.success(NSImage(size: webView.bounds.size)))
            },
            asyncJavaScriptStarter: { _, _, _, completion in
                receiptCount += 1
                if receiptCount > 1 {
                    completion(.success([
                        "width": 240,
                        "height": 120,
                        "scale": 1,
                    ]))
                }
            }
        )
        let harness = SVGViewportTransactionHarness(
            frameProbe: probe,
            readinessPolicy: shortReadinessPolicy
        )
        let transaction = harness.transaction
        var firstOutcomes: [SVGViewportTransaction.Outcome] = []
        var secondOutcomes: [SVGViewportTransaction.Outcome] = []
        var appliedMagnifications: [CGFloat] = []

        transaction.refine(
            to: 1.5,
            applyGeometry: { magnification in
                appliedMagnifications.append(magnification)
                return CGPoint(x: 120, y: 60)
            },
            completion: { firstOutcomes.append($0) }
        )
        let clock = ContinuousClock()
        let firstMutationDeadline = clock.now.advanced(by: .milliseconds(300))
        while receiptCount == 0, clock.now < firstMutationDeadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(receiptCount == 1)
        #expect(appliedMagnifications == [1.5])
        #expect(transaction.hasTransitionBuffer)

        transaction.refine(
            to: 2,
            applyGeometry: { magnification in
                appliedMagnifications.append(magnification)
                return magnification == 2 ? nil : CGPoint(x: 120, y: 60)
            },
            completion: { secondOutcomes.append($0) }
        )
        try await waitForOutcome(in: secondOutcomes)

        let rolledBack = SVGViewportTransaction.Outcome.rolledBack(magnification: 1)
        #expect(firstOutcomes == [rolledBack])
        #expect(secondOutcomes == [rolledBack])
        #expect(appliedMagnifications == [1.5, 2, 1])
        #expect(receiptCount == 2)
        #expect(transaction.layoutMagnification == 1)
        #expect(!transaction.needsRefinement)
        #expect(!transaction.hasTransitionBuffer)
        #expect(!transaction.hasRecoveryCover)
    }

    @MainActor
    @Test func failedRollbackTransfersTheExactBufferToRecovery() async throws {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 240, height: 120))
        let canvasView = SVGCanvasView(webView: webView)
        canvasView.frame = CGRect(x: 0, y: 0, width: 240, height: 120)
        canvasView.layoutSubtreeIfNeeded()
        let probe = WebKitFrameProbe(
            snapshotStarter: { webView, _, completion in
                completion(.success(NSImage(size: webView.bounds.size)))
            },
            asyncJavaScriptStarter: { _, _, _, _ in }
        )
        let transaction = SVGViewportTransaction(
            webView: webView,
            canvasView: canvasView,
            frameProbe: probe,
            readinessPolicy: shortReadinessPolicy
        )
        var outcomes: [SVGViewportTransaction.Outcome] = []
        var appliedMagnifications: [CGFloat] = []

        transaction.refine(
            to: 1.5,
            applyGeometry: { magnification in
                appliedMagnifications.append(magnification)
                return CGPoint(x: 120, y: 60)
            },
            completion: { outcomes.append($0) }
        )
        try await waitForOutcome(in: outcomes)

        #expect(outcomes == [.failed(magnification: 1)])
        #expect(appliedMagnifications == [1.5, 1])
        #expect(transaction.layoutMagnification == 1)
        #expect(transaction.needsRefinement)
        #expect(!transaction.hasTransitionBuffer)
        #expect(transaction.hasRecoveryCover)

        try await Task.sleep(for: .milliseconds(50))
        #expect(outcomes.count == 1)
    }

    private var shortReadinessPolicy: SVGReadinessPolicy {
        SVGReadinessPolicy(
            navigationTimeout: .milliseconds(50),
            firstFrameTimeout: .milliseconds(50),
            zoomTimeout: .milliseconds(30),
            rollbackTimeout: .milliseconds(30)
        )
    }

    @MainActor
    private func waitForOutcome(
        in outcomes: @autoclosure () -> [SVGViewportTransaction.Outcome]
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(300))
        while outcomes().isEmpty, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        if outcomes().isEmpty {
            Issue.record("Timed out waiting for SVG viewport outcome")
        }
    }
}
