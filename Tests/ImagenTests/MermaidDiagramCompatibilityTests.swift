import Foundation
@testable import Imagen
import Testing

@Suite(.serialized)
struct MermaidDiagramCompatibilityTests {
    @MainActor
    @Test("Hybrid Mermaid renderer proves compatibility corpus in a real WKWebView")
    func compatibilityCorpusUsesPerBlockEnginesAndStableThemeTokens() async throws {
        let harness = try await MermaidCompatibilityHarness.loadShell()
        defer { harness.close() }

        try await harness.update(source: MermaidRendererFixture.compatibilityCorpus, revision: 1)
        let state = try await harness.waitForState(description: "compatibility corpus") { state in
            state.engines == [
                "beautiful", "beautiful", "beautiful", "beautiful", "beautiful", "beautiful",
                "official", "official", "official", "official", "official", "official",
            ]
        }

        Self.expectDocumentContract(state)
        Self.expectDiagramSemantics(state.diagrams)

        let lightPNG = try await harness.snapshotPNG()
        let beforeTheme = try await harness.snapshot()
        try await harness.applyDarkTokenOverride()
        let afterTheme = try await harness.snapshot()
        let darkPNG = try await harness.snapshotPNG()
        try Self.expectThemeContract(
            before: beforeTheme,
            after: afterTheme,
            lightPNG: lightPNG,
            darkPNG: darkPNG
        )

        let timeout = try await harness.probeWorkerTimeout()
        #expect(timeout.engine == "official")
        #expect(timeout.restarts == 1)
        #expect(!timeout.running)
    }

    @MainActor
    @Test("Compatibility analyzer exposes consumed tokens, diagnostics and full-consumption contract")
    func analyzerContractDistinguishesFullSupportUnknownConstructsAndUnsupportedTypes() async throws {
        let harness = try await MermaidCompatibilityHarness.loadShell()
        defer { harness.close() }

        let analyses = try await harness.analyzeSources(MermaidRendererFixture.compatibilitySources)
        #expect(analyses.count == 12)

        for index in 0 ..< 6 {
            #expect(analyses[index].supported)
            #expect(analyses[index].fullyConsumed)
            #expect(!analyses[index].consumedTokens.isEmpty)
            #expect(analyses[index].diagnosticCodes.isEmpty)
        }
        Self.expectSupportedTypes(analyses)
        Self.expectFallbackTypes(analyses)
        Self.expectUnknownSyntaxFallback(analyses)

        let adversarial = try await harness.analyzeSources(
            MermaidRendererFixture.adversarialCompatibilitySources
        )
        #expect(adversarial.count == MermaidRendererFixture.adversarialCompatibilitySources.count)
        #expect(!adversarial.contains { !$0.supported })
        #expect(adversarial.allSatisfy { !$0.fullyConsumed })
        #expect(adversarial.allSatisfy { $0.diagnosticCodes.contains("unconsumed_syntax") })
    }

    private static func expectDocumentContract(_ state: MermaidCompatibilityRendererState) {
        #expect(state.shellLoadCount == 1)
        #expect(state.navigationCount == 1)
        #expect(state.commitCount == 1)
        #expect(state.officialLoaded)
        #expect(state.officialBundleLoads == 1)
        #expect(state.resourceURLs.allSatisfy(isLocalResource))
        #expect(state.diagrams.count == 12)
        #expect(!state.diagrams.contains { !$0.hasShadowRoot })
        #expect(!state.diagrams.contains { !$0.svgPresent })
        #expect(state.diagrams.allSatisfy { $0.role == "img" })
        #expect(state.diagrams.allSatisfy { $0.ariaLabelledBy?.isEmpty == false })
        #expect(state.diagrams.allSatisfy { !$0.title.isEmpty && !$0.desc.isEmpty })
        #expect(state.diagrams.allSatisfy { !containsExternalResource($0.svgString) })
    }

    private static func expectDiagramSemantics(_ diagrams: [MermaidCompatibilityDiagramState]) {
        #expect(diagrams[0].text.contains("Старт") && diagrams[0].text.contains("Готово"))
        #expect(diagrams[0].text.contains("Параллельная"))
        #expect(diagrams[1].text.contains("Ожидание 入力"))
        #expect(diagrams[1].text.contains("Обработка 長い処理"))
        #expect(diagrams[1].text.contains("Проверка"))
        #expect(diagrams[2].text.contains("Пользователь") && diagrams[2].text.contains("Ответ"))
        #expect(diagrams[3].text.contains("Viewer") && diagrams[3].text.contains("Renderer"))
        #expect(diagrams[4].text.contains("CUSTOMER") && diagrams[4].text.contains("ORDER"))
        #expect(diagrams[5].text.contains("Latency") && diagrams[5].text.contains("cache"))
        #expect(diagrams[6].text.contains("Task A") && diagrams[6].text.contains("Official fallback"))
        #expect(diagrams[7].text.contains("Документ") && diagrams[7].text.contains("Branch"))
        #expect(diagrams[8].text.contains("Alpha") && diagrams[8].text.contains("Beta"))
        #expect(diagrams[9].text.contains("Критичная подпись состояния"))
        #expect(diagrams[10].text.contains("Directive") && diagrams[10].text.contains("Preserved"))
        #expect(diagrams[11].text.contains("Client") && diagrams[11].text.contains("shaded"))
    }

