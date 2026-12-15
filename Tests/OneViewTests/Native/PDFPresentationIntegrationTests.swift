import AppKit
import Combine
import CoreText
import Foundation
@testable import OneView
@testable import OneViewApplication
import PDFKit
import Testing

@Suite(.serialized)
struct PDFPresentationIntegrationTests {
    @MainActor
    @Test func visiblePDFDocumentIsReleasedWithItsMainActorController() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try await PDFPreparedSource.load(url)

        for _ in 0 ..< 20 {
            var presentation: PDFPresentationController? = try await .load(
                source,
                pageIndex: 0,
                firstFrameReadiness: { _, _, _ in }
            )
            let document = WeakPDFDocumentReference(presentation?.document)

            presentation?.invalidate()
            presentation = nil

            #expect(document.value == nil)
        }
    }

    @MainActor
    @Test func livePDFKeepsTextLinksAndVectorZoomInOneController() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }

        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        let host = PDFPresentationTestWindow.shared.host
        host.mount(.pdf(presentation))
        try await presentation.prepare()

        #expect(presentation.pageCount == 2)
        #expect(presentation.canvasView.pdfView.document === presentation.document)
        #expect(presentation.canvasView.pdfView.displayMode == .singlePageContinuous)
        let selection = try #require(
            presentation.document.findString("OneView", withOptions: .caseInsensitive).first
        )
        #expect(selection.string?.contains("OneView") == true)
        presentation.canvasView.pdfView.setCurrentSelection(selection, animate: false)
        #expect(presentation.canvasView.pdfView.currentSelection?.string?.contains("OneView") == true)

        let page = try #require(presentation.document.page(at: 0))
        #expect(page.annotations.contains(where: { $0.url?.absoluteString == "https://oneview.local" }))

        presentation.setScale(16)
        #expect(abs(presentation.canvasView.pdfView.scaleFactor - 16) < 0.001)
    }

    @MainActor
    @Test func mixedPageGeometryChangesInsideTheSameNativePresentation() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }

        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        let host = PDFPresentationTestWindow.shared.host
        host.mount(.pdf(presentation))
        try await presentation.prepare()
        let identity = ObjectIdentifier(presentation)
        let firstGeometry = presentation.sourceGeometry

        #expect(presentation.selectPage(at: 1))
        #expect(ObjectIdentifier(presentation) == identity)
        #expect(presentation.pageIndex == 1)
        #expect(presentation.sourceGeometry != firstGeometry)
        #expect(presentation.canvasView.pdfView.currentPage === presentation.document.page(at: 1))
    }

    @MainActor
    @Test func controllerCannotCommitBeforeItsInjectedFirstFrameReceipt() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try await PDFPreparedSource.load(url)
        let gate = PDFPreparationGate()
        let presentation = try await PDFPresentationController.load(
            source,
            pageIndex: 0,
            firstFrameReadiness: gate.wait
        )
        defer { presentation.invalidate() }
        let host = PDFPresentationTestWindow.shared.host
        host.mount(.pdf(presentation))
        let preparation = Task { try await presentation.prepare() }

        try await waitForPDFPreparation { gate.hasStarted }
        #expect(!gate.hasCompleted)
        gate.release()
        try await preparation.value
        #expect(gate.hasCompleted)
        #expect(gate.receivedTimeout == .seconds(2))
    }

    @MainActor
    @Test func sourceReplacementAtTheFirstFrameBoundaryCannotCommitMixedPDF() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try await PDFPreparedSource.load(url)
        let presentation = try await PDFPresentationController.load(
            source,
            pageIndex: 0,
            firstFrameReadiness: { _, _, _ in
                try Data("replacement".utf8).write(to: url, options: .atomic)
            }
        )
        defer { presentation.invalidate() }
        let host = PDFPresentationTestWindow.shared.host
        host.mount(.pdf(presentation))

        await #expect(
            throws: PresentationPreparationError.sourceChangedDuringPreparation
        ) {
            try await presentation.prepare()
        }
    }

    @MainActor
    @Test func zoomedPDFHandsAnEdgeDragFromPDFKitToFileNavigation() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()
        presentation.setScale(3)
        let view = presentation.canvasView.pdfView
        let scrollView = try #require(view.nativeScrollView)
        #expect(scrollView is ImageCanvasScrollView == false)
        scrollView.contentView.scroll(to: CGPoint(x: 200, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        var directions: [NavigationDirection] = []
        view.navigateHorizontally = { directions.append($0) }
        view.canNavigateHorizontally = { _ in true }
        let begins = try #require(horizontalScrollEvent(delta: 20, phase: .began))
        #expect(view.routeScroll(begins))
        #expect(directions.isEmpty)
        scrollView.contentView.scroll(to: CGPoint(x: 0, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let edgeOrigin = scrollView.contentView.bounds.origin
        let belowThreshold = try #require(horizontalScrollEvent(delta: 47, phase: .changed))
        #expect(!view.routeScroll(belowThreshold))
        #expect(directions.isEmpty)
        let crossesThreshold = try #require(horizontalScrollEvent(delta: 1, phase: .changed))
        #expect(!view.routeScroll(crossesThreshold))
        #expect(directions == [.next])
        #expect(scrollView.contentView.bounds.origin == edgeOrigin)
    }

    @MainActor
    @Test func nativeDestinationAndHistoryPublishActualPageAndNeverResetZoom() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()
        let view = presentation.canvasView.pdfView
        let second = try #require(presentation.document.page(at: 1))
        view.go(to: PDFDestination(page: second, at: CGPoint(x: 0, y: 500)))
        try await waitForPDFPreparation { presentation.pageIndex == 1 }
        #expect(presentation.pageIndex == 1)
        #expect(presentation.sourceGeometry.size == CGSize(width: 300, height: 500))
        #expect(presentation.selectPage(at: 0))
        #expect(presentation.pageIndex == 0)
        view.zoomIn(nil)
        let scale = view.scaleFactor
        presentation.canvasView.needsLayout = true
        presentation.canvasView.layoutSubtreeIfNeeded()
        #expect(view.scaleFactor == scale)
        #expect(presentation.scale == scale)
        #expect(presentation.selectPage(at: 1))
        #expect(view.scaleFactor == scale)
        let top = view.convert(second.bounds(for: .cropBox), from: second)
        #expect(abs(top.maxY - view.bounds.maxY) <= 9 * scale)
    }

    @MainActor
    @Test func croppedRotatedPageUsesSameVisibleGeometryForSourceAndNativeView() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try #require(PDFDocument(url: url))
        let page = try #require(document.page(at: 0))
        page.setBounds(CGRect(x: 50, y: 30, width: 300, height: 180), for: .cropBox)
        page.rotation = 90
        #expect(document.write(to: url))
        let source = try await PDFPreparedSource.load(url)
        #expect(source.firstPageGeometry.size == CGSize(width: 180, height: 300))
        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()
        #expect(presentation.sourceGeometry == source.firstPageGeometry)
        #expect(presentation.canvasView.pdfView.displayBox == .cropBox)
    }

    @MainActor
    @Test func lockedPDFFailsBeforePublishingANativeSurface() async throws {
        let locked = try makeLockedDocument()
        defer { try? FileManager.default.removeItem(at: locked) }

        await #expect(throws: PresentationPreparationError.passwordProtected) {
            _ = try await PDFPreparedSource.load(locked)
        }
    }

    @MainActor
    @Test func mainPDFPresentationNeverEntersTheRasterPipeline() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let probe = PDFRasterProbe()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: PDFForbiddenRasterDecoder(probe: probe))
        )
        let host = PDFPresentationTestWindow.shared.host
        let pendingMount = viewer.$pendingCandidate.sink { candidate in
            host.mount(candidate?.presentation)
        }
        defer {
            pendingMount.cancel()
            viewer.cancelOpening()
            viewer.committedPresentation?.invalidate()
            host.mount(nil)
        }

        viewer.open(url)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while !viewer.hasLivePDF, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(viewer.hasLivePDF, "Native PDF opening ended in \(viewer.state)")
        #expect(await probe.calls == 0)
    }

    func makeDocument() throws -> URL {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-live-pdf-\(UUID().uuidString).pdf")
        let consumer = try #require(CGDataConsumer(url: outputURL as CFURL))
        var mediaBox = CGRect(x: 0, y: 0, width: 400, height: 240)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))

        context.beginPDFPage(nil)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 180, y: 90, width: 16, height: 16))
        context.setFillColor(CGColor(red: 0, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 270, y: 90, width: 16, height: 16))
        context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: 10, y: 215, width: 16, height: 16))
        draw("Selectable OneView", in: context, at: CGPoint(x: 40, y: 140))
        try context.setURL(
            #require(URL(string: "https://oneview.local")) as CFURL,
            for: CGRect(x: 35, y: 125, width: 220, height: 40)
        )
        context.endPDFPage()

        mediaBox = CGRect(x: 0, y: 0, width: 300, height: 500)
        let mediaBoxData = withUnsafeBytes(of: &mediaBox) { Data($0) }
        context.beginPDFPage([kCGPDFContextMediaBox: mediaBoxData] as CFDictionary)
        draw("Second page", in: context, at: CGPoint(x: 40, y: 400))
        context.endPDFPage()
        context.closePDF()
        return outputURL
    }

    func makeLockedDocument() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-live-locked-\(UUID().uuidString).pdf")
        let consumer = try #require(CGDataConsumer(url: url as CFURL))
        var mediaBox = CGRect(x: 0, y: 0, width: 400, height: 240)
        let options = [
            kCGPDFContextUserPassword: "secret",
            kCGPDFContextOwnerPassword: "owner-secret",
            kCGPDFContextAllowsCopying: false,
            kCGPDFContextAllowsPrinting: false,
        ] as CFDictionary
        let context = try #require(CGContext(
            consumer: consumer,
            mediaBox: &mediaBox,
            options
        ))
        context.beginPDFPage(nil)
        draw("Protected OneView", in: context, at: CGPoint(x: 40, y: 140))
        context.endPDFPage()
        context.closePDF()
        return url
    }

    private func draw(_ string: String, in context: CGContext, at point: CGPoint) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 28, weight: .medium),
            .foregroundColor: NSColor.black,
        ]
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: string, attributes: attributes)
        )
        context.textPosition = point
        CTLineDraw(line, context)
    }

    private func horizontalScrollEvent(
        delta: Int32,
        phase: CGScrollPhase
    ) -> NSEvent? {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: 0,
            wheel2: delta,
            wheel3: 0
        ) else { return nil }
        event.setIntegerValueField(
            .scrollWheelEventScrollPhase,
            value: Int64(phase.rawValue)
        )
        event.flags = []
        return NSEvent(cgEvent: event)
    }
}

