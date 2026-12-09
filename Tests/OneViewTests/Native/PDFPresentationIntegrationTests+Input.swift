import AppKit
@testable import OneView
@testable import OneViewApplication
import PDFKit
import Testing

extension PDFPresentationIntegrationTests {
    @MainActor
    @Test func nativePDFKeysYieldOnlyToEditableTextInputs() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()
        presentation.activate()
        let view = presentation.canvasView.pdfView
        let window = try #require(view.window)
        let text = NSTextView(frame: CGRect(x: 10, y: 10, width: 200, height: 30))
        text.isEditable = false
        text.isSelectable = true
        view.addSubview(text)
        defer {
            window.makeFirstResponder(view)
            text.removeFromSuperview()
        }
        #expect(window.makeFirstResponder(text))
        var directions: [NavigationDirection] = []
        view.canNavigateHorizontally = { _ in true }
        view.navigateHorizontally = { directions.append($0) }
        let nextFile = try pdfKeyEvent(keyCode: 124, window: window)
        let nextPage = try pdfKeyEvent(keyCode: 125, window: window)

        #expect(view.handleEvent(nextFile) == nil)
        #expect(directions == [.next])
        #expect(view.handleEvent(nextPage) == nil)
        #expect(presentation.pageIndex == 1)
        text.isEditable = true
        #expect(window.makeFirstResponder(text))
        #expect(view.handleEvent(nextFile) === nextFile)
        #expect(view.handleEvent(nextPage) === nextPage)
        #expect(directions == [.next])
        #expect(presentation.pageIndex == 1)
    }

    @MainActor
    @Test func singlePagePDFConsumesPageArrowsAndKeepsEditableInput() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try #require(PDFDocument(url: url))
        document.removePage(at: 1)
        #expect(document.write(to: url))
        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()
        let view = presentation.canvasView.pdfView
        let window = try #require(view.window)
        let scroll = try #require(view.nativeScrollView)
        let viewer = ViewerModel()
        let asset = ImageAsset(url: url)
        viewer.publishState(.presented(asset, .pdf(presentation)))
        let input = ViewerFileNavigationInput(window: window, viewer: viewer)
        #expect(window.makeFirstResponder(view))
        let origin = scroll.contentView.bounds.origin
        let previousPage = try pdfKeyEvent(keyCode: 126, window: window)
        let nextPage = try pdfKeyEvent(keyCode: 125, window: window)

        #expect(viewer.navigableFrameCount == 1)
        #expect(input.consume(previousPage))
        #expect(input.consume(nextPage))
        #expect(presentation.pageIndex == 0)
        #expect(scroll.contentView.bounds.origin == origin)
        let field = NSTextField(frame: CGRect(x: 10, y: 10, width: 200, height: 30))
        view.addSubview(field)
        defer {
            window.makeFirstResponder(view)
            field.removeFromSuperview()
        }
        #expect(window.makeFirstResponder(field))
        #expect(!input.consume(previousPage))
        #expect(!input.consume(nextPage))
        #expect(scroll.contentView.bounds.origin == origin)
    }

    @MainActor
    @Test func detailZoomArrowKeysScrollViewportBeforeNavigatingAtHorizontalEdges() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()
        presentation.activate()
        let view = presentation.canvasView.pdfView
        let window = try #require(view.window)
        let scroll = try #require(view.nativeScrollView)
        #expect(window.makeFirstResponder(view))

        presentation.setScale(3)
        var directions: [NavigationDirection] = []
        view.canNavigateHorizontally = { _ in true }
        view.navigateHorizontally = { directions.append($0) }

        let initialOrigin = scroll.contentView.bounds.origin
        let rightArrow = try pdfKeyEvent(keyCode: 124, window: window)
        let downArrow = try pdfKeyEvent(keyCode: 125, window: window)
        #expect(view.handleEvent(rightArrow) == nil)
        #expect(directions.isEmpty)
        #expect(scroll.contentView.bounds.origin.x > initialOrigin.x)

        let afterRightY = scroll.contentView.bounds.origin.y
        #expect(view.handleEvent(downArrow) == nil)
        #expect(scroll.contentView.bounds.origin.y != afterRightY)
    }

    @MainActor
    @Test func verticalPDFInputIsImmediateButNavigationAndOrphanedTailsAreConsumed() throws {
        let view = OneViewPDFView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        var directions: [NavigationDirection] = []
        view.canNavigateHorizontally = { _ in true }
        view.navigateHorizontally = { directions.append($0) }
        #expect(try view.routeScroll(pdfScrollEvent(vertical: 1, phase: .began)))
        #expect(try view.routeScroll(pdfScrollEvent(vertical: 10, phase: .changed)))
        #expect(try view.routeScroll(pdfScrollEvent(phase: .ended)))
        #expect(try view.routeScroll(pdfScrollEvent(horizontal: 1, vertical: 12, momentum: .begin)))
        #expect(try view.routeScroll(pdfScrollEvent(momentum: .end)))

        #expect(try !view.routeScroll(pdfScrollEvent(horizontal: 60, phase: .began)))
        #expect(directions == [.next])
        #expect(try !view.routeScroll(pdfScrollEvent(horizontal: 1, vertical: 12, phase: .changed)))
        #expect(try !view.routeScroll(pdfScrollEvent(horizontal: 1, vertical: 12, momentum: .begin)))
        #expect(directions == [.next])
        view.stopMonitoring()
        #expect(try !view.routeScroll(pdfScrollEvent(horizontal: 1, vertical: 12, momentum: .begin)))
        #expect(try !view.routeScroll(pdfScrollEvent(momentum: .end)))
        #expect(try !view.routeScroll(pdfScrollEvent(vertical: 12, phase: .cancelled)))
        #expect(try view.routeScroll(pdfScrollEvent(vertical: -1, phase: .began)))
        #expect(directions == [.next])
    }

    @MainActor
    private func pdfKeyEvent(keyCode: UInt16, window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode
        ))
    }

    private func pdfScrollEvent(
        horizontal: Int32 = 0,
        vertical: Int32 = 0,
        phase: CGScrollPhase? = nil,
        momentum: CGMomentumScrollPhase? = nil
    ) throws -> NSEvent {
        let event = try #require(CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
            wheel1: vertical, wheel2: horizontal, wheel3: 0
        ))
        if let phase {
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        }
        if let momentum {
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue))
        }
        event.flags = []
        return try #require(NSEvent(cgEvent: event))
    }
}
