import AppKit
import Foundation
@testable import OneView
import Testing

extension TextPresentationStagingTests {
    @Test func failedReplacementRestoresThePreviousExactEditorState() async throws {
        let proof = TextFailingSecondProof()
        let presentation = TextPresentationController(
            readinessPolicy: TextPresentationReadinessPolicy(
                preparationTimeout: .seconds(8),
                firstExactFrameTimeout: .seconds(2),
                rollbackTimeout: .seconds(2)
            ),
            firstFrameProof: { webView in try await proof.prove(webView) }
        )
        let window = mount(presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        let first = makeDocument(
            name: "rollback-A.md",
            source: "# Exact A\n\n" + String(repeating: "A retained reading line.\n\n", count: 160)
        )
        let rejected = makeDocument(name: "rollback-B.md", source: "# Rejected B")

        try await presentation.prepareReplacement(first)
        try await presentation.commitPreparedReplacement(first)
        let webView = presentation.surface.renderingView
        try await waitUntil("the rollback source viewport") { webView.isDocumentViewportSettled }
        webView.zoomDocument(by: 2, viewportAnchor: CGPoint(x: 0.74, y: 0.58))
        try await waitUntil("the retained detail camera") {
            webView.isDocumentViewportSettled && webView.magnification > 1.9
        }
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            (() => {
              const scroller = document.querySelector('.cm-scroller');
              scroller.scrollLeft = Math.min(180, scroller.scrollWidth - scroller.clientWidth);
              scroller.scrollTop = 140;
              return 'positioned';
            })()
            """
        )
        let retainedCamera = try await stagedCamera(in: webView)
        let retainedMagnification = webView.magnification
        do {
            try await presentation.prepareReplacement(rejected)
            Issue.record("A replacement with no exact frame unexpectedly prepared")
        } catch PresentationPreparationError.renderingFailed {
            // The installed B state was rolled back under the exact A cover.
        }

        let state = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "the rolled-back exact document"
        ) { $0.source.hasPrefix("# Exact A") && !$0.pending }
        #expect(presentation.document === first)
        #expect(state.preparedDocumentID.isEmpty)
        #expect(state.installedDocumentID.isEmpty)
        #expect(!presentation.surface.hasTransitionCover)
        let restoredCamera = try await stagedCamera(in: webView)
        #expect(abs(webView.magnification - retainedMagnification) < 0.000_01)
        #expect(abs(restoredCamera.scrollLeft - retainedCamera.scrollLeft) <= 1)
        #expect(abs(restoredCamera.scrollTop - retainedCamera.scrollTop) <= 1)
        #expect(abs(restoredCamera.cameraX - retainedCamera.cameraX) < 1)
        #expect(abs(restoredCamera.cameraY - retainedCamera.cameraY) < 1)
    }

    @Test func preparedReplacementOwnsItsInitialCameraBeforeItCanCommit() async throws {
        let presentation = TextPresentationController()
        let window = mount(presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        let first = makeDocument(
            name: "camera-A.md",
            source: "# A\n\n" + String(repeating: "A wide previous reading position. ", count: 160)
        )
        let replacement = makeDocument(
            name: "camera-B.md",
            source: "# B starts at its own origin\n\nFresh readable content."
        )

        try await presentation.prepareReplacement(first)
        try await presentation.commitPreparedReplacement(first)
        let webView = presentation.surface.renderingView
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "the first camera owner"
        ) { $0.source.hasPrefix("# A") && !$0.pending }
        try await waitUntil("the first settled camera") { webView.isDocumentViewportSettled }

        webView.zoomDocument(by: 2, viewportAnchor: CGPoint(x: 0.82, y: 0.5))
        try await waitUntil("the previous document detail viewport") {
            webView.isDocumentViewportSettled && webView.magnification > 1.9
        }
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            (() => {
              const scroller = document.querySelector('.cm-scroller');
              scroller.scrollLeft = Math.max(0, scroller.scrollWidth - scroller.clientWidth);
              scroller.scrollTop = Math.min(120, scroller.scrollHeight - scroller.clientHeight);
              return 'positioned';
            })()
            """
        )

        try await presentation.prepareReplacement(replacement)
        let staged = try await stagedCamera(in: webView)

        #expect(presentation.document === first)
        #expect(presentation.hasPrepared(replacement))
        #expect(presentation.surface.hasTransitionCover)
        #expect(staged.documentID != "")
        #expect(staged.scrollLeft <= 1)
        #expect(staged.scrollTop <= 1)
        #expect(abs(staged.cameraX) < 1)
        #expect(abs(staged.cameraY) < 1)
        #expect(abs(webView.magnification - 1) < 0.000_01)
    }

    @Test func returningDocumentStagesItsOwnRememberedReadingPosition() async throws {
        let presentation = TextPresentationController()
        let window = mount(presentation)
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        let longDocument = makeDocument(
            name: "remembered-camera-A.md",
            source: "# Long A\n\n" + String(repeating: "Remember this reading line.\n\n", count: 240)
        )
        let shortDocument = makeDocument(
            name: "remembered-camera-B.md",
            source: "# Short B\n\nIts camera starts at the beginning."
        )

        try await presentation.prepareReplacement(longDocument)
        try await presentation.commitPreparedReplacement(longDocument)
        let webView = presentation.surface.renderingView
        try await waitUntil("the long document camera") { webView.isDocumentViewportSettled }
        _ = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "document.querySelector('.cm-scroller').scrollTop = 900; 'positioned'"
        )

        try await presentation.prepareReplacement(shortDocument)
        let shortCamera = try await stagedCamera(in: webView)
        #expect(shortCamera.scrollTop <= 1)
        try await presentation.commitPreparedReplacement(shortDocument)

        try await presentation.prepareReplacement(longDocument)
        let returningCamera = try await stagedCamera(in: webView)
        #expect(presentation.document === shortDocument)
        #expect(presentation.hasPrepared(longDocument))
        #expect(presentation.surface.hasTransitionCover)
        #expect(returningCamera.scrollTop >= 899)
    }
}
