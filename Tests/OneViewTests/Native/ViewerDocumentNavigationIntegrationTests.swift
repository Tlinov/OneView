import AppKit
@testable import OneView
@testable import OneViewApplication
import PDFKit
import Testing

@MainActor
@Suite(.serialized, .requiresDesktop)
struct ViewerDocumentNavigationIntegrationTests {
    @Test func nativePDFReadingJourneyKeepsOneOwnerAndFocusBasedNavigation() async throws {
        let harness = try await ViewerDocumentNavigationHarness.openPDF()
        defer { harness.close() }
        try await assertContinuousWheelScrolling(harness)
        try await assertPageCommands(harness)
        try assertPageCommandsDuringReplacement(harness)
        try await assertThumbnailSize(harness)
        try assertFocusBasedFileNavigation(harness)
    }

    private func assertContinuousWheelScrolling(_ harness: ViewerDocumentNavigationHarness) async throws {
        let pdf = try #require(harness.pdf)
        let view = pdf.canvasView.pdfView
        let scroll = try #require(view.nativeScrollView)
        pdf.setScale(3)
        pdf.selectPage(at: 0)
        let origin = scroll.contentView.bounds.origin
        let scale = pdf.scale
        let event = try #require(verticalScrollEvent(delta: -24))

        #expect(view.routeScroll(event))
        scroll.scrollWheel(with: event)
        try await waitUntil { scroll.contentView.bounds.origin != origin }

        #expect(pdf.pageIndex == 0)
        #expect(pdf.scale == scale)
        #expect(harness.viewer.committedPresentation?.sharesLifecycleOwner(with: .pdf(pdf)) == true)
        #expect(scroll.contentView.bounds.origin.y - origin.y < scroll.contentSize.height)
        #expect(!containsImageCanvas(in: pdf.canvasView))
    }

    private func assertPageCommands(_ harness: ViewerDocumentNavigationHarness) async throws {
        let pdf = try #require(harness.pdf)
        let canvas = pdf.canvasView
        pdf.setScale(2)
        let scale = pdf.scale
        let frame = harness.window.frame
        let menu = OneViewMenuController(viewer: harness.viewer, controls: ViewerControls())
        menu.nextFrame()
        try await waitUntil { pdf.pageIndex == 1 }
        let page = try #require(pdf.document.page(at: 1))
        let rect = canvas.pdfView.convert(page.bounds(for: .cropBox), from: page)
        #expect(abs(rect.maxY - canvas.pdfView.bounds.maxY) <= 1)
        #expect(pdf.scale == scale)
        #expect(harness.window.frame == frame)
        #expect(pdf.canvasView === canvas)
        #expect(harness.viewer.navigationFrameIndex == 1)

        // Native/context commands and the app menu go through the same owner.
        canvas.pdfView.goToPreviousPage(nil)
        try await waitUntil { pdf.pageIndex == 0 }
        #expect(pdf.scale == scale)
        #expect(harness.viewer.navigationFrameIndex == 0)
        #expect(harness.window.frame == frame)
    }

    private func assertPageCommandsDuringReplacement(_ harness: ViewerDocumentNavigationHarness) throws {
        let viewer = harness.viewer
        let pdf = try #require(harness.pdf)
        let originalCatalog = viewer.catalog
        let originalIndex = viewer.selectedIndex
        let next = ImageAsset(url: harness.directory.appendingPathComponent("pending.pdf"))
        viewer.publishCatalog([next])
        viewer.publishSelectedIndex(0)
        viewer.publishPendingAsset(next)
        defer {
            viewer.publishPendingAsset(nil)
            viewer.publishCatalog(originalCatalog)
            viewer.publishSelectedIndex(originalIndex)
        }
        #expect(viewer.canShowNextFrame)
        let menu = OneViewMenuController(viewer: viewer, controls: ViewerControls())
        menu.nextFrame()
        #expect(pdf.pageIndex == 1)
        #expect(viewer.pendingAsset?.id == next.id)
        menu.previousFrame()
        #expect(pdf.pageIndex == 0)
    }

