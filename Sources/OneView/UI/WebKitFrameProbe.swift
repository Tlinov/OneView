import AppKit
@preconcurrency import WebKit

struct WebKitViewportFrameReceipt {
    let width: CGFloat
    let height: CGFloat
    let scale: CGFloat
}

struct WebKitTextDocumentFrameReceipt: Equatable {
    let visibleDocumentID: String
    let visibleGeneration: Int
}

@MainActor
struct WebKitFrameProbe {
    @MainActor
    final class NavigationReceipt {
        private let navigation: WKNavigation
        private let gate = WebKitCallbackGate<Void>()

        fileprivate init(navigation: WKNavigation) {
            self.navigation = navigation
        }

        fileprivate func value(timeout: Duration) async throws {
            try await withTaskCancellationHandler {
                try await gate.wait(timeout: timeout)
                try Task.checkCancellation()
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.cancel()
                }
            }
        }

        func resolveSuccess(for navigation: WKNavigation) {
            guard self.navigation === navigation else { return }
            gate.resolve(.success(()))
        }

        func resolveFailure(_ error: Error, for navigation: WKNavigation) {
            guard self.navigation === navigation else { return }
            if (error as? URLError)?.code == .cancelled {
                cancel()
            } else {
                gate.resolve(.failure(error))
            }
        }

        func failForWebContentTermination() {
            gate.resolve(.failure(PresentationPreparationError.renderingFailed))
        }

