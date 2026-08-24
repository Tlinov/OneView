import AppKit
import Foundation
@testable import OneView
import Testing
@preconcurrency import WebKit

@MainActor
@Suite(.serialized)
struct TextPresentationCommitFaultTests {
    @Test func acknowledgementTimeoutRollsBackBeforeCoverRetirementAndIgnoresLateReceipt() async throws {
        let faults = TextAsyncJavaScriptFaults(
            withheld: .init(operation: "acknowledgeCommit", occurrence: 2)
        )
        let probe = WebKitFrameProbe(asyncJavaScriptStarter: faults.start)
        let presentation = TextPresentationController(
            frameProbe: probe,
            readinessPolicy: TextPresentationReadinessPolicy(
                preparationTimeout: .seconds(5),
                firstExactFrameTimeout: .seconds(5),
                rollbackTimeout: .milliseconds(750)
            ),
            firstFrameProof: { _ in }
        )
        let window = mount(presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        let first = makeDocument(name: "ack-A.md", source: "# Exact A")
        let rejected = makeDocument(name: "ack-B.md", source: "# Unacknowledged B")

        try await presentation.prepareReplacement(first)
        try await presentation.commitPreparedReplacement(first)
        try await presentation.prepareReplacement(rejected)
        #expect(presentation.surface.hasTransitionCover)
        let clock = ContinuousClock()
        let started = clock.now

        await #expect(throws: TextDocumentBridgeError.timedOut) {
            try await presentation.commitPreparedReplacement(rejected)
        }

        #expect(started.duration(to: clock.now) < .seconds(2))
        #expect(presentation.document === first)
        #expect(!presentation.hasPrepared(rejected))
        #expect(!presentation.surface.hasTransitionCover)
        let rolledBack = try await MermaidDiagramIntegrationHarness.waitForState(
            presentation.surface.renderingView,
            description: "the acknowledgement-timeout rollback"
        ) { $0.source == "# Exact A" && !$0.pending && $0.commitCount == 1 }
        #expect(rolledBack.source == "# Exact A")

        try faults.deliverLateReceipt()
        try await Task.sleep(for: .milliseconds(30))
        let afterLateReceipt = try await MermaidDiagramIntegrationHarness.rendererState(
            presentation.surface.renderingView
        )
        #expect(presentation.document === first)
        #expect(afterLateReceipt.source == "# Exact A")
        #expect(afterLateReceipt.commitCount == 1)
    }

    @Test func preparationTimeoutDiscardsBAndIgnoresItsLateReceipt() async throws {
        let faults = TextAsyncJavaScriptFaults(
            withheld: .init(operation: "prepareDocument", occurrence: 2)
        )
        let presentation = makePresentation(frameProbe: WebKitFrameProbe(
            asyncJavaScriptStarter: faults.start
        ))
        let window = mount(presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        let first = makeDocument(name: "prepare-A.md", source: "# Exact A")
        let rejected = makeDocument(name: "prepare-B.md", source: "# Unprepared B")
        try await presentation.prepareReplacement(first)
        try await presentation.commitPreparedReplacement(first)

        await #expect(throws: TextDocumentBridgeError.timedOut) {
            try await presentation.prepareReplacement(rejected)
        }

        #expect(presentation.document === first)
        #expect(!presentation.hasPrepared(rejected))
        #expect(!presentation.surface.hasTransitionCover)
        try faults.deliverLateReceipt()
        try await Task.sleep(for: .milliseconds(30))
        let state = try await rendererState(of: presentation)
        #expect(state.source == "# Exact A")
        #expect(!state.pending)
        #expect(!presentation.surface.hasTransitionCover)
    }

    @Test func firstFrameTimeoutProvesRollbackBeforeIgnoringTheLateFrameReceipt() async throws {
        let faults = TextAsyncJavaScriptFaults(
            withheld: .init(operation: nil, occurrence: 2)
        )
        let presentation = makePresentation(frameProbe: WebKitFrameProbe(
            asyncJavaScriptStarter: faults.start
        ))
        let window = mount(presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        let first = makeDocument(name: "frame-A.md", source: "# Exact A")
        let rejected = makeDocument(name: "frame-B.md", source: "# Unproved B")
        try await presentation.prepareReplacement(first)
        try await presentation.commitPreparedReplacement(first)

        await #expect(throws: PresentationPreparationError.timedOut) {
            try await presentation.prepareReplacement(rejected)
        }

        #expect(presentation.document === first)
        #expect(!presentation.hasPrepared(rejected))
        #expect(!presentation.surface.hasTransitionCover)
        try faults.deliverLateReceipt()
        try await Task.sleep(for: .milliseconds(30))
        let state = try await rendererState(of: presentation)
        #expect(state.source == "# Exact A")
        #expect(!state.pending)
        #expect(!presentation.surface.hasTransitionCover)
    }

