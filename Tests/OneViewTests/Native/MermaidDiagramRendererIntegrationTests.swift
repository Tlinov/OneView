import AppKit
import Foundation
@testable import OneView
import SwiftUI
import Testing
import WebKit

struct MermaidDiagramRendererIntegrationTests {
    @MainActor
    @Test("A real WKWebView renders a per-block hybrid document atomically")
    func hybridRendererVerticalSlice() async throws {
        let shell = try TextDocumentHTML.shell()
        #expect(shell.contains("connect-src 'none'"))
        #expect(!shell.contains("mermaid.run"))

        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("oneview-hybrid-\(UUID().uuidString).md"),
            format: .markdown,
            source: MermaidRendererFixture.flowOnly
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }

        let flow = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "Beautiful Mermaid flowchart"
        ) {
            $0.source == MermaidRendererFixture.flowOnly && $0.engines == ["beautiful"]
        }
        try Self.expectFlowState(flow)

        document.replaceSource(MermaidRendererFixture.hybrid)
        let hybrid = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "hybrid Flowchart, Gantt, Flowchart"
        ) {
            $0.source == MermaidRendererFixture.hybrid &&
                $0.engines == ["beautiful", "official", "beautiful"]
        }
        try Self.expectHybridState(hybrid, after: flow)

        try await MermaidDiagramSVGContract.proveIsolationAndReuse(webView: webView, state: hybrid)
        let flowCheckpoint = try await Self.proveRevisionLifecycle(webView, flow: flow, hybrid: hybrid)
        let crossEngineCheckpoint = try await Self.proveCrossEngineDuplicateIDIsolation(
            webView: webView,
            after: flowCheckpoint.state
        )
        try await Self.proveReadableDiagramFailure(webView, checkpoint: crossEngineCheckpoint)
    }

    private static func isLocalResource(_ value: String) -> Bool {
        !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://")
    }

    @MainActor
    private static func proveCrossEngineDuplicateIDIsolation(
        webView: WKWebView,
        after previous: MermaidIntegrationState
    ) async throws -> MermaidRevisionCheckpoint {
        let revision = previous.committedRevision + 1
        _ = try await MermaidDiagramIntegrationHarness.beginUpdate(
            webView,
            revision: revision,
            source: MermaidRendererFixture.crossEngineDuplicateIDDocument
        )
        let state = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "cross-engine duplicate ID isolation",
            requiresNativeCommit: false
        ) {
            $0.source == MermaidRendererFixture.crossEngineDuplicateIDDocument &&
                $0.committedRevision == revision &&
                $0.engines == ["beautiful", "official"]
        }
        #expect(state.commitCount == previous.commitCount + 1)
        try #require(state.diagrams.count == 2)
        let beautiful = state.diagrams[0]
        let official = state.diagrams[1]
        #expect(beautiful.hasShadowRoot && official.hasShadowRoot)
        #expect(!beautiful.ids.isEmpty && !official.ids.isEmpty)
        #expect(beautiful.labels.contains("Shared Start"))
        let beautifulSVG = try await MermaidDiagramSVGContract.screenSVG(webView, blockIndex: 0)
        let officialSVG = try await MermaidDiagramSVGContract.screenSVG(webView, blockIndex: 1)
        #expect(beautifulSVG.contains("Shared Start"))
        #expect(officialSVG.contains("Shared Start"))
        #expect(!MermaidDiagramSVGContract.containsExternalResource(beautifulSVG))
        #expect(!MermaidDiagramSVGContract.containsExternalResource(officialSVG))
        let leakedIDs = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(document.querySelectorAll('article svg[id], article svg [id], article marker[id]').length)"
        )
        #expect(leakedIDs == "0")
        return MermaidRevisionCheckpoint(
            state: state,
            source: MermaidRendererFixture.crossEngineDuplicateIDDocument,
            revision: revision
        )
    }

    @MainActor
    private static func proveRevisionLifecycle(
        _ webView: WKWebView,
        flow: MermaidIntegrationState,
        hybrid: MermaidIntegrationState
    ) async throws -> MermaidRevisionCheckpoint {
        let nextRevision = hybrid.committedRevision + 1
        let nextSource = MermaidRendererFixture.flowOnly + "\n# Atomic update\n"
        let sameTurn = try await MermaidDiagramIntegrationHarness.beginUpdate(
            webView,
            revision: nextRevision,
            source: nextSource
        )
        expectDetachedBuild(sameTurn)
        let committed = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "atomic revision commit",
            requiresNativeCommit: false
        ) { $0.source == nextSource && $0.committedRevision == nextRevision }
        expectAtomicCommit(committed, after: hybrid, firstRender: flow)

        let newestRevision = nextRevision + 2
        let newestSource = MermaidRendererFixture.flowOnly + "\n# Newest revision wins\n"
        try await MermaidDiagramIntegrationHarness.beginCompetingUpdates(
            webView,
            oldRevision: nextRevision + 1,
            oldSource: MermaidRendererFixture.compatibilityCorpus,
            newRevision: newestRevision,
            newSource: newestSource
        )
        let newest = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "stale worker response rejection",
            requiresNativeCommit: false
        ) { $0.source == newestSource && $0.committedRevision == newestRevision }
        try await Task.sleep(for: .milliseconds(80))
        let stillNewest = try await MermaidDiagramIntegrationHarness.rendererState(webView)
        expectNewestRevision(stillNewest, expected: newest, source: newestSource, revision: newestRevision)
        return MermaidRevisionCheckpoint(state: newest, source: newestSource, revision: newestRevision)
    }

    @MainActor
    private static func proveReadableDiagramFailure(
        _ webView: WKWebView,
        checkpoint: MermaidRevisionCheckpoint
    ) async throws {
        let partiallyInvalidSource = MermaidRendererFixture.flowOnly +
            "\n```mermaid\nnot-a-real-diagram\n  broken syntax\n```"
        try await MermaidDiagramIntegrationHarness.beginRejectedUpdate(
            webView,
            revision: checkpoint.revision + 1,
            source: partiallyInvalidSource
        )
        let failed = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "readable per-widget Mermaid failure",
            requiresNativeCommit: false
        ) {
            $0.source == partiallyInvalidSource
                && $0.committedRevision == checkpoint.revision + 1
                && $0.lastError != nil
        }
        #expect(failed.commitCount == checkpoint.state.commitCount + 1)
        #expect(failed.engines == ["beautiful", "error"])
        #expect(failed.diagrams.count == 2)
        #expect(failed.diagrams[1].hasShadowRoot)
        let revealed = try await MermaidDiagramIntegrationHarness.callAsync(
            webView,
            """
            window.OneViewDocumentBridge.revealSource(\(partiallyInvalidSource.utf16.count - 10));
            return window.OneViewDocumentBridge.inspect().source;
            """
        )
        #expect(revealed.contains("not-a-real-diagram"))
    }

    private static func expectFlowState(_ state: MermaidIntegrationState) throws {
        #expect(state.shellLoadCount == 1)
        #expect(state.commitCount == 1)
        #expect(!state.officialLoaded)
        #expect(state.officialBundleLoads == 0)
        #expect(state.workerGeneration == 1)
        #expect(state.workerRestarts == 0)
        let diagram = try #require(state.diagrams.first)
        #expect(state.diagrams.count == 1)
        #expect(diagram.hasShadowRoot)
        #expect(diagram.svgPresent)
        #expect(diagram.role == "img")
        #expect(diagram.ariaLabelledBy?.isEmpty == false)
        #expect(diagram.labels.contains { $0.localizedCaseInsensitiveContains("Decision") })
        #expect(state.resourceURLs.allSatisfy(isLocalResource))
    }

    private static func expectHybridState(
        _ state: MermaidIntegrationState,
        after previous: MermaidIntegrationState
    ) throws {
        #expect(state.shellLoadCount == 1)
        #expect(state.commitCount == previous.commitCount + 1)
        #expect(state.officialLoaded)
        #expect(state.officialBundleLoads == 1)
        #expect(state.workerGeneration == 1)
        #expect(state.workerRestarts == 0)
        try #require(state.diagrams.count == 3)
        #expect(!state.diagrams.contains { !$0.hasShadowRoot })
        #expect(!state.diagrams.contains { !$0.svgPresent })
        #expect(state.diagrams.flatMap(\.labels).contains { $0.localizedCaseInsensitiveContains("Task A") })
        #expect(state.resourceURLs.allSatisfy(isLocalResource))
    }

    private static func expectDetachedBuild(_ state: MermaidSameTurnState) {
        #expect(state.beforeSource == MermaidRendererFixture.hybrid)
        #expect(state.duringSource == MermaidRendererFixture.hybrid)
        #expect(state.beforeRevision == state.duringRevision)
        #expect(state.beforeCommitCount == state.duringCommitCount)
    }

    private static func expectAtomicCommit(
        _ state: MermaidIntegrationState,
        after previous: MermaidIntegrationState,
        firstRender: MermaidIntegrationState
    ) {
        #expect(state.commitCount == previous.commitCount + 1)
        #expect(state.engines == ["beautiful"])
        #expect(state.workerGeneration == 1)
        #expect(state.cacheHits > firstRender.cacheHits)
        #expect(state.cacheBytes <= state.cacheLimitBytes)
    }

    private static func expectNewestRevision(
        _ state: MermaidIntegrationState,
        expected: MermaidIntegrationState,
        source: String,
        revision: Int
    ) {
        #expect(state.source == source)
        #expect(state.committedRevision == revision)
        #expect(state.commitCount == expected.commitCount)
        #expect(state.workerGeneration == 1)
    }
}

private struct MermaidRevisionCheckpoint {
    let state: MermaidIntegrationState
    let source: String
    let revision: Int
}