        func cancel() {
            gate.cancel()
        }
    }

    typealias SnapshotCompletion = @MainActor (Result<NSImage, Error>) -> Void
    typealias JavaScriptCompletion = @MainActor (Result<Any?, Error>) -> Void
    typealias SnapshotStarter = @MainActor (
        WKWebView,
        WKSnapshotConfiguration,
        @escaping SnapshotCompletion
    ) -> Void
    typealias JavaScriptStarter = @MainActor (
        WKWebView,
        String,
        @escaping JavaScriptCompletion
    ) -> Void
    typealias AsyncJavaScriptStarter = @MainActor (
        WKWebView,
        String,
        [String: Any],
        @escaping JavaScriptCompletion
    ) -> Void
    typealias ContentRuleCompletion = @MainActor (Result<WKContentRuleList, Error>) -> Void
    typealias ContentRuleStarter = @MainActor (
        String,
        String,
        @escaping ContentRuleCompletion
    ) -> Void

    private let snapshotStarter: SnapshotStarter
    private let javaScriptStarter: JavaScriptStarter
    private let asyncJavaScriptStarter: AsyncJavaScriptStarter
    private let contentRuleStarter: ContentRuleStarter

    init(
        snapshotStarter: SnapshotStarter? = nil,
        javaScriptStarter: JavaScriptStarter? = nil,
        asyncJavaScriptStarter: AsyncJavaScriptStarter? = nil,
        contentRuleStarter: ContentRuleStarter? = nil
    ) {
        self.snapshotStarter = snapshotStarter ?? Self.startLiveSnapshot
        self.javaScriptStarter = javaScriptStarter ?? Self.startLiveJavaScript
        self.asyncJavaScriptStarter = asyncJavaScriptStarter ?? Self.startLiveAsyncJavaScript
        self.contentRuleStarter = contentRuleStarter ?? Self.startLiveContentRuleCompilation
    }

    func navigationReceipt(for navigation: WKNavigation) -> NavigationReceipt {
        NavigationReceipt(navigation: navigation)
    }

    func waitForNavigation(
        _ receipt: NavigationReceipt,
        timeout: Duration
    ) async throws {
        try await receipt.value(timeout: timeout)
    }

    func snapshot(
        of webView: WKWebView,
        configuration: WKSnapshotConfiguration,
        timeout: Duration
    ) async throws -> NSImage {
        let gate = WebKitCallbackGate<WebKitCallbackValue<NSImage>>()
        let image = try await withTaskCancellationHandler {
            try await gate.value(timeout: timeout) { completion in
                snapshotStarter(webView, configuration) { result in
                    completion(result.map(WebKitCallbackValue.init))
                }
            }
        } onCancel: {
            Task { @MainActor in gate.cancel() }
        }
        .value
        guard image.size.width > 0, image.size.height > 0 else {
            throw PresentationPreparationError.renderingFailed
        }
        return image
    }

    func evaluateJavaScript(
        _ script: String,
        in webView: WKWebView,
        timeout: Duration
    ) async throws -> Any? {
        let gate = WebKitCallbackGate<WebKitCallbackValue<Any?>>()
        return try await withTaskCancellationHandler {
            try await gate.value(timeout: timeout) { completion in
                javaScriptStarter(webView, script) { result in
                    completion(result.map(WebKitCallbackValue.init))
                }
            }
        } onCancel: {
            Task { @MainActor in gate.cancel() }
        }
        .value
    }

    func callAsyncJavaScript(
        _ script: String,
        arguments: [String: Any] = [:],
        in webView: WKWebView,
        timeout: Duration
    ) async throws -> Any? {
        let gate = WebKitCallbackGate<WebKitCallbackValue<Any?>>()
        return try await withTaskCancellationHandler {
            try await gate.value(timeout: timeout) { completion in
                asyncJavaScriptStarter(webView, script, arguments) { result in
                    completion(result.map(WebKitCallbackValue.init))
                }
            }
        } onCancel: {
            Task { @MainActor in gate.cancel() }
        }
        .value
    }

    func compileContentRuleList(
        identifier: String,
        source: String,
        timeout: Duration
    ) async throws -> WKContentRuleList {
        let gate = WebKitCallbackGate<WebKitCallbackValue<WKContentRuleList>>()
        return try await withTaskCancellationHandler {
            try await gate.value(timeout: timeout) { completion in
                contentRuleStarter(identifier, source) { result in
                    completion(result.map(WebKitCallbackValue.init))
                }
            }
        } onCancel: {
            Task { @MainActor in gate.cancel() }
        }
        .value
    }

    func animationFrameTextDocumentReceipt(
        in webView: WKWebView,
        timeout: Duration
    ) async throws -> WebKitTextDocumentFrameReceipt {
        let value = try await callAsyncJavaScript(
            """
            return await new Promise((resolve, reject) => {
              requestAnimationFrame(() => {
                const bridge = window.OneViewDocumentBridge;
                if (!bridge || typeof bridge.inspect !== 'function') {
                  reject(Object.assign(new Error('Text bridge unavailable'), {
                    code: 'bridge_unavailable'
                  }));
                  return;
                }
                const state = bridge.inspect();
                resolve({
                  visibleDocumentID: state.visibleDocumentID || '',
                  visibleGeneration: state.visibleGeneration || 0
                });
              });
            });
            """,
            in: webView,
            timeout: timeout
        )
        guard let payload = value as? [String: Any],
              let visibleDocumentID = payload["visibleDocumentID"] as? String,
              let generation = payload["visibleGeneration"] as? NSNumber
        else { throw PresentationPreparationError.renderingFailed }
        return WebKitTextDocumentFrameReceipt(
            visibleDocumentID: visibleDocumentID,
            visibleGeneration: generation.intValue
        )
    }

    func animationFrameViewportReceipt(
        in webView: WKWebView,
        timeout: Duration
    ) async throws -> WebKitViewportFrameReceipt {
        // WebKit may suspend rAF for an occluded pending surface. The one timer
        // boundary keeps that receipt live; the paired snapshot remains the
        // proof that the compositor actually produced the requested frame.
        let value = try await callAsyncJavaScript(
            """
            return await new Promise(resolve => {
              let finished = false;
              const capture = () => {
                if (finished) return;
                finished = true;
                const viewport = window.visualViewport;
                resolve({
                  width: viewport?.width ?? window.innerWidth,
                  height: viewport?.height ?? window.innerHeight,
                  scale: viewport?.scale ?? 1
                });
              };
              const frameRequest = requestAnimationFrame(capture);
              setTimeout(() => {
                cancelAnimationFrame(frameRequest);
                capture();
              }, 50);
            });
            """,
            in: webView,
            timeout: timeout
        )
        guard let payload = value as? [String: Any],
              let width = payload["width"] as? NSNumber,
              let height = payload["height"] as? NSNumber,
              let scale = payload["scale"] as? NSNumber
        else { throw PresentationPreparationError.renderingFailed }
        return WebKitViewportFrameReceipt(
            width: CGFloat(width.doubleValue),
            height: CGFloat(height.doubleValue),
            scale: CGFloat(scale.doubleValue)
        )
    }

    private static func startLiveSnapshot(
        _ webView: WKWebView,
        _ configuration: WKSnapshotConfiguration,
        _ completion: @escaping SnapshotCompletion
    ) {
        webView.takeSnapshot(with: configuration) { image, error in
            if let image {
                completion(.success(image))
            } else {
                completion(.failure(error ?? PresentationPreparationError.renderingFailed))
            }
        }
    }

    private static func startLiveJavaScript(
        _ webView: WKWebView,
        _ script: String,
        _ completion: @escaping JavaScriptCompletion
    ) {
        webView.evaluateJavaScript(script) { value, error in
            if let error {
                completion(.failure(error))
            } else {
                completion(.success(value))
            }
        }
    }

    private static func startLiveAsyncJavaScript(
        _ webView: WKWebView,
        _ script: String,
        _ arguments: [String: Any],
        _ completion: @escaping JavaScriptCompletion
    ) {
        webView.callAsyncJavaScript(
            script,
            arguments: arguments,
            in: nil,
            in: .page,
            completionHandler: { result in
                completion(result.map(Optional.some))
            }
        )
    }

    private static func startLiveContentRuleCompilation(
        _ identifier: String,
        _ source: String,
        _ completion: @escaping ContentRuleCompletion
    ) {
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: identifier,
            encodedContentRuleList: source
        ) { rule, error in
            if let rule {
                completion(.success(rule))
            } else {
                completion(.failure(error ?? PresentationPreparationError.renderingFailed))
            }
        }
    }
}