    private func assertFocusBasedFileNavigation(_ harness: ViewerDocumentNavigationHarness) throws {
        let pdf = try #require(harness.pdf)
        let input = ViewerFileNavigationInput(window: harness.window, viewer: harness.viewer)
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: harness.window.windowNumber, context: nil,
            characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}",
            isARepeat: false, keyCode: 124
        ))
        harness.window.makeFirstResponder(pdf.canvasView.pdfView)
        #expect(input.consume(event))
        #expect(pdf.pageIndex == 0)

        let field = NSTextField(frame: CGRect(x: 20, y: 20, width: 200, height: 24))
        harness.window.contentView?.addSubview(field)
        harness.window.makeFirstResponder(field)
        #expect(!input.consume(event))
        #expect(pdf.pageIndex == 0)
        harness.window.makeFirstResponder(nil)
        field.removeFromSuperview()
        #expect(input.consume(event))
    }

    private func assertThumbnailSize(_ harness: ViewerDocumentNavigationHarness) async throws {
        let asset = try #require(harness.viewer.visibleFileContext?.asset)
        let preview = await harness.viewer.documentPagePreviews.image(for: asset, at: 1, maxPixelSize: 160)
        let image = try #require(preview)
        #expect(max(image.width, image.height) <= 160)
    }

    private func containsImageCanvas(in view: NSView) -> Bool {
        view is ImageCanvasScrollView || view.subviews.contains { containsImageCanvas(in: $0) }
    }

    private func verticalScrollEvent(delta: Int32) -> NSEvent? {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
            wheel1: delta, wheel2: 0, wheel3: 0
        ) else { return nil }
        event.flags = []
        return NSEvent(cgEvent: event)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }
}

@MainActor
final class ViewerDocumentNavigationHarness {
    let viewer: ViewerModel
    let delegate: OneViewApplicationDelegate
    let window: NSWindow
    let directory: URL

    var pdf: PDFPresentationController? {
        guard case let .pdf(pdf)? = viewer.committedPresentation else { return nil }
        return pdf
    }

    init(
        viewer: ViewerModel,
        delegate: OneViewApplicationDelegate,
        window: NSWindow,
        directory: URL
    ) {
        self.viewer = viewer
        self.delegate = delegate
        self.window = window
        self.directory = directory
    }

    static func openPDF() async throws -> ViewerDocumentNavigationHarness {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pdf-navigation-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("reading.pdf")
        let consumer = try #require(CGDataConsumer(url: url as CFURL))
        var box = CGRect(x: 0, y: 0, width: 300, height: 600)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        for gray in [0.2, 0.8] {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: gray, alpha: 1))
            context.fill(box)
            context.endPDFPage()
        }
        context.closePDF()
        let harness = try await open(urls: [url], directory: directory)
        #expect(harness.pdf?.canvasView.window === harness.window)
        return harness
    }

    static func open(urls: [URL], directory: URL) async throws -> ViewerDocumentNavigationHarness {
        NativeTestApplication.prepareForVisibleEvidence()
        let viewer = ViewerModel()
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existing = application.windows
        delegate.application(application, open: urls)
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let window = try #require(application.windows.first { candidate in
            !existing.contains { $0 === candidate }
        })
        let harness = ViewerDocumentNavigationHarness(viewer: viewer, delegate: delegate,
                                                      window: window, directory: directory)
        do {
            _ = try await harness.waitForPresentedFile(#require(urls.first))
            return harness
        } catch {
            harness.close()
            throw error
        }
    }

    func waitForPresentedFile(_ url: URL) async throws -> PreparedPresentation {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            let mountCompleted = viewer.pendingAsset == nil && viewer.pendingCandidate == nil
                && viewer.presentationHandoff == nil
            if case let .presented(asset, presentation) = viewer.state, asset.url == url, mountCompleted {
                window.contentView?.layoutSubtreeIfNeeded()
                return presentation
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw PresentationPreparationError.unreadable
    }

    func close() {
        viewer.cancelOpening()
        if case let .presented(_, presentation) = viewer.state { presentation.invalidate() }
        window.orderOut(nil)
        window.close()
        for asset in viewer.catalog where asset.url.pathExtension == "pdf" {
            PDFReadingPositionStore.shared.forget(asset.url)
        }
        try? FileManager.default.removeItem(at: directory)
    }
}
