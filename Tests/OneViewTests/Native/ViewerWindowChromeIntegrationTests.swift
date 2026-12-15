import AppKit
@testable import OneView
@testable import OneViewApplication
import SwiftUI
import Testing

@Suite(.serialized)
struct ViewerWindowChromeIntegrationTests {
    @MainActor
    @Test(.requiresDesktop) func windowButtonsFollowTheSharedViewerChromeState() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("window-chrome-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let generated = try PDFPresentationIntegrationTests().makeDocument()
        let url = directory.appendingPathComponent("reading.pdf")
        try FileManager.default.moveItem(at: generated, to: url)

        let harness = try await ViewerDocumentNavigationHarness.open(urls: [url], directory: directory)
        defer { harness.close() }
        let viewer = harness.viewer
        let buttons = viewerWindowButtons(in: harness.window)
        #expect(buttons.count == 3)

        // Presented files open in seamless content-first mode: both header and traffic lights stay hidden.
        #expect(!viewer.showsChrome)
        #expect(!viewer.showsTopHeader)
        #expect(!viewer.showsWindowButtons)
        try await waitForPDFPreparation { buttons.allSatisfy(\.isHidden) }

        // A sibling navigation hint flashes only the header pill without waking traffic lights.
        viewer.flashNavigationHeaderHint()
        #expect(viewer.showsTopHeader)
        #expect(!viewer.showsWindowButtons)
        #expect(!buttons.contains { !$0.isHidden })
        viewer.dismissNavigationHeaderHint()

        // Hovering the top edge reveals both the header and traffic lights.
        viewer.setHoveredChromeZones([.top])
        #expect(viewer.showsTopHeader)
        #expect(viewer.showsWindowButtons)
        try await waitForPDFPreparation { buttons.allSatisfy { !$0.isHidden && $0.alphaValue > 0.99 } }

        viewer.setHoveredChromeZones([])
        #expect(!viewer.showsWindowButtons)
        try await waitForPDFPreparation { buttons.allSatisfy(\.isHidden) }

        // Clicking pins chrome visible until clicked again.
        viewer.handlePrimaryMediaClick()
        #expect(viewer.showsChrome)
        #expect(viewer.showsWindowButtons)
        try await waitForPDFPreparation { buttons.allSatisfy { !$0.isHidden && $0.alphaValue > 0.99 } }

        viewer.handlePrimaryMediaClick()
        #expect(!viewer.showsChrome)
        #expect(!viewer.showsWindowButtons)
        try await waitForPDFPreparation { buttons.allSatisfy(\.isHidden) }

        // A multipage PDF shows the resting left-edge indicator until leading hover opens the drawer.
        #expect(viewer.hasLeadingPageRailChrome)
        #expect(viewer.showsLeadingPageIndicator)
        #expect(!viewer.showsLeadingChrome)

        viewer.setHoveredChromeZones([.leading])
        #expect(viewer.showsLeadingChrome)
        #expect(!viewer.showsLeadingPageIndicator)
        #expect(!viewer.showsTopHeader)
        #expect(!viewer.showsWindowButtons)

        viewer.setHoveredChromeZones([])
        #expect(viewer.showsLeadingPageIndicator)
        #expect(!viewer.showsLeadingChrome)
    }

    @MainActor
    @Test(.requiresDesktop) func pdfChromeIsAnOverlayAndNeverMovesThePaintedDocument() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("full-bleed-pdf-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let generated = try PDFPresentationIntegrationTests().makeDocument()
        let url = directory.appendingPathComponent("reading.pdf")
        try FileManager.default.moveItem(at: generated, to: url)
        let harness = try await ViewerDocumentNavigationHarness.open(urls: [url], directory: directory)
        defer { harness.close() }
        let pdf = try #require(harness.pdf)
        let view = pdf.canvasView.pdfView
        let root = try #require(harness.window.contentView)
        pdf.fitWidth()
        let page = try #require(pdf.document.page(at: 0))
        let before = try await PDFPresentationIntegrationTests().renderedMark(view, page: page)
        let scale = view.scaleFactor
        for _ in 0 ..< 2 {
            harness.viewer.toggleChrome()
            try await waitForPDFPreparation {
                root.layoutSubtreeIfNeeded()
                harness.window.displayIfNeeded()
                return view.convert(view.bounds, to: root) == root.bounds
            }
            #expect(view.scaleFactor == scale)
            let after = try await PDFPresentationIntegrationTests().renderedMark(view, page: page)
            let tolerance = ReleasePerformanceBudgets.shared.manifest.interaction.maximumAnchorErrorPhysicalPixels
            #expect(Double(abs(before.center.x - after.center.x)) <= tolerance)
            #expect(Double(abs(before.center.y - after.center.y)) <= tolerance)
        }
    }