struct SVGReadinessPolicy {
    let navigationTimeout: Duration
    let firstFrameTimeout: Duration
    let zoomTimeout: Duration
    let rollbackTimeout: Duration

    static let production = Self(
        navigationTimeout: .seconds(8),
        firstFrameTimeout: .seconds(2),
        zoomTimeout: .milliseconds(750),
        rollbackTimeout: .milliseconds(750)
    )

    @MainActor
    func navigationDeadline(
        using clock: PresentationReadinessClock
    ) -> PresentationReadinessDeadline {
        clock.deadline(after: navigationTimeout)
    }

    @MainActor
    func firstFrameDeadline(
        using clock: PresentationReadinessClock
    ) -> PresentationReadinessDeadline {
        clock.deadline(after: firstFrameTimeout)
    }

    @MainActor
    func zoomDeadline(
        using clock: PresentationReadinessClock
    ) -> PresentationReadinessDeadline {
        clock.deadline(after: zoomTimeout)
    }

    @MainActor
    func rollbackDeadline(
        using clock: PresentationReadinessClock
    ) -> PresentationReadinessDeadline {
        clock.deadline(after: rollbackTimeout)
    }
}

private struct WebKitCallbackValue<Value>: @unchecked Sendable {
    let value: Value
}

@MainActor
private final class WebKitCallbackGate<Value: Sendable> {
    typealias Completion = @MainActor (Result<Value, Error>) -> Void

    private var continuation: CheckedContinuation<Value, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var terminalResult: Result<Value, Error>?

    func wait(timeout: Duration) async throws -> Value {
        try await value(timeout: timeout) { _ in }
    }

    func value(
        timeout: Duration,
        start: (@escaping Completion) -> Void
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            if let terminalResult {
                continuation.resume(with: terminalResult)
                return
            }
            self.continuation = continuation
            timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: max(timeout, .zero))
                guard !Task.isCancelled else { return }
                self?.resolve(.failure(PresentationPreparationError.timedOut))
            }
            start { [weak self] result in
                self?.resolve(result)
            }
        }
    }

    func cancel() {
        resolve(.failure(CancellationError()))
    }

    func resolve(_ result: Result<Value, Error>) {
        guard terminalResult == nil else { return }
        terminalResult = result
        timeoutTask?.cancel()
        timeoutTask = nil
        continuation?.resume(with: result)
        continuation = nil
    }
}
