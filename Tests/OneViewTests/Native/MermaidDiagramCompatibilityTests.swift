import Foundation
@testable import OneView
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
            state.commitCount == 1 && state.engines == [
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

        let supersession = try await harness.probeWorkerRevisionSupersession()
        #expect(supersession.engine == "beautiful")
        #expect(supersession.staleCode == "stale_revision")
        #expect(supersession.officialBundleLoads == 0)
        #expect(supersession.generation == 2)
        #expect(supersession.restarts == 1)
        #expect(supersession.running)
        #expect(supersession.elapsedMilliseconds < supersession.timeoutMilliseconds / 2)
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

    @MainActor
    @Test("Semantic parser gaps select official Mermaid without losing authored labels")
    func semanticCompatibilityFallsBackBeforeBeautifulCanDropMeaning() async throws {
        let harness = try await MermaidCompatibilityHarness.loadShell()
        defer { harness.close() }

        let analyses = try await harness.analyzeSources(MermaidRendererFixture.semanticFallbackSources)
        #expect(analyses.count == 5)
        #expect(analyses.allSatisfy { $0.supported && !$0.fullyConsumed })
        #expect(analyses[0].diagnosticCodes.contains("semantic_node_redefinition"))
        #expect(analyses[1].diagnosticCodes.contains("semantic_late_actor_declaration"))
        #expect(analyses[2].diagnosticCodes.contains("semantic_quoted_xy_category"))
        #expect(analyses[3].diagnosticCodes.contains("semantic_class_display_label"))
        #expect(analyses[4].diagnosticCodes.contains("unsupported_accessibility_metadata"))

        try await harness.update(source: MermaidRendererFixture.semanticFallbackDocument, revision: 1)
        let state = try await harness.waitForState(description: "semantic Mermaid fallbacks") {
            $0.engines == ["official", "official", "official", "official", "official"]
        }
        try #require(state.diagrams.count == 5)

        let flowLabels = state.diagrams[0].labels
        #expect(flowLabels.contains("Start"))
        #expect(flowLabels.contains("End"))
        #expect(!flowLabels.contains("A"))
        #expect(!flowLabels.contains("B"))

        let sequenceLabels = state.diagrams[1].labels
        #expect(sequenceLabels.contains("Alice"))
        #expect(sequenceLabels.contains("hello"))
        #expect(!sequenceLabels.contains("A"))

        let categoryLabels = state.diagrams[2].labels
        #expect(categoryLabels.contains("cold"))
        #expect(categoryLabels.contains("warm"))
        #expect(categoryLabels.contains("cache"))
        #expect(!categoryLabels.contains("\"cold\""))
        #expect(!categoryLabels.contains("\"warm\""))
        #expect(!categoryLabels.contains("\"cache\""))

        let classLabels = state.diagrams[3].labels
        #expect(classLabels.contains("Pet"))
        #expect(!classLabels.contains("Animal[\"Pet\"]"))

        #expect(state.diagrams[4].title == "Official")
        #expect(state.diagrams[4].labels.contains("Animal"))
        #expect(!state.diagrams[4].labels.contains("accTitle"))
    }

    @MainActor
    @Test("Diagram theme remains a default and preserves Mermaid style semantics")
    func authoredNodeAndLinkStylesWinOverTheSharedTheme() async throws {
        let harness = try await MermaidCompatibilityHarness.loadShell()
        defer { harness.close() }
        let source = """
        ```mermaid
        flowchart LR
          A[Styled] --> B[Target]
          style A fill:#ff0000,stroke:#00ff00,color:#0000ff
          linkStyle 0 stroke:#ff00ff,stroke-width:4px
        ```
        """

        try await harness.update(source: source, revision: 1)
        let state = try await harness.waitForState(description: "authored Mermaid styles") {
            $0.engines == ["official"]
        }
        let snapshot = try await harness.evaluateJavaScript("""
        JSON.stringify((() => {
          const host = document.createElement('div');
          host.style.cssText = 'position:fixed;left:-10000px;top:-10000px;pointer-events:none';
          const shadow = host.attachShadow({ mode: 'open' });
          shadow.innerHTML = window.OneViewDocumentBridge.svgForBlock(0) || '';
          document.body.append(host);
          const shape = shadow?.querySelector('.node rect,.node polygon,.node circle,.node ellipse');
          const label = shadow?.querySelector('.node text,.node tspan,.node .nodeLabel');
          const edge = shadow?.querySelector('.edgePath path,.flowchart-link,.edge');
          const labelStyle = label ? getComputedStyle(label) : null;
          const result = {
            fill: shape ? getComputedStyle(shape).fill : '',
            stroke: shape ? getComputedStyle(shape).stroke : '',
            textFill: labelStyle?.fill || '',
            textColor: labelStyle?.color || '',
            edge: edge ? getComputedStyle(edge).stroke : '',
            edgeWidth: edge ? getComputedStyle(edge).strokeWidth : ''
          };
          host.remove();
          return result;
        })())
        """)

        #expect(state.engines == ["official"])
        #expect(snapshot.contains("rgb(255, 0, 0)"))
        #expect(snapshot.contains("rgb(0, 255, 0)"))
        #expect(snapshot.contains("rgb(0, 0, 255)"))
        #expect(snapshot.contains("rgb(255, 0, 255)"))
        #expect(snapshot.contains("4px"))
    }

    @MainActor
    @Test("Final Mermaid SVG strips external resources and preserves local marker references")
    func finalSVGSanitizerUsesStructuralLocalReferencePolicy() async throws {
        let harness = try await MermaidCompatibilityHarness.loadShell()
        defer { harness.close() }

        let svg = try await harness.probeSVGSanitizer()
        #expect(!svg.contains("evil.example"))
        #expect(!svg.localizedCaseInsensitiveContains("<script"))
        #expect(!svg.localizedCaseInsensitiveContains("@import"))
        #expect(svg.contains("marker-end=\"url(#arrow)\""))
        #expect(svg.contains("stroke=\"url(#paint)\""))
        #expect(svg.contains("role=\"img\""))
    }

    @MainActor
    @Test("Swift vocabulary owns renderer DOM, accessibility, and stable failure codes")
    func rendererUsesTheCandidateVocabularyWithoutLeakingEngineErrors() async throws {
        let harness = try await MermaidCompatibilityHarness.loadShell()
        defer { harness.close() }
        let source = """
        ```mermaid
        flowchart LR
          A[Start] --> B[Ready]
        ```
        """

        let english = TextRendererVocabulary.localized(preferredLanguages: ["en"])
        try await harness.update(source: source, revision: 1, vocabulary: english)
        let englishState = try await harness.waitForState(description: "English SVG vocabulary") {
            $0.commitCount == 1 && $0.engines == ["beautiful"]
        }
        #expect(englishState.diagrams.first?.title == english.diagramTitle)
        #expect(
            englishState.diagrams.first?.desc == english.diagramDescriptionBeautiful
        )

        let russian = TextRendererVocabulary.localized(preferredLanguages: ["ru"])
        try await harness.update(source: source, revision: 2, vocabulary: russian)
        let russianState = try await harness.waitForState(description: "Russian SVG vocabulary") {
            $0.commitCount == 2 && $0.engines == ["beautiful"]
        }
        #expect(russianState.diagrams.first?.title == russian.diagramTitle)
        #expect(
            russianState.diagrams.first?.desc == russian.diagramDescriptionBeautiful
        )
        #expect(russianState.diagrams.first?.role == "img")
        #expect(russianState.diagrams.first?.ariaLabelledBy?.isEmpty == false)

        try await Self.expectLocalizedFailureDOM(in: harness, vocabulary: russian)
    }
}

