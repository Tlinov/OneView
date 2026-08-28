import AppKit
@testable import OneView
import Testing
import WebKit

@MainActor
struct TextDocumentViewportRetirementTests {
    @Test func pendingMountResizeCannotLaunchWebKitBeforeTheRuntimeReceipt() async {
        var invocationCount = 0
        let controller = TextDocumentViewportController(bridge: viewportBridge { _, _, _ in
            invocationCount += 1
            return nil
        })
        let webView = textWebView()

        controller.rebaseDocumentLayoutAfterExternalResize(in: webView)
        controller.zoom(by: 2, in: webView, windowScaler: .inert)
        await Task.yield()

        #expect(invocationCount == 0)
        #expect(controller.isSettled)
    }

    @Test func retirementCancelsQueuedWorkBeforeItCanReachWebKit() async {
        var invocationCount = 0
        let controller = TextDocumentViewportController(bridge: viewportBridge { _, _, _ in
            invocationCount += 1
            return nil
        })
        let webView = textWebView()

        controller.prepareDocumentLayout(in: webView)
        controller.invalidate()
        await Task.yield()
        controller.prepareDocumentLayout(in: webView)
        controller.rebaseDocumentLayoutAfterExternalResize(in: webView)
        await Task.yield()

        #expect(invocationCount == 0)
        #expect(controller.isSettled)
    }

    @Test func anInFlightRetiredDriverCannotRestartOrAcceptLateCompletion() async throws {
        let probe = ViewportPrepareProbe()
        let controller = TextDocumentViewportController(bridge: viewportBridge { _, _, _ in
            await probe.wait()
        })
        let webView = textWebView()

        controller.prepareDocumentLayout(in: webView)
        try await waitUntil { probe.invocationCount == 1 }
        controller.invalidate()
        probe.release()
        await Task.yield()
        controller.prepareDocumentLayout(in: webView)
        await Task.yield()

        #expect(probe.invocationCount == 1)
        #expect(controller.isSettled)
    }

    private func textWebView() -> TextDocumentWebView {
        let webView = TextDocumentWebView(
            frame: CGRect(x: 0, y: 0, width: 640, height: 480),
            configuration: WKWebViewConfiguration()
        )
        webView.setMagnification(1, centeredAt: .zero)
        return webView
    }

    private func viewportBridge(
        prepare: @escaping TextDocumentViewportBridge.Prepare
    ) -> TextDocumentViewportBridge {
        TextDocumentViewportBridge(
            prepare: prepare,
            commit: { _, _, _ in nil },
            capture: { _, _ in nil }
        )
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while !condition(), clock.now < deadline {
            await Task.yield()
        }
        #expect(condition())
    }
}

@MainActor
private final class ViewportPrepareProbe {
    private(set) var invocationCount = 0
    private var continuation: CheckedContinuation<TextDocumentViewportSnapshot?, Never>?

    func wait() async -> TextDocumentViewportSnapshot? {
        invocationCount += 1
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func release() {
        continuation?.resume(returning: nil)
        continuation = nil
    }
}
