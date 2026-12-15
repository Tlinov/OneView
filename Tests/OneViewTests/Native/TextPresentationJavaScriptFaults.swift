import Foundation
@testable import OneView
import Testing
@preconcurrency import WebKit

@MainActor
final class TextAsyncJavaScriptFaults {
    struct Trigger: Hashable {
        let operation: String?
        let occurrence: Int
    }

    private let withheld: Trigger?
    private let failures: [Trigger: String]
    private var counts: [String: Int] = [:]
    private var lateReceipt: (
        completion: WebKitFrameProbe.JavaScriptCompletion,
        result: Result<Any?, Error>
    )?

    init(
        withheld: Trigger? = nil,
        failures: [Trigger: String] = [:]
    ) {
        self.withheld = withheld
        self.failures = failures
    }

    func start(
        _ webView: WKWebView,
        _ script: String,
        _ arguments: [String: Any],
        _ completion: @escaping WebKitFrameProbe.JavaScriptCompletion
    ) {
        let operation = arguments["operation"] as? String
        let key = operation ?? "<first-exact-frame>"
        let occurrence = (counts[key] ?? 0) + 1
        counts[key] = occurrence
        let trigger = Trigger(operation: operation, occurrence: occurrence)
        if let code = failures[trigger] {
            completion(.success([
                "ok": false,
                "errorCode": code,
            ]))
            return
        }
        let shouldWithhold = trigger == withheld
        webView.callAsyncJavaScript(
            script,
            arguments: arguments,
            in: nil,
            in: .page
        ) { [weak self] result in
            let result = result.map(Optional.some)
            guard shouldWithhold else {
                completion(result)
                return
            }
            self?.lateReceipt = (completion, result)
        }
    }

    func deliverLateReceipt() throws {
        let lateReceipt = try #require(lateReceipt)
        self.lateReceipt = nil
        lateReceipt.completion(lateReceipt.result)
    }

    func invocationCount(for operation: String) -> Int {
        counts[operation] ?? 0
    }

    func waitUntilObserved(_ trigger: Trigger) async throws {
        let key = trigger.operation ?? "<first-exact-frame>"
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while (counts[key] ?? 0) < trigger.occurrence, clock.now < deadline {
            await Task.yield()
        }
        guard (counts[key] ?? 0) >= trigger.occurrence else {
            Issue.record("The expected JavaScript operation was not observed: \(key)")
            throw CancellationError()
        }
    }

    func waitUntilLateReceipt() async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while lateReceipt == nil, clock.now < deadline {
            await Task.yield()
        }
        guard lateReceipt != nil else {
            Issue.record("The expected late JavaScript receipt was not captured")
            throw CancellationError()
        }
    }
}
