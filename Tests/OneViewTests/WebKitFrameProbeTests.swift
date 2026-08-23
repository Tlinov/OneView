import AppKit
@testable import OneView
import Testing
@preconcurrency import WebKit

@Suite(.serialized)
struct WebKitFrameProbeTests {
    @MainActor
    @Test func snapshotTimeoutCompletesOnceAndIgnoresTheLateWebKitCallback() async throws {
        var lateCompletion: WebKitFrameProbe.SnapshotCompletion?
        let probe = WebKitFrameProbe(snapshotStarter: { _, _, completion in
            lateCompletion = completion
        })
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 120, height: 80))
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        let clock = ContinuousClock()
        let started = clock.now

        await #expect(throws: PresentationPreparationError.timedOut) {
            _ = try await probe.snapshot(
                of: webView,
                configuration: configuration,
                timeout: .milliseconds(20)
            )
        }
        #expect(started.duration(to: clock.now) < .milliseconds(200))

        lateCompletion?(.success(NSImage(size: CGSize(width: 120, height: 80))))
        try await Task.sleep(for: .milliseconds(20))
    }

    @MainActor
    @Test func javaScriptTimeoutIsBoundedWhenWebKitNeverReplies() async {
        let probe = WebKitFrameProbe(javaScriptStarter: { _, _, _ in })
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 120, height: 80))
        let clock = ContinuousClock()
        let started = clock.now

        await #expect(throws: PresentationPreparationError.timedOut) {
            _ = try await probe.evaluateJavaScript(
                "true",
                in: webView,
                timeout: .milliseconds(20)
            )
        }
        #expect(started.duration(to: clock.now) < .milliseconds(200))
    }

    @MainActor
    @Test func asyncJavaScriptTimeoutIsBoundedWhenTheFrameReceiptNeverArrives() async {
        let probe = WebKitFrameProbe(asyncJavaScriptStarter: { _, _, _, _ in })
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 120, height: 80))
        let clock = ContinuousClock()
        let started = clock.now

        await #expect(throws: PresentationPreparationError.timedOut) {
            _ = try await probe.callAsyncJavaScript(
                "return await new Promise(() => {});",
                in: webView,
                timeout: .milliseconds(20)
            )
        }
        #expect(started.duration(to: clock.now) < .milliseconds(200))
    }

    @MainActor
    @Test func contentRuleCompilationTimeoutIgnoresALateWebKitCallback() async throws {
        var lateCompletion: WebKitFrameProbe.ContentRuleCompletion?
        let probe = WebKitFrameProbe(contentRuleStarter: { _, _, completion in
            lateCompletion = completion
        })
        let clock = ContinuousClock()
        let started = clock.now

        await #expect(throws: PresentationPreparationError.timedOut) {
            _ = try await probe.compileContentRuleList(
                identifier: "com.oneview.viewer.test-rule",
                source: "[]",
                timeout: .milliseconds(20)
            )
        }
        #expect(started.duration(to: clock.now) < .milliseconds(200))

        lateCompletion?(.failure(PresentationPreparationError.renderingFailed))
        try await Task.sleep(for: .milliseconds(20))
    }

    @MainActor
    @Test func contentRuleCompilationCancellationReturnsBeforeTheLateCallback() async throws {
        var lateCompletion: WebKitFrameProbe.ContentRuleCompletion?
        let probe = WebKitFrameProbe(contentRuleStarter: { _, _, completion in
            lateCompletion = completion
        })
        let task = Task { @MainActor in
            do {
                _ = try await probe.compileContentRuleList(
                    identifier: "com.oneview.viewer.cancelled-test-rule",
                    source: "[]",
                    timeout: .seconds(8)
                )
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        for _ in 0 ..< 20 where lateCompletion == nil {
            await Task.yield()
        }
        let completion = try #require(lateCompletion)

        task.cancel()

        #expect(await task.value)
        completion(.failure(PresentationPreparationError.renderingFailed))
        try await Task.sleep(for: .milliseconds(20))
    }
}
