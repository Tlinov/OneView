import AppKit
@testable import OneView
import Testing
@preconcurrency import WebKit

@Suite(.serialized)
struct WebKitFrameProbeTests {
    @MainActor
    @Test func navigationReceiptOnlyAcceptsTheMatchingSuccessAndResolvesOnce() async throws {
        let (expectedWebView, expectedNavigation) = try makeNavigation()
        let (otherWebView, otherNavigation) = try makeNavigation()
        let probe = WebKitFrameProbe()
        let receipt = probe.navigationReceipt(for: expectedNavigation)
        var completed = false
        let task = Task { @MainActor in
            do {
                try await probe.waitForNavigation(receipt, timeout: .seconds(1))
                completed = true
                return NavigationWaitOutcome.success
            } catch {
                completed = true
                return navigationOutcome(for: error)
            }
        }
        await Task.yield()

        receipt.resolveSuccess(for: otherNavigation)
        try await Task.sleep(for: .milliseconds(20))
        #expect(!completed)

        receipt.resolveSuccess(for: expectedNavigation)
        #expect(await task.value == .success)

        receipt.resolveFailure(NavigationWaitFailure.expected, for: expectedNavigation)
        try await probe.waitForNavigation(receipt, timeout: .milliseconds(20))
        withExtendedLifetime((expectedWebView, otherWebView)) {}
    }

    @MainActor
    @Test func navigationReceiptOnlyAcceptsTheMatchingFailureAndKeepsThatOutcome() async throws {
        let (expectedWebView, expectedNavigation) = try makeNavigation()
        let (otherWebView, otherNavigation) = try makeNavigation()
        let probe = WebKitFrameProbe()
        let receipt = probe.navigationReceipt(for: expectedNavigation)
        var completed = false
        let task = Task { @MainActor in
            do {
                try await probe.waitForNavigation(receipt, timeout: .seconds(1))
                completed = true
                return NavigationWaitOutcome.success
            } catch {
                completed = true
                return navigationOutcome(for: error)
            }
        }
        await Task.yield()

        receipt.resolveFailure(NavigationWaitFailure.expected, for: otherNavigation)
        try await Task.sleep(for: .milliseconds(20))
        #expect(!completed)

        receipt.resolveFailure(NavigationWaitFailure.expected, for: expectedNavigation)
        #expect(await task.value == .expectedFailure)

        receipt.resolveSuccess(for: expectedNavigation)
        let repeatedOutcome: NavigationWaitOutcome
        do {
            try await probe.waitForNavigation(receipt, timeout: .milliseconds(20))
            repeatedOutcome = .success
        } catch {
            repeatedOutcome = navigationOutcome(for: error)
        }
        #expect(repeatedOutcome == .expectedFailure)
        withExtendedLifetime((expectedWebView, otherWebView)) {}
    }

    @MainActor
    @Test func navigationReceiptTimeoutIsBoundedAndIgnoresLateCallbacks() async throws {
        let (webView, navigation) = try makeNavigation()
        let probe = WebKitFrameProbe()
        let receipt = probe.navigationReceipt(for: navigation)
        let clock = ContinuousClock()
        let started = clock.now

        await #expect(throws: PresentationPreparationError.timedOut) {
            try await probe.waitForNavigation(receipt, timeout: .milliseconds(20))
        }
        #expect(started.duration(to: clock.now) < .seconds(1))

