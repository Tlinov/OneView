import AppKit
import Foundation
@testable import OneView
import Testing
@preconcurrency import WebKit

@MainActor
@Suite(.serialized)
struct TextPresentationCommitFaultTests {
    @Test func acknowledgementTimeoutRollsBackBeforeCoverRetirementAndIgnoresLateReceipt() async throws {
        let diagnostics = PresentationFailureRecorder()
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
            firstFrameProof: { _ in },
            failureReporter: diagnostics.record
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
        #expect(diagnostics.values == [
            PresentationFailureDiagnostic(
                code: "bridge_timed_out",
                family: .text,
                phase: .commit,
                recoveryOutcome: .restored
            ),
        ])
    }

    @Test func preparationTimeoutDiscardsBAndIgnoresItsLateReceipt() async throws {
        let diagnostics = PresentationFailureRecorder()
        let faults = TextAsyncJavaScriptFaults(
            withheld: .init(operation: "prepareDocument", occurrence: 2)
        )
        let presentation = makePresentation(frameProbe: WebKitFrameProbe(
            asyncJavaScriptStarter: faults.start
        ), failureReporter: diagnostics.record)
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
        #expect(diagnostics.values == [
            PresentationFailureDiagnostic(
                code: "bridge_timed_out",
                family: .text,
                phase: .prepare,
                recoveryOutcome: .restored
            ),
        ])
        #expect(!diagnostics.renderedFields.contains(rejected.url.path))
        #expect(!diagnostics.renderedFields.contains(rejected.source))
    }

    @Test func firstFrameTimeoutProvesRollbackBeforeIgnoringTheLateFrameReceipt() async throws {
        let diagnostics = PresentationFailureRecorder()
        let faults = TextAsyncJavaScriptFaults(
            withheld: .init(operation: nil, occurrence: 2)
        )
        let presentation = makePresentation(frameProbe: WebKitFrameProbe(
            asyncJavaScriptStarter: faults.start
        ), failureReporter: diagnostics.record)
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
        #expect(diagnostics.values == [
            PresentationFailureDiagnostic(
                code: "presentation_timed_out",
                family: .text,
                phase: .firstFrame,
                recoveryOutcome: .restored
            ),
        ])
    }

    @Test func rollbackFailureRetiresTheCoverAndReportsOneTerminalSessionFailure() async throws {
        let diagnostics = PresentationFailureRecorder()
        let faults = TextAsyncJavaScriptFaults(
            withheld: .init(operation: "acknowledgeCommit", occurrence: 2),
            failures: [
                .init(operation: "rollbackCommit", occurrence: 1): "forced_rollback_failure",
            ]
        )
        let presentation = makePresentation(frameProbe: WebKitFrameProbe(
            asyncJavaScriptStarter: faults.start
        ), failureReporter: diagnostics.record)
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
        #expect(diagnostics.values == [
            PresentationFailureDiagnostic(
                code: "bridge_timed_out",
                family: .text,
                phase: .commit,
                recoveryOutcome: .terminal
            ),
        ])
    }

    @Test func processTerminationDuringPendingCommitRetiresOneCoverAndFailsOnce() async throws {
        let diagnostics = PresentationFailureRecorder()
        let presentation = makePresentation(failureReporter: diagnostics.record)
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
        #expect(diagnostics.values == [
            PresentationFailureDiagnostic(
                code: "web_process_terminated",
                family: .text,
                phase: .recovery,
                recoveryOutcome: .terminal
            ),
        ])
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
        frameProbe: WebKitFrameProbe = WebKitFrameProbe(),
        rollbackTimeout: Duration = .seconds(3),
        failureReporter: @escaping PresentationFailureReporter = PresentationInstrumentation
            .recordFailure
    ) -> TextPresentationController {
        TextPresentationController(
            frameProbe: frameProbe,
            readinessPolicy: TextPresentationReadinessPolicy(
                preparationTimeout: .seconds(5),
                firstExactFrameTimeout: .seconds(5),
                rollbackTimeout: rollbackTimeout
            ),
            failureReporter: failureReporter
        )
    }

    private func waitUntil(
        _ description: String,
        condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while !condition(), clock.now < deadline {
            await Task.yield()
        }
        guard condition() else {
            Issue.record("Timed out waiting for \(description)")
            throw CancellationError()
        }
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
        NativeTestApplication.present(window)
        return window
    }
}