    @MainActor
    @Test func inlinePDFPageNumberRepaintsFromTheNativeOwnerWithoutShellChanges() async throws {
        let url = try PDFPresentationIntegrationTests().makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let pdf = try await loadPDFPresentation(url, pageIndex: 0)
        defer { pdf.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(pdf))
        try await pdf.prepare()
        let controls = PDFReaderControls(presentation: pdf)
        let capsule = NSHostingView(rootView: controls.inlineControls
            .foregroundStyle(.white).frame(width: 180, height: 44).background(.black))
        let window = NSWindow(contentRect: CGRect(x: 80, y: 80, width: 180, height: 44),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = capsule
        NativeTestApplication.present(window)
        defer {
            window.orderOut(nil)
            window.close()
        }
        let before = try paintedCapsule(capsule, in: window)
        #expect(try paintedCapsule(capsule, in: window) == before)
        #expect(pdf.selectPage(at: 1))
        // Only the page digit can change in this mounted piece. No chrome state,
        // root view replacement or interaction is allowed to refresh it.
        try await waitForPDFPreparation {
            guard let after = try? paintedCapsule(capsule, in: window) else { return false }
            return after != before
        }
        pdf.goBack()
        try await waitForPDFPreparation {
            guard let after = try? paintedCapsule(capsule, in: window) else { return false }
            return after == before
        }
    }

    @MainActor
    @Test func documentPageRailHidesSystemScrollBars() async throws {
        UserDefaults.standard.set("Always", forKey: "AppleShowScrollBars")
        defer { UserDefaults.standard.removeObject(forKey: "AppleShowScrollBars") }

        let url = try PDFPresentationIntegrationTests().makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let pdf = try await loadPDFPresentation(url, pageIndex: 0)
        defer { pdf.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(pdf))
        try await pdf.prepare()

        let layout = try #require(DocumentPageRailLayout(
            containerSize: CGSize(width: 900, height: 280),
            pageCount: pdf.pageCount
        ))
        let rail = DocumentPageRail(
            source: .pdf(pdf),
            selection: 0,
            layout: layout,
            onSelectPage: { _ in }
        )
        let host = NSHostingView(rootView: rail.padding(16))
        let window = NSWindow(
            contentRect: CGRect(x: 80, y: 80, width: 240, height: 320),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        NativeTestApplication.present(window)
        defer {
            window.orderOut(nil)
            window.close()
        }
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()

        let scrollViews = collectScrollViews(in: host)
        #expect(!scrollViews.isEmpty)
        for scrollView in scrollViews {
            let verticalVisible = scrollView.hasVerticalScroller
                && scrollView.verticalScroller?.isHidden == false
            #expect(!verticalVisible)
        }
    }

    @MainActor
    @Test func pdfScrollIndicatorTracksAndScrubsLongDocuments() async throws {
        let url = try PDFPresentationIntegrationTests().makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let pdf = try await loadPDFPresentation(url, pageIndex: 0)
        defer { pdf.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(pdf))
        try await pdf.prepare()
        pdf.activate()
        pdf.setScale(2)

        try await waitForPDFPreparation { pdf.scrollIndicator.metrics.isScrollable }
        let maxOffset = pdf.scrollIndicator.metrics.maximumScrollOffset
        #expect(maxOffset > 0)

        pdf.scrollToVerticalOffset(maxOffset)
        try await waitForPDFPreparation { pdf.pageIndex == pdf.pageCount - 1 }
        #expect(pdf.scrollIndicator.isScrollingActive)
        #expect(pdf.scrollIndicator.metrics.contentOffsetY > maxOffset * 0.8)

        pdf.scrollToVerticalOffset(0)
        try await waitForPDFPreparation { pdf.pageIndex == 0 }
        #expect(pdf.scrollIndicator.metrics.contentOffsetY <= 1)
    }