    @Test func rollbackFailureRetiresTheCoverAndReportsOneTerminalSessionFailure() async throws {
        let faults = TextAsyncJavaScriptFaults(
            withheld: .init(operation: "acknowledgeCommit", occurrence: 2),
            failures: [
                .init(operation: "rollbackCommit", occurrence: 1): "forced_rollback_failure",
            ]
        )
        let presentation = makePresentation(frameProbe: WebKitFrameProbe(
            asyncJavaScriptStarter: faults.start
        ))
        var failures: [Error] = []
        presentation.onSessionFailure { failures.append($0) }
        let window = mount(presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        let first = makeDocument(name: "rollback-failure-A.md", source: "# Exact A")
        let rejected = makeDocument(name: "rollback-failure-B.md", source: "# Terminal B")
        try await presentation.prepareReplacement(first)
        try await presentation.commitPreparedReplacement(first)
        try await presentation.prepareReplacement(rejected)
        #expect(presentation.surface.hasTransitionCover)

        await #expect(throws: TextDocumentBridgeError.failed(code: "rollback_failed")) {
            try await presentation.commitPreparedReplacement(rejected)
        }

        #expect(presentation.document === first)
        #expect(!presentation.hasPrepared(rejected))
        #expect(!presentation.surface.hasTransitionCover)
        #expect(failures.count == 1)
        await #expect(throws: TextDocumentBridgeError.failed(code: "rollback_failed")) {
            try await presentation.prepareReplacement(rejected)
        }
        try faults.deliverLateReceipt()
        try await Task.sleep(for: .milliseconds(30))
        #expect(failures.count == 1)
        #expect(!presentation.surface.hasTransitionCover)
    }

    @Test func processTerminationDuringPendingCommitRetiresOneCoverAndFailsOnce() async throws {
        let presentation = makePresentation()
        var failures: [Error] = []
        presentation.onSessionFailure { failures.append($0) }
        let window = mount(presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        let first = makeDocument(name: "termination-A.md", source: "# Exact A")
        let rejected = makeDocument(name: "termination-B.md", source: "# Interrupted B")
        try await presentation.prepareReplacement(first)
        try await presentation.commitPreparedReplacement(first)
        try await presentation.prepareReplacement(rejected)
        #expect(presentation.surface.hasTransitionCover)

        let webView = presentation.surface.renderingView
        webView.navigationDelegate?.webViewWebContentProcessDidTerminate?(webView)
        webView.navigationDelegate?.webViewWebContentProcessDidTerminate?(webView)

        #expect(presentation.document === first)
        #expect(!presentation.hasPrepared(rejected))
        #expect(!presentation.surface.hasTransitionCover)
        #expect(failures.count == 1)
        await #expect(throws: TextDocumentBridgeError.failed(code: "web_process_terminated")) {
            try await presentation.commitPreparedReplacement(rejected)
        }
        #expect(failures.count == 1)
        #expect(!presentation.surface.hasTransitionCover)
    }

    private func makeDocument(name: String, source: String) -> EditableTextDocument {
        EditableTextDocument(
            url: FileManager.default.temporaryDirectory.appendingPathComponent(name),
            format: .markdown,
            source: source,
            writer: { _, _ in }
        )
    }

    private func makePresentation(
        frameProbe: WebKitFrameProbe = WebKitFrameProbe()
    ) -> TextPresentationController {
        TextPresentationController(
            frameProbe: frameProbe,
            readinessPolicy: TextPresentationReadinessPolicy(
                preparationTimeout: .seconds(5),
                firstExactFrameTimeout: .seconds(5),
                rollbackTimeout: .milliseconds(750)
            )
        )
    }

    private func rendererState(
        of presentation: TextPresentationController
    ) async throws -> MermaidIntegrationState {
        try await MermaidDiagramIntegrationHarness.waitForState(
            presentation.surface.renderingView,
            description: "the exact document after a readiness fault"
        ) { !$0.pending }
    }

    private func mount(_ presentation: TextPresentationController) -> NSWindow {
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 720, height: 520)
        )
        host.mount(.text(presentation))
        let window = NSWindow(
            contentRect: host.bounds,
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        NativeEvidenceApplication.present(window)
        return window
    }
}

@MainActor
private final class TextAsyncJavaScriptFaults {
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
}