@MainActor
private final class PresentationFailureRecorder {
    private(set) var values: [PresentationFailureDiagnostic] = []

    var renderedFields: String {
        values.map {
            [$0.code, $0.family.rawValue, $0.phase.rawValue, $0.recoveryOutcome.rawValue]
                .joined(separator: "|")
        }.joined(separator: "\n")
    }

    func record(_ diagnostic: PresentationFailureDiagnostic) {
        values.append(diagnostic)
    }
}

extension TextPresentationCommitFaultTests {
    @Test func failedFinalizeRetriesOnceAndReleasesThePreviousEditorState() async throws {
        let failedFinalize = TextAsyncJavaScriptFaults.Trigger(
            operation: "finalizeCommit",
            occurrence: 2
        )
        let retryFinalize = TextAsyncJavaScriptFaults.Trigger(
            operation: "finalizeCommit",
            occurrence: 3
        )
        let faults = TextAsyncJavaScriptFaults(
            failures: [failedFinalize: "forced_finalize_failure"]
        )
        let presentation = makePresentation(
            frameProbe: WebKitFrameProbe(asyncJavaScriptStarter: faults.start),
            rollbackTimeout: .milliseconds(250)
        )
        let window = mount(presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        let first = makeDocument(name: "finalize-failure-A.md", source: "# Exact A")
        let committed = makeDocument(name: "finalize-failure-B.md", source: "# Committed B")
        let next = makeDocument(name: "finalize-failure-C.md", source: "# Next C")
        try await presentation.prepareReplacement(first)
        try await presentation.commitPreparedReplacement(first)
        try await presentation.prepareReplacement(committed)
        try await presentation.commitPreparedReplacement(committed)

        try await faults.waitUntilObserved(retryFinalize)
        try await waitUntil("finalize retry settlement") {
            presentation.surface.commitFinalizationTask == nil
        }
        let settled = try await rendererState(of: presentation)
        #expect(faults.invocationCount(for: "finalizeCommit") == 3)
        #expect(presentation.document === committed)
        #expect(settled.source == "# Committed B")
        #expect(settled.installedDocumentID.isEmpty)

        try await presentation.prepareReplacement(next)
        try await presentation.commitPreparedReplacement(next)
        #expect(presentation.document === next)
    }

    @Test func heldFinalizeUsesANewDeadlineAndIgnoresItsLateReceipt() async throws {
        let heldFinalize = TextAsyncJavaScriptFaults.Trigger(
            operation: "finalizeCommit",
            occurrence: 2
        )
        let retryFinalize = TextAsyncJavaScriptFaults.Trigger(
            operation: "finalizeCommit",
            occurrence: 3
        )
        let faults = TextAsyncJavaScriptFaults(withheld: heldFinalize)
        let presentation = makePresentation(
            frameProbe: WebKitFrameProbe(asyncJavaScriptStarter: faults.start),
            rollbackTimeout: .milliseconds(250)
        )
        let window = mount(presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        let first = makeDocument(name: "finalize-held-A.md", source: "# Exact A")
        let committed = makeDocument(name: "finalize-held-B.md", source: "# Committed B")
        let next = makeDocument(name: "finalize-held-C.md", source: "# Next C")
        try await presentation.prepareReplacement(first)
        try await presentation.commitPreparedReplacement(first)
        try await presentation.prepareReplacement(committed)
        try await presentation.commitPreparedReplacement(committed)

        try await faults.waitUntilLateReceipt()
        #expect(presentation.surface.commitFinalizationTask != nil)
        let whileHeld = try await rendererState(of: presentation)
        #expect(presentation.document === committed)
        #expect(whileHeld.source == "# Committed B")
        #expect(whileHeld.installedDocumentID.isEmpty)

        try await faults.waitUntilObserved(retryFinalize)
        try await waitUntil("held finalize retry settlement") {
            presentation.surface.commitFinalizationTask == nil
        }
        #expect(faults.invocationCount(for: "finalizeCommit") == 3)
        try faults.deliverLateReceipt()
        await Task.yield()
        let afterLateReceipt = try await rendererState(of: presentation)
        #expect(afterLateReceipt.source == "# Committed B")
        #expect(afterLateReceipt.installedDocumentID.isEmpty)

        try await presentation.prepareReplacement(next)
        try await presentation.commitPreparedReplacement(next)
        #expect(presentation.document === next)
    }
}
