import Foundation
@testable import OneView
import Testing

struct MermaidAssetLifecycleTests {
    @MainActor
    @Test("The renderer worker stays unloaded until the first compatible diagram")
    func beautifulWorkerLoadsOnDemand() async throws {
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("oneview-lazy-worker-\(UUID().uuidString).md"),
            format: .markdown,
            source: "# Document without diagrams\n\nThe renderer shell should stay light."
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }

        let plain = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "plain Markdown without a worker"
        ) { $0.source == document.source && $0.engines.isEmpty }
        #expect(plain.workerGeneration == 0)
        #expect(plain.workerAssetLoads == 0)

        document.replaceSource(MermaidRendererFixture.flowOnly)
        let flow = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "lazy Beautiful Mermaid worker"
        ) { $0.source == MermaidRendererFixture.flowOnly && $0.engines == ["beautiful"] }
        #expect(flow.workerGeneration == 1)
        #expect(flow.workerAssetLoads == 1)
        #expect(flow.resourceURLs.allSatisfy(isLocalResource))
    }

    private func isLocalResource(_ value: String) -> Bool {
        !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://")
    }
}
