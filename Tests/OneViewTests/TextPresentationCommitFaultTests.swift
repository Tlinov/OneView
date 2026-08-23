import AppKit
import Foundation
@testable import OneView
import Testing
@preconcurrency import WebKit

@MainActor
@Suite(.serialized)
struct TextPresentationCommitFaultTests {
    @Test func acknowledgementTimeoutRollsBackBeforeCoverRetirementAndIgnoresLateReceipt() async throws {
        let acknowledgement = TextAcknowledgementFault(withheldAcknowledgement: 2)
        let probe = WebKitFrameProbe(asyncJavaScriptStarter: acknowledgement.start)
        let presentation = TextPresentationController(
            frameProbe: probe,
            readinessPolicy: TextPresentationReadinessPolicy(
                preparationTimeout: .seconds(2),
                firstExactFrameTimeout: .seconds(2),
                rollbackTimeout: .milliseconds(400)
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

        try acknowledgement.deliverLateReceipt()
        try await Task.sleep(for: .milliseconds(30))
        let afterLateReceipt = try await MermaidDiagramIntegrationHarness.rendererState(
            presentation.surface.renderingView
        )
        #expect(presentation.document === first)
        #expect(afterLateReceipt.source == "# Exact A")
        #expect(afterLateReceipt.commitCount == 1)
    }

    private func makeDocument(name: String, source: String) -> EditableTextDocument {
        EditableTextDocument(
            url: FileManager.default.temporaryDirectory.appendingPathComponent(name),
            format: .markdown,
            source: source,
            writer: { _, _ in }
        )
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
        window.orderFrontRegardless()
        return window
    }
}

@MainActor
private final class TextAcknowledgementFault {
    private let withheldAcknowledgement: Int
    private var acknowledgementCount = 0
    private var lateReceipt: (
        completion: WebKitFrameProbe.JavaScriptCompletion,
        result: Result<Any?, Error>
    )?

    init(withheldAcknowledgement: Int) {
        self.withheldAcknowledgement = withheldAcknowledgement
    }

    func start(
        _ webView: WKWebView,
        _ script: String,
        _ arguments: [String: Any],
        _ completion: @escaping WebKitFrameProbe.JavaScriptCompletion
    ) {
        let operation = arguments["operation"] as? String
        if operation == "acknowledgeCommit" {
            acknowledgementCount += 1
        }
        let shouldWithhold = operation == "acknowledgeCommit"
            && acknowledgementCount == withheldAcknowledgement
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