private extension MermaidDiagramCompatibilityTests {
    @MainActor
    static func expectLocalizedFailureDOM(
        in harness: MermaidCompatibilityHarness,
        vocabulary: TextRendererVocabulary
    ) async throws {
        let source = """
        # Проверка

        - [ ] задача

        ![Недоступно](https://example.invalid/image.png)

        ```mermaid
        this is deliberately invalid Mermaid syntax
        ```
        """
        try await harness.update(source: source, revision: 3, vocabulary: vocabulary)
        let failure = try await harness.waitForState(description: "localized failure DOM") {
            $0.commitCount == 3 && $0.engines == ["error"]
        }
        #expect(failure.diagrams.first?.diagnosticCodes == ["official_render_failed"])

        let dom = try await localizedFailureDOM(in: harness)
        #expect(dom["taskLabel"] as? String == vocabulary.taskMarkComplete)
        #expect(dom["imageText"] as? String == vocabulary.imageUnavailable)
        #expect(dom["imageRole"] as? String == "button")
        #expect(dom["title"] as? String == vocabulary.diagramFailureTitle)
        #expect(dom["message"] as? String == vocabulary.diagramFailureMessage)
        #expect(dom["button"] as? String == vocabulary.diagramOpenSource)
        #expect(dom["summary"] as? String == vocabulary.diagramShowSource)
        #expect(dom["diagnosticCodes"] as? String == "official_render_failed")
        #expect(dom["lastError"] as? String == "official_render_failed")
        #expect(dom["webSearchPanels"] as? Int == 0)
    }

    @MainActor
    static func localizedFailureDOM(
        in harness: MermaidCompatibilityHarness
    ) async throws -> [String: Any] {
        let json = try await harness.evaluateJavaScript("""
        JSON.stringify((() => {
          const diagram = document.querySelector('.oneview-diagram');
          const panel = diagram?.shadowRoot?.querySelector('.diagram-error');
          const image = document.querySelector('.oneview-image-widget.is-error');
          return {
            taskLabel: document.querySelector('.oneview-task-checkbox')?.getAttribute('aria-label') || '',
            imageText: image?.textContent || '',
            imageRole: image?.getAttribute('role') || '',
            title: panel?.querySelector('strong')?.textContent || '',
            message: panel?.querySelector('p')?.textContent || '',
            button: panel?.querySelector('button')?.textContent || '',
            summary: panel?.querySelector('summary')?.textContent || '',
            diagnosticCodes: diagram?.dataset.diagnosticCodes || '',
            lastError: window.OneViewDocumentBridge.inspect().lastError || '',
            webSearchPanels: document.querySelectorAll('.cm-panel.cm-search').length
          };
        })())
        """)
        let data = try #require(json.data(using: .utf8))
        return try #require(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
    }

    private static func expectDocumentContract(_ state: MermaidCompatibilityRendererState) {
        #expect(state.shellLoadCount == 1)
        #expect(state.navigationCount == 0)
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
        #expect(diagrams[8].title == "Official accessibility line")
        #expect(diagrams[8].desc == "Legal Mermaid metadata that the Beautiful compatibility contract does not consume")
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
        #expect(analyses[8].diagnosticCodes.contains("unsupported_accessibility_metadata"))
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
        guard let directory = ProcessInfo.processInfo.environment["ONEVIEW_DIAGRAM_VISUAL_RECEIPT"] else { return }
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try light.write(to: url.appendingPathComponent("diagram-corpus-light.png"), options: .atomic)
        try dark.write(to: url.appendingPathComponent("diagram-corpus-dark.png"), options: .atomic)
    }
}