        receipt.resolveSuccess(for: navigation)
        await #expect(throws: PresentationPreparationError.timedOut) {
            try await probe.waitForNavigation(receipt, timeout: .milliseconds(20))
        }
        withExtendedLifetime(webView) {}
    }

    @MainActor
    @Test func navigationReceiptCancellationWinsAndLateCallbacksStayInert() async throws {
        let (webView, navigation) = try makeNavigation()
        let probe = WebKitFrameProbe()
        let receipt = probe.navigationReceipt(for: navigation)
        var started = false
        let task = Task { @MainActor in
            started = true
            do {
                try await probe.waitForNavigation(receipt, timeout: .seconds(8))
                return NavigationWaitOutcome.success
            } catch {
                return navigationOutcome(for: error)
            }
        }
        while !started {
            await Task.yield()
        }

        task.cancel()
        #expect(await task.value == .cancelled)

        receipt.resolveSuccess(for: navigation)
        let repeatedOutcome: NavigationWaitOutcome
        do {
            try await probe.waitForNavigation(receipt, timeout: .milliseconds(20))
            repeatedOutcome = .success
        } catch {
            repeatedOutcome = navigationOutcome(for: error)
        }
        #expect(repeatedOutcome == .cancelled)
        withExtendedLifetime(webView) {}
    }

    @MainActor
    @Test func webContentTerminationFailsThePendingNavigationReceiptOnce() async throws {
        let (webView, navigation) = try makeNavigation()
        let probe = WebKitFrameProbe()
        let receipt = probe.navigationReceipt(for: navigation)

        receipt.failForWebContentTermination()
        await #expect(throws: PresentationPreparationError.renderingFailed) {
            try await probe.waitForNavigation(receipt, timeout: .seconds(1))
        }

        receipt.resolveSuccess(for: navigation)
        await #expect(throws: PresentationPreparationError.renderingFailed) {
            try await probe.waitForNavigation(receipt, timeout: .milliseconds(20))
        }
        withExtendedLifetime(webView) {}
    }

    @MainActor
    @Test(arguments: [
        (CGSize(width: 2160, height: 1500), 320.0),
        (CGSize(width: 1000, height: 2000), 160.0),
        (CGSize(width: 80, height: 40), 80.0),
        (CGSize(width: 1, height: 1000), 1.0),
    ])
    func compositorConfirmationCoversTheRequestedRect(size: CGSize, expectedWidth: Double) async throws {
        let rect = CGRect(origin: CGPoint(x: 8, y: 14), size: size)
        var snapshots = 0
        let probe = WebKitFrameProbe(snapshotStarter: { _, configuration, complete in
            snapshots += 1
            #expect(configuration.rect == rect)
            #expect(configuration.snapshotWidth?.doubleValue == expectedWidth)
            #expect(configuration.afterScreenUpdates)
            complete(.success(NSImage(size: CGSize(width: 1, height: 1))))
        })
        try await probe.confirmCompositorFrame(in: WKWebView(), rect: rect, timeout: .seconds(1))
        #expect(snapshots == 1)
    }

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
        #expect(started.duration(to: clock.now) < .seconds(1))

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
        #expect(started.duration(to: clock.now) < .seconds(1))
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
        #expect(started.duration(to: clock.now) < .seconds(1))
    }

    @MainActor
    @Test func textFrameReceiptKeepsADeadlineFallbackWhenDisplayLinkIsSuspended() async throws {
        var script = ""
        let probe = WebKitFrameProbe(asyncJavaScriptStarter: { _, source, _, completion in
            script = source
            completion(.success([
                "visibleDocumentID": "document-a",
                "visibleGeneration": 7,
            ]))
        })
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 120, height: 80))

        let receipt = try await probe.animationFrameTextDocumentReceipt(
            in: webView,
            timeout: .seconds(1)
        )

        #expect(receipt == WebKitTextDocumentFrameReceipt(
            visibleDocumentID: "document-a",
            visibleGeneration: 7
        ))
        #expect(script.contains("requestAnimationFrame(capture)"))
        #expect(script.contains("setTimeout"))
        #expect(script.contains("cancelAnimationFrame"))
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
        #expect(started.duration(to: clock.now) < .seconds(1))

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

private enum NavigationWaitFailure: Error {
    case expected
}

private enum NavigationWaitOutcome: Equatable {
    case success
    case expectedFailure
    case cancelled
    case timedOut
    case renderingFailed
    case unexpected
}

@MainActor
private func makeNavigation() throws -> (WKWebView, WKNavigation) {
    let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 120, height: 80))
    let navigation = try #require(
        webView.loadHTMLString("<html><body>OneView</body></html>", baseURL: nil)
    )
    return (webView, navigation)
}

private func navigationOutcome(for error: Error) -> NavigationWaitOutcome {
    if error is CancellationError { return .cancelled }
    if error is NavigationWaitFailure { return .expectedFailure }
    guard let preparationError = error as? PresentationPreparationError else {
        return .unexpected
    }
    switch preparationError {
    case .timedOut:
        return .timedOut
    case .renderingFailed:
        return .renderingFailed
    default:
        return .unexpected
    }
}