@MainActor
func loadPDFPresentation(
    _ url: URL,
    pageIndex: Int
) async throws -> PDFPresentationController {
    let source = try await PDFPreparedSource.load(url)
    return try await PDFPresentationController.load(source, pageIndex: pageIndex)
}

private final class WeakPDFDocumentReference {
    weak var value: PDFDocument?

    init(_ value: PDFDocument?) {
        self.value = value
    }
}

/// PDFKit's page tile tree is a window-backed AppKit surface. The serialized
/// integration suite therefore exercises every live controller in the same
/// persistent window, matching the one-window production lifecycle instead of
/// repeatedly rendering unattached PDFViews into temporary hosts.
@MainActor
final class PDFPresentationTestWindow {
    static let shared = PDFPresentationTestWindow()

    let host: PresentationPreparationHostView
    private let window: NSWindow

    private init() {
        NativeTestApplication.prepareForVisibleEvidence()
        let frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        host = PresentationPreparationHostView(frame: frame)
        window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        NativeTestApplication.present(window)
    }
}

@MainActor
private final class PDFPreparationGate {
    private(set) var hasStarted = false
    private(set) var hasCompleted = false
    private(set) var receivedTimeout: Duration?
    private var continuation: CheckedContinuation<Void, Never>?

    func wait(
        _: PDFCanvasView,
        _: PDFLoadingReceipt,
        timeout: Duration
    ) async throws {
        hasStarted = true
        receivedTimeout = timeout
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
        hasCompleted = true
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
func waitForPDFPreparation(
    timeout: Duration = .seconds(1),
    _ condition: @escaping @MainActor () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !condition(), clock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    guard condition() else { throw PresentationPreparationError.timedOut }
}

private extension ViewerModel {
    var hasLivePDF: Bool {
        guard case .presented(_, .pdf) = state else { return false }
        return true
    }
}

private actor PDFRasterProbe {
    private(set) var calls = 0

    func record() {
        calls += 1
    }
}

private struct PDFForbiddenRasterDecoder: RasterDecoder {
    let probe: PDFRasterProbe

    func decode(_: URL, frameIndex _: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        await probe.record()
        throw PresentationPreparationError.unsupported
    }
}
