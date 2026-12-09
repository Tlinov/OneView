import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing
import WebKit

extension ViewerDocumentNavigationIntegrationTests {
    @Test func mixedFormatsKeepNativeArrowNavigationAndReleaseInputFocus() async throws {
        let corpus = try PresentationParityCorpus()
        defer { corpus.remove() }
        let families: [PresentationParityFamily] = [.raster, .pdf, .text, .svg, .video, .systemPreview]
        let fixtures = try families.map { family in
            try #require(corpus.fixtures.first { $0.family == family })
        }
        let harness = try await ViewerDocumentNavigationHarness.open(
            urls: fixtures.map(\.url), directory: corpus.directory
        )
        defer { harness.close() }
        try await NativeTestApplication.withInputFocus(in: harness.window) {
            #expect(NSApp.keyWindow === harness.window)

            try await assertMountedFamily(fixtures[0], in: harness)
            try sendNavigationKey(124, in: harness.window)
            try await assertMountedFamily(fixtures[1], in: harness)
            try await assertPDFSearchOwnsOnlyActiveInput(in: harness)
            try sendNavigationKey(124, in: harness.window)
            try await assertMountedFamily(fixtures[2], in: harness)
            try await assertTextClickAndEscapeTransferInput(in: harness)

            for fixture in fixtures.dropFirst(3) {
                try sendNavigationKey(124, in: harness.window)
                try await assertMountedFamily(fixture, in: harness)
            }
            for fixture in fixtures.dropLast().reversed() {
                try sendNavigationKey(123, in: harness.window)
                try await assertMountedFamily(fixture, in: harness)
            }
        }
    }
}

