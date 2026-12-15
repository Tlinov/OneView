import AppKit
import Foundation
@testable import OneView
import Testing
import WebKit

@MainActor
struct MarkdownShellFailureIntegrationTests {
    @Test("A cold shell failure has one terminal owner and never becomes a renderer")
    func coldShellFailureIsReportedOnce() async throws {
        let fixture = try TextShellFixture(shellShouldFail: true)
        defer { fixture.cleanUp() }
        var failures: [String] = []
        fixture.presentation.onSessionFailure { failures.append($0.localizedDescription) }

        do {
            try await fixture.presentation.prepareReplacement(fixture.document)
            Issue.record("A failed renderer shell unexpectedly prepared")
        } catch {
            #expect(error.localizedDescription == OneViewL10n.string("error.editor_start"))
        }
        try await waitUntil { failures.count == 1 }

        do {
            try await fixture.presentation.prepareReplacement(fixture.document)
            Issue.record("A terminal renderer session unexpectedly restarted")
        } catch {
            #expect(error.localizedDescription == OneViewL10n.string("error.editor_start"))
        }
        let bridge = try await MermaidDiagramIntegrationHarness.evaluate(
            fixture.webView,
            "String(typeof window.OneViewDocumentBridge)"
        )

        #expect(bridge == "undefined")
        #expect(fixture.shellProvider.loadAttempts == 1)
        #expect(failures.count == 1)
        #expect(!fixture.presentation.surface.hasTransitionCover)
        #expect(fixture.failureRecorder.values == [
            PresentationFailureDiagnostic(
                code: "shell_load_failed",
                family: .text,
                phase: .recovery,
                recoveryOutcome: .terminal
            ),
        ])
    }

    @Test("Web content termination produces one honest session failure")
    func webContentProcessTerminationIsTerminalAndOneShot() async throws {
        let fixture = try TextShellFixture(shellShouldFail: false)
        defer { fixture.cleanUp() }
        var failures: [String] = []
        fixture.presentation.onSessionFailure { failures.append($0.localizedDescription) }

        try await fixture.presentation.prepareReplacement(fixture.document)
        try await fixture.presentation.commitPreparedReplacement(fixture.document)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            fixture.webView,
            description: "initial renderer shell"
        ) { $0.source == fixture.document.source && !$0.pending }

        fixture.webView.navigationDelegate?.webViewWebContentProcessDidTerminate?(
            fixture.webView
        )
        try await waitUntil { failures.count == 1 }
        fixture.webView.navigationDelegate?.webViewWebContentProcessDidTerminate?(
            fixture.webView
        )
        try await Task.sleep(for: .milliseconds(50))

        #expect(fixture.presentation.document === fixture.document)
        #expect(fixture.shellProvider.loadAttempts == 1)
        #expect(failures.count == 1)
        #expect(!fixture.presentation.surface.hasTransitionCover)
        #expect(fixture.failureRecorder.values == [
            PresentationFailureDiagnostic(
                code: "web_process_terminated",
                family: .text,
                phase: .recovery,
                recoveryOutcome: .terminal
            ),
        ])
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        if !condition() { Issue.record("Timed out waiting for text session outcome") }
    }
}

@MainActor
private final class TextShellFixture {
    let document: EditableTextDocument
    let presentation: TextPresentationController
    let shellProvider = FailableShellProvider()
    let failureRecorder = TextShellFailureRecorder()
    let window: NSWindow

    var webView: TextDocumentWebView {
        presentation.surface.renderingView
    }

    init(shellShouldFail: Bool) throws {
        shellProvider.shouldFail = shellShouldFail
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-text-shell-\(UUID().uuidString).md")
        document = EditableTextDocument(
            url: url,
            format: .markdown,
            source: "# Durable shell",
            writer: { _, _ in }
        )
        presentation = TextPresentationController(
            shellProvider: shellProvider.callAsFunction,
            failureReporter: failureRecorder.record
        )
        let frame = CGRect(x: 0, y: 0, width: 720, height: 520)
        presentation.canvasView.frame = frame
        window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = presentation.canvasView
        NativeTestApplication.order(window)
    }

    func cleanUp() {
        presentation.invalidate()
        window.orderOut(nil)
    }
}

@MainActor
private final class TextShellFailureRecorder {
    private(set) var values: [PresentationFailureDiagnostic] = []

    func record(_ diagnostic: PresentationFailureDiagnostic) {
        values.append(diagnostic)
    }
}

private final class FailableShellProvider {
    var shouldFail = true
    var loadAttempts = 0

    func callAsFunction() throws -> String {
        loadAttempts += 1
        if shouldFail { throw ShellFailure() }
        return try TextDocumentHTML.shell()
    }

    private struct ShellFailure: LocalizedError {
        var errorDescription: String? {
            OneViewL10n.string("error.editor_start")
        }
    }
}
