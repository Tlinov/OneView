import AppKit
import Foundation
@testable import Imagen
import Testing
import WebKit

@Suite(.serialized)
struct MarkdownBlankLineEditingTests {
    @MainActor
    @Test("A blank Markdown line owns its visible gap and remains editable")
    func clickingAndDeletingAnInterparagraphGapEditsTheRealSource() async throws {
        let first = "First paragraph."
        let source = "\(first)\n\nSecond paragraph."
        let document = EditableTextDocument(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("imagen-blank-line-\(UUID().uuidString).md"),
            format: .markdown,
            source: source
        )
        let (window, webView) = try await MermaidDiagramIntegrationHarness.hostedWindow(for: document)
        defer { window.orderOut(nil) }
        window.setContentSize(NSSize(width: 860, height: 620))
        window.contentView?.layoutSubtreeIfNeeded()
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "Markdown with an interparagraph gap"
        ) { $0.source == source }

        let gap = try await gapTarget(in: webView)
        try click(at: gap.point, window: window, webView: webView)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "live editor activated from the blank line"
        ) { $0.editorBlockIndex == 0 }
        let state = try await gapState(in: webView)

        #expect(state.selection == first.utf16.count + 1)
        #expect(abs(state.secondTop - gap.secondTop) < 1)
        let delete = try keyEvent("\u{7F}", keyCode: 51, in: webView)
        #expect(webView.performKeyEquivalent(with: delete))
        try await waitUntil { document.source == "\(first)\nSecond paragraph." }
    }
}

private extension MarkdownBlankLineEditingTests {
    @MainActor
    func gapTarget(in webView: WKWebView) async throws -> GapTarget {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify((() => {
              const blocks = [...document.querySelectorAll('#document > .imagen-block:not([hidden])')];
              const first = blocks[0].getBoundingClientRect();
              const second = blocks[1].getBoundingClientRect();
              const point = { x: first.left + 24, y: (first.bottom + second.top) / 2 };
              return { x: point.x, y: point.y, secondTop: second.top };
            })())
            """
        )
        let object = try jsonObject(json)
        return try GapTarget(object)
    }

    @MainActor
    func click(at clientPoint: CGPoint, window: NSWindow, webView: WKWebView) throws {
        let viewPoint = CGPoint(
            x: clientPoint.x,
            y: webView.isFlipped ? clientPoint.y : webView.bounds.height - clientPoint.y
        )
        let windowPoint = webView.convert(viewPoint, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type,
                location: windowPoint,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            ))
            if type == .leftMouseDown {
                webView.mouseDown(with: event)
            } else {
                webView.mouseUp(with: event)
            }
        }
    }

    @MainActor
    func gapState(in webView: WKWebView) async throws -> GapEditingState {
        let json = try await MermaidDiagramIntegrationHarness.evaluate(
            webView,
            """
            JSON.stringify({
              selection: document.querySelector('.imagen-block-editor').selectionStart,
              secondTop: document.querySelector('.imagen-block[data-block-index="1"]')
                .getBoundingClientRect().top
            })
            """
        )
        return try GapEditingState(jsonObject(json))
    }

    func jsonObject(_ json: String) throws -> [String: Double] {
        try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Double])
    }

    @MainActor
    func keyEvent(_ characters: String, keyCode: UInt16, in webView: WKWebView) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: webView.window?.windowNumber ?? 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ))
    }

    @MainActor
    func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}

private struct GapEditingState {
    let selection: Int
    let secondTop: Double

    init(_ object: [String: Double]) throws {
        selection = try Int(#require(object["selection"]))
        secondTop = try #require(object["secondTop"])
    }
}

private struct GapTarget {
    let point: CGPoint
    let secondTop: Double

    init(_ object: [String: Double]) throws {
        point = try CGPoint(x: #require(object["x"]), y: #require(object["y"]))
        secondTop = try #require(object["secondTop"])
    }
}
