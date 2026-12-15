import AppKit
@testable import OneView
import Testing
@preconcurrency import WebKit

extension TextDocumentViewportRetirementTests {
    @MainActor
    @Test func twoRejectedNativeCommitsRestoreTheLastAcceptedZoomIntent() async throws {
        let size = CGSize(width: 640, height: 480)
        let webView = TextDocumentWebView(
            frame: CGRect(origin: .zero, size: size),
            configuration: WKWebViewConfiguration()
        )
        var appliedRevision = 0
        let controller = TextDocumentViewportController(
            bridge: TextDocumentViewportBridge(
                prepare: { _, _, _ in viewportSnapshot(revision: appliedRevision, size: size) },
                commit: { _, revision, _ in
                    appliedRevision = revision
                    return viewportSnapshot(revision: revision, size: size)
                },
                capture: { _, _ in viewportSnapshot(revision: appliedRevision, size: size) }
            )
        )
        controller.prepareDocumentLayout(in: webView)
        try await waitForViewportSettlement(controller)

        var plannedMagnifications: [CGFloat] = []
        var commitCount = 0
        let rejectingScaler = TextDocumentWindowScaler(
            resolveMagnification: { $0 },
            plan: { magnification in
                plannedMagnifications.append(magnification)
                return ViewerWindowZoomPlan(
                    sourceFrame: CGRect(origin: .zero, size: size),
                    targetFrame: CGRect(origin: .zero, size: size),
                    contentSize: size,
                    sourceMagnification: 1,
                    magnification: magnification,
                    anchor: .zero,
                    backingScale: 1
                )
            },
            commit: { plan in
                commitCount += 1
                guard commitCount > 2 else { return nil }
                return ViewerWindowZoomTransition(contentSize: plan.contentSize)
            }
        )

        controller.zoom(by: 2, in: webView, windowScaler: rejectingScaler)
        try await waitForViewportSettlement(controller)
        #expect(plannedMagnifications == [2, 2])

        controller.zoom(by: 0.8, in: webView, windowScaler: rejectingScaler)
        try await waitForViewportSettlement(controller)

        #expect(plannedMagnifications == [2, 2, 0.8])
        #expect(commitCount == 3)
    }
}

@MainActor
private func waitForViewportSettlement(
    _ controller: TextDocumentViewportController
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(1))
    while !controller.isSettled, clock.now < deadline {
        await Task.yield()
    }
    try #require(controller.isSettled)
}

private func viewportSnapshot(
    revision: Int,
    size: CGSize
) -> TextDocumentViewportSnapshot {
    TextDocumentViewportSnapshot(bridgeValue: [
        "appliedRevision": revision,
        "viewportWidth": Double(size.width),
        "viewportHeight": Double(size.height),
        "visualWidth": Double(size.width),
        "visualHeight": Double(size.height),
        "scrollLeft": 0,
        "scrollTop": 0,
        "scrollRemainderX": 0,
        "scrollRemainderY": 0,
    ])!
}
