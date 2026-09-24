import AppKit
@preconcurrency import PDFKit

/// A viewport, not a second scroll view. PDFKit alone lays out and scrolls pages.
@MainActor
final class PDFCanvasView: NSView {
    let pdfView = OneViewPDFView(frame: .zero)
    var assetURL: URL?
    private var loadingRevision: UInt64 = 0
    private let displayReadiness = PDFDisplayReadinessGate()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displayBox = .cropBox
        pdfView.displaysPageBreaks = true
        pdfView.pageBreakMargins = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        pdfView.pageShadowsEnabled = false
        pdfView.autoScales = false
        pdfView.minScaleFactor = 0.01
        pdfView.maxScaleFactor = 64
        pdfView.backgroundColor = .clear
        pdfView.onDisplayCycle = { [weak self] revision in
            self?.completeDisplayCycle(revision: revision)
        }
        pdfView.frame = bounds
        addSubview(pdfView)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override func setFrameSize(_ newSize: NSSize) {
        let anchor = pdfView.owner?.captureAnchor(at: nil)
        super.setFrameSize(newSize)
        guard newSize.width > 0, newSize.height > 0 else { return }
        pdfView.frame = bounds
        pdfView.layoutSubtreeIfNeeded()
        if let anchor { pdfView.owner?.restoreAnchor(anchor) }
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        pdfView.frame = bounds
        // Never reassign scale here: layout also follows native links and zoom.
    }

    func beginLoading(document: PDFDocument, page: PDFPage) throws -> PDFLoadingReceipt {
        guard pdfView.document == nil else {
            throw PresentationPreparationError.renderingFailed
        }
        loadingRevision &+= 1
        pdfView.loadingRevision = loadingRevision
        pdfView.document = document
        pdfView.layoutDocumentView()
        pdfView.layoutSubtreeIfNeeded()
        pdfView.owner?.fitWidth()
        pdfView.owner?.goToPageTop(page)
        pdfView.owner?.restoreReadingPosition()
        pdfView.layoutSubtreeIfNeeded()
        pdfView.needsDisplay = true
        pdfView.displayIfNeeded()
        return PDFLoadingReceipt(revision: loadingRevision, document: document, page: page)
    }

    func matches(_ receipt: PDFLoadingReceipt) -> Bool {
        loadingRevision == receipt.revision && pdfView.document === receipt.document
            && pdfView.visiblePages.contains(where: { $0 === receipt.page })
    }

    func waitForFirstDisplay(_ receipt: PDFLoadingReceipt, timeout: Duration) async throws {
        try Task.checkCancellation()
        guard matches(receipt) else { throw CancellationError() }
        try await displayReadiness.wait(for: receipt.revision, timeout: timeout)
        guard matches(receipt) else { throw CancellationError() }
    }

    func invalidate() {
        loadingRevision &+= 1
        displayReadiness.cancelAll()
        pdfView.stopMonitoring()
        pdfView.onDisplayCycle = nil
        pdfView.document = nil
        pdfView.owner = nil
        removeFromSuperview()
    }

    private func completeDisplayCycle(revision: UInt64) {
        guard revision == loadingRevision, pdfView.document != nil, pdfView.currentPage != nil else { return }
        displayReadiness.acceptDisplay(revision: revision)
    }
}