    private static func expectThemeContract(
        before: MermaidThemeSnapshot,
        after: MermaidThemeSnapshot,
        lightPNG: Data,
        darkPNG: Data
    ) throws {
        #expect(lightPNG.count > 20000)
        #expect(darkPNG.count > 20000)
        #expect(lightPNG != darkPNG)
        try writeVisualReceipts(light: lightPNG, dark: darkPNG)
        #expect(after.cssPaper == "rgb(18, 19, 22)")
        #expect(after.commitCount == before.commitCount)
        #expect(after.renderCount == before.renderCount)
        #expect(after.svgByBlock == before.svgByBlock)
        #expect(after.officialTextColor != before.officialTextColor)
        #expect(after.officialShapeColor != before.officialShapeColor)
        #expect(after.beautifulTextColor != before.beautifulTextColor)
        #expect(after.beautifulShapeColor != before.beautifulShapeColor)
        #expect(before.svgByBlock[6].contains("var(--ink, #202124)"))
        #expect(before.svgByBlock[6].contains("var(--paper, #f7f7f5)"))
        #expect(before.svgByBlock[6].contains("var(--accent, #317d98)"))
    }

    private static func expectSupportedTypes(_ analyses: [MermaidAnalysisState]) {
        #expect(analyses[0].diagramType == "flowchart")
        #expect(analyses[0].consumedTokens.contains { $0.kind == "subgraph_start" })
        #expect(analyses[0].consumedTokens.contains { $0.kind == "subgraph_end" })
        #expect(analyses[1].diagramType == "state")
        #expect(analyses[2].diagramType == "sequence")
        #expect(analyses[3].diagramType == "class")
        #expect(analyses[4].diagramType == "er")
        #expect(analyses[5].diagramType == "xychart")
    }

    private static func expectFallbackTypes(_ analyses: [MermaidAnalysisState]) {
        #expect(!analyses[6].supported)
        #expect(analyses[6].diagramType == "gantt")
        #expect(analyses[6].diagnosticCodes.contains("unsupported_diagram_type"))
        #expect(!analyses[7].supported)
        #expect(analyses[7].diagramType == "mindmap")
        #expect(analyses[7].diagnosticCodes.contains("unsupported_diagram_type"))
    }

    private static func expectUnknownSyntaxFallback(_ analyses: [MermaidAnalysisState]) {
        #expect(analyses[8].supported)
        #expect(!analyses[8].fullyConsumed)
        #expect(analyses[8].diagnosticCodes.contains("unconsumed_syntax"))
        #expect(analyses[8].consumedTokens.contains { $0.kind == "node_or_edge" })
        #expect(analyses[9].supported)
        #expect(!analyses[9].fullyConsumed)
        #expect(analyses[9].diagnosticCodes.contains("unconsumed_syntax"))
        #expect(analyses[10].supported)
        #expect(!analyses[10].fullyConsumed)
        #expect(analyses[10].diagnosticCodes.contains("unsupported_directive"))
        #expect(analyses[11].supported)
        #expect(!analyses[11].fullyConsumed)
        #expect(analyses[11].diagnosticCodes.contains("unconsumed_syntax"))
    }

    private static func isLocalResource(_ value: String) -> Bool {
        !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://")
    }

    private static func containsExternalResource(_ svg: String) -> Bool {
        let normalized = svg.lowercased()
        return normalized.contains("@import") ||
            normalized.contains("url(http") ||
            normalized.contains("href=\"http") ||
            normalized.contains("href='http") ||
            normalized.contains("src=\"http") ||
            normalized.contains("src='http")
    }

    private static func writeVisualReceipts(light: Data, dark: Data) throws {
        guard let directory = ProcessInfo.processInfo.environment["IMAGEN_DIAGRAM_VISUAL_RECEIPT"] else { return }
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try light.write(to: url.appendingPathComponent("diagram-corpus-light.png"), options: .atomic)
        try dark.write(to: url.appendingPathComponent("diagram-corpus-dark.png"), options: .atomic)
    }
}