    @MainActor
    @Test(.requiresDesktop) func coldOpeningMultiPagePDFWithRememberedPageSucceedsOnFirstAttempt() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cold-remembered-pdf-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("long-doc.pdf")
        try makeTwelvePagePDF(at: url)
        defer { PDFReadingPositionStore.shared.forget(url) }

        let fingerprint = FileContentFingerprint.make(for: url)
        PDFReadingPositionStore.shared.remember(
            PDFReadingPosition(pageIndex: 4, normalizedX: 0.5, normalizedY: 0.5, scale: 1),
            for: url,
            fingerprint: fingerprint
        )

        let harness = try await ViewerDocumentNavigationHarness.open(urls: [url], directory: directory)
        defer { harness.close() }
        let pdf = try #require(harness.pdf)
        #expect(pdf.pageCount == 12)
        #expect(pdf.pageIndex == 4)
    }

    @MainActor
    @Test(.requiresDesktop) func pdfTextCursorDoesNotLeakThroughFloatingPageRailOverlay() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdf-rail-cursor-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let generated = try PDFPresentationIntegrationTests().makeDocument()
        let url = directory.appendingPathComponent("selectable.pdf")
        try FileManager.default.moveItem(at: generated, to: url)

        let harness = try await ViewerDocumentNavigationHarness.open(urls: [url], directory: directory)
        defer { harness.close() }
        let pdf = try #require(harness.pdf)
        let view = pdf.canvasView.pdfView
        harness.window.setContentSize(CGSize(width: 820, height: 600))
        harness.window.contentView?.layoutSubtreeIfNeeded()
        harness.window.displayIfNeeded()

        harness.viewer.setHoveredChromeZones([.leading])
        try await waitForPDFPreparation {
            harness.window.contentView?.layoutSubtreeIfNeeded()
            harness.window.displayIfNeeded()
            return harness.viewer.showsLeadingChrome
        }

        // Over the floating page rail, PDFKit's text cursor must stay arrow.
        let railPoint = CGPoint(x: 96, y: 300)
        NSCursor.iBeam.set()
        view.setCursorFor([.pageArea, .textArea], atWindowPoint: railPoint)
        #expect(NSCursor.current == NSCursor.arrow)

        // Over uncovered PDF text to the right of the rail, PDFKit still sets I-beam.
        let documentPoint = CGPoint(x: 520, y: 300)
        view.setCursorFor([.pageArea, .textArea], atWindowPoint: documentPoint)
        #expect(NSCursor.current == NSCursor.iBeam)
        NSCursor.arrow.set()
    }

    private func makeTwelvePagePDF(at url: URL) throws {
        let consumer = try #require(CGDataConsumer(url: url as CFURL))
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        for _ in 0 ..< 12 {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(box)
            context.endPDFPage()
        }
        context.closePDF()
    }

    @MainActor
    private func collectScrollViews(in view: NSView) -> [NSScrollView] {
        var result: [NSScrollView] = []
        if let scrollView = view as? NSScrollView {
            result.append(scrollView)
        }
        for subview in view.subviews {
            result.append(contentsOf: collectScrollViews(in: subview))
        }
        return result
    }

    @MainActor
    private func paintedCapsule(_ view: NSView, in window: NSWindow) throws -> Data {
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try #require(bitmap.bitmapData)
        return Data(bytes: data, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    }

    @MainActor
    private func viewerWindowButtons(in window: NSWindow) -> [NSButton] {
        [
            NSWindow.ButtonType.closeButton,
            .miniaturizeButton,
            .zoomButton,
        ].compactMap(window.standardWindowButton)
    }
}