private extension ViewerDocumentNavigationIntegrationTests {
    func assertMountedFamily(
        _ fixture: PresentationParityFixture, in harness: ViewerDocumentNavigationHarness
    ) async throws {
        let presentation = try await harness.waitForPresentedFile(fixture.url)
        let surface: NSView
        switch (fixture.family, presentation) {
        case let (.raster, .raster(raster)):
            let canvas = try #require(harness.window.contentView.flatMap {
                findNavigationSubview(CanvasImageView.self, in: $0)
            })
            #expect(canvas.displayedImage === raster.frame.image)
            surface = canvas
        case let (.pdf, .pdf(pdf)): surface = pdf.canvasView
        case let (.text, .text(text)): surface = text.canvasView
        case let (.svg, .svg(svg)): surface = svg.canvasView
        case let (.video, .video(video)): surface = video.canvasView
        case let (.systemPreview, .systemPreview(preview)): surface = preview.canvasView
        default:
            Issue.record("Wrong native engine for \(fixture.family): \(fixture.url.lastPathComponent)")
            return
        }
        let root = try #require(harness.window.contentView)
        let viewport = surface.enclosingScrollView ?? surface
        try await waitForPDFPreparation {
            root.layoutSubtreeIfNeeded()
            return viewport.convert(viewport.bounds, to: root) == root.bounds
        }
        #expect(surface.window === harness.window)
        #expect(!surface.isHiddenOrHasHiddenAncestor)
        #expect(ViewerInputFocus.editor(containing: harness.window.firstResponder)?.isEditingDocument != true)
        #expect((harness.window.firstResponder as? NSTextView)?.isFieldEditor != true)
    }

    func assertPDFSearchOwnsOnlyActiveInput(in harness: ViewerDocumentNavigationHarness) async throws {
        let pdf = try #require(harness.pdf)
        let view = pdf.canvasView.pdfView
        #expect(harness.window.makeFirstResponder(view))
        let root = try #require(harness.window.contentView)
        try await waitForPDFPreparation {
            harness.delegate.activeWindowCoordinator.presentationGeometry.windowMorphOperation == nil
        }
        let scale = view.scaleFactor
        try sendNavigationKey(3, characters: "f", modifiers: .command, in: harness.window)
        try #require(pdf.showsSearch, "The native Command-F route must open PDF search")
        try await waitForPDFPreparation {
            pdf.showsSearch && (harness.window.firstResponder as? NSTextView)?.isFieldEditor == true
        }
        #expect(view.convert(view.bounds, to: root) == root.bounds)
        #expect(view.scaleFactor == scale)
        let editor = try #require(harness.window.firstResponder as? NSTextView)
        #expect(editor.isEditable)
        editor.insertText("OneView", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await waitForPDFPreparation {
            pdf.searchQuery == "OneView" && !pdf.isSearching && !pdf.searchResults.isEmpty
        }
        let file = harness.viewer.visibleFileContext?.asset.url
        try sendNavigationKey(123, in: harness.window)
        try sendNavigationKey(124, in: harness.window)
        #expect(harness.viewer.pendingAsset == nil)
        #expect(harness.viewer.visibleFileContext?.asset.url == file)
        try sendNavigationKey(53, in: harness.window)
        try await waitForPDFPreparation { !pdf.showsSearch && harness.window.firstResponder === view }
        #expect(view.convert(view.bounds, to: root) == root.bounds)
        #expect(view.scaleFactor == scale)
    }

    func assertTextClickAndEscapeTransferInput(in harness: ViewerDocumentNavigationHarness) async throws {
        let text = try #require(harness.viewer.currentTextPresentation)
        let document = try #require(text.document)
        let source = document.source
        let webView = text.surface.webView
        _ = try await MermaidDiagramIntegrationHarness.waitForState(webView, description: "mixed text frame") {
            $0.source == source && !$0.pending
        }
        #expect(!webView.isEditingDocument)
        let initialFocus = try await MermaidDiagramIntegrationHarness.callAsync(webView, """
        return String(document.querySelector('.cm-content') === document.activeElement);
        """)
        #expect(initialFocus == "false")
        try await clickTextLine(in: webView)
        try await waitForPDFPreparation { webView.isEditingDocument }
        #expect(ViewerInputFocus.editor(containing: harness.window.firstResponder) === webView)
        try sendNavigationKey(124, in: harness.window)
        #expect(harness.viewer.pendingAsset == nil)
        #expect(harness.viewer.visibleFileContext?.asset.url == document.url)
        try sendNavigationKey(53, in: harness.window)
        try await waitForPDFPreparation { !webView.isEditingDocument }
        #expect(text.document?.source == source)
    }

    func clickTextLine(in webView: WKWebView) async throws {
        let encodedPoint = try await MermaidDiagramIntegrationHarness.callAsync(webView, """
        const line = Array.from(document.querySelectorAll('.cm-line'))
          .find(line => line.textContent.includes('Exact source'));
        if (!line) throw new Error('Authored text line is not visible');
        const rect = line.getBoundingClientRect();
        return JSON.stringify({x: rect.left + 12, y: rect.top + rect.height / 2});
        """)
        let point = try #require(JSONSerialization.jsonObject(with: Data(encodedPoint.utf8)) as? [String: Double])
        let pointerX = try #require(point["x"])
        let pointerY = try #require(point["y"])
        let local = CGPoint(x: pointerX, y: webView.isFlipped ? pointerY : webView.bounds.height - pointerY)
        #expect(webView.bounds.contains(local))
        let window = try #require(webView.window)
        try await waitForPDFPreparation { NSApp.isActive && window.isKeyWindow }
        let location = webView.convert(local, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            ))
            NSApp.sendEvent(event)
        }
    }

    func sendNavigationKey(
        _ code: UInt16, characters: String? = nil,
        modifiers: NSEvent.ModifierFlags = [], in window: NSWindow
    ) throws {
        let key = characters ?? [123: "\u{F702}", 124: "\u{F703}", 53: "\u{1B}"][code] ?? ""
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil,
            characters: key, charactersIgnoringModifiers: key,
            isARepeat: false, keyCode: code
        ))
        NSApp.sendEvent(event)
    }

    func findNavigationSubview<View: NSView>(_ type: View.Type, in root: NSView) -> View? {
        if let view = root as? View { return view }
        return root.subviews.lazy.compactMap { findNavigationSubview(type, in: $0) }.first
    }
}
