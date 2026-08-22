import Foundation
@testable import OneView
import Testing
import WebKit

struct MermaidDiagramPresentationTests {
    @MainActor
    @Test("A real WKWebView shows connected arrows without a card and supports native magnification")
    func visibleEdgesTransparentHostAndTrackpadZoom() async throws {
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("oneview-diagram-presentation-\(UUID().uuidString).md"),
            format: .markdown,
            source: MermaidRendererFixture.flowOnly
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }

        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "visible Beautiful Mermaid flowchart"
        ) { $0.engines == ["beautiful"] }

        let appearance = try await presentationState(webView)
        #expect(appearance.edgeLength > 10)
        #expect(!appearance.edgeStroke.isEmpty)
        #expect(appearance.edgeStroke != "none")
        #expect(appearance.edgeStroke != "rgba(0, 0, 0, 0)")
        #expect(appearance.edgeStrokeWidth > 0)
        #expect(!appearance.markerFill.isEmpty)
        #expect(appearance.markerFill != "none")
        #expect(appearance.markerFill != "rgb(0, 0, 0)")
        #expect(appearance.markerFill != "rgba(0, 0, 0, 0)")
        #expect(appearance.hostBorderWidth == 0)
        #expect(appearance.hostBackground == "rgba(0, 0, 0, 0)")
        #expect(appearance.hostPadding == 0)

        #expect(webView.allowsMagnification)
        let originalSVG = try await MermaidDiagramSVGContract.screenSVG(webView, blockIndex: 0)
        let renderCount = try await rendererCount(webView)
        webView.setMagnification(
            1.35,
            centeredAt: CGPoint(x: webView.bounds.midX, y: webView.bounds.midY)
        )
        #expect(abs(webView.magnification - 1.35) < 0.001)
        let renderCountAfterZoom = try await rendererCount(webView)
        let svgAfterZoom = try await MermaidDiagramSVGContract.screenSVG(webView, blockIndex: 0)
        #expect(renderCountAfterZoom == renderCount)
        #expect(svgAfterZoom == originalSVG)
        webView.setMagnification(1, centeredAt: .zero)
    }

    @MainActor
    private func presentationState(_ webView: WKWebView) async throws -> DiagramPresentationState {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify((() => {
              const host = document.querySelector('.oneview-diagram');
              const svg = host?.shadowRoot?.querySelector('svg');
              const edge = svg?.querySelector('polyline.edge, path.edge, path.flowchart-link');
              const marker = svg?.querySelector('marker polygon, marker path');
              const edgeStyle = edge ? getComputedStyle(edge) : null;
              const hostStyle = host ? getComputedStyle(host) : null;
              return {
                edgeLength: edge?.getTotalLength?.() || 0,
                edgeStroke: edgeStyle?.stroke || '',
                edgeStrokeWidth: Number.parseFloat(edgeStyle?.strokeWidth || '0'),
                markerFill: marker ? getComputedStyle(marker).fill : '',
                hostBorderWidth: Number.parseFloat(hostStyle?.borderTopWidth || '0'),
                hostBackground: hostStyle?.backgroundColor || '',
                hostPadding: Number.parseFloat(hostStyle?.paddingTop || '0')
              };
            })())
            """
        )
        return try DiagramPresentationState(json: json)
    }

    @MainActor
    private func rendererCount(_ webView: WKWebView) async throws -> Int {
        let value = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            "String(window.OneViewDocumentBridge.inspect().renderer.renderCount)"
        )
        return Int(value) ?? -1
    }
}

private struct DiagramPresentationState {
    let edgeLength: Double
    let edgeStroke: String
    let edgeStrokeWidth: Double
    let markerFill: String
    let hostBorderWidth: Double
    let hostBackground: String
    let hostPadding: Double

    init(json: String) throws {
        guard let data = json.data(using: .utf8),
              let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw DiagramPresentationError.invalidState }
        edgeLength = payload["edgeLength"] as? Double ?? 0
        edgeStroke = payload["edgeStroke"] as? String ?? ""
        edgeStrokeWidth = payload["edgeStrokeWidth"] as? Double ?? 0
        markerFill = payload["markerFill"] as? String ?? ""
        hostBorderWidth = payload["hostBorderWidth"] as? Double ?? 0
        hostBackground = payload["hostBackground"] as? String ?? ""
        hostPadding = payload["hostPadding"] as? Double ?? 0
    }
}

private enum DiagramPresentationError: Error {
    case invalidState
}
