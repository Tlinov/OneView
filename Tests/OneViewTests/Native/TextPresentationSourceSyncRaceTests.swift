import AppKit
import Foundation
@testable import OneView
import Testing

@MainActor
@Suite(.serialized)
struct TextPresentationSourceSyncRaceTests {
    @Test func navigationCancelsFlyingSourceSyncWithoutTerminalFailure() async throws {
        let proof = TextSourceSyncProofGate()
        let presentation = TextPresentationController(
            readinessPolicy: TextPresentationReadinessPolicy(
                preparationTimeout: .seconds(10),
                firstExactFrameTimeout: .seconds(10),
                rollbackTimeout: .seconds(3)
            ),
            firstFrameProof: { _ in try await proof.prove() }
        )
        var terminalFailure: Error?
        presentation.onSessionFailure { terminalFailure = $0 }
        let window = mount(presentation)
        defer {
            presentation.invalidate()
            window.close()
        }
        let first = makeDocument(name: "source-sync-A.md", source: "# A")
        let next = makeDocument(name: "source-sync-B.md", source: "# B")

        try await presentation.prepareReplacement(first)
        try await presentation.commitPreparedReplacement(first)
        #expect(first.replaceSource("# A changed outside WebKit"))
        presentation.update(allowsEditing: true, behavior: .staging)
        try await proof.waitUntilSourceSyncBegan()

        presentation.beginEditTransition()
        try await presentation.prepareReplacement(next)
        try await presentation.commitPreparedReplacement(next)

        #expect(terminalFailure == nil)
        #expect(presentation.document === next)
        #expect(!presentation.surface.hasTransitionCover)
        let visible = try await MermaidDiagramIntegrationHarness.waitForState(
            presentation.surface.renderingView,
            description: "navigation after a cancelled source synchronization"
        ) { $0.source == "# B" && !$0.pending }
        #expect(visible.editorCount == 1)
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
        window.isReleasedWhenClosed = false
        window.contentView = host
        NativeTestApplication.order(window)
        return window
    }
}

@MainActor
private final class TextSourceSyncProofGate {
    private var proofCount = 0
    private var sourceSyncBegan = false

    func prove() async throws {
        proofCount += 1
        guard proofCount == 2 else { return }
        sourceSyncBegan = true
        while true {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func waitUntilSourceSyncBegan() async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !sourceSyncBegan, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard sourceSyncBegan else { throw PresentationPreparationError.timedOut }
    }
}
