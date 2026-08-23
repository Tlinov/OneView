import AppKit
@preconcurrency import PDFKit

@MainActor
final class PDFCanvasView: NSView {
    let pdfView: OneViewPDFView
    var singleClick: () -> Void = {}
    var assetURL: URL?

    private var renderingScale: CGFloat = 1
    private var loadingRevision: UInt64 = 0
    private let displayReadiness = PDFDisplayReadinessGate()
    private lazy var clickRecognizer: NSClickGestureRecognizer = {
        let recognizer = NSClickGestureRecognizer(target: self, action: #selector(primaryClick))
        recognizer.numberOfClicksRequired = 1
        recognizer.delaysPrimaryMouseButtonEvents = false
        recognizer.delegate = self
        return recognizer
    }()

    init() {
        pdfView = OneViewPDFView(frame: .zero)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        pdfView.displayMode = .singlePage
        pdfView.displayBox = .mediaBox
        pdfView.displaysPageBreaks = false
        pdfView.pageBreakMargins = NSEdgeInsets()
        pdfView.pageShadowsEnabled = false
        pdfView.autoScales = false
        pdfView.minScaleFactor = 0.01
        pdfView.maxScaleFactor = 64
        pdfView.backgroundColor = .clear
        pdfView.onDisplayCycle = { [weak self] revision in
            self?.completeDisplayCycle(revision: revision)
        }
        pdfView.frame = bounds
        pdfView.autoresizingMask = [.width, .height]
        addSubview(pdfView)
        pdfView.addGestureRecognizer(clickRecognizer)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool {
        true
    }

    override func layout() {
        super.layout()
        pdfView.frame = bounds
        applyRenderingScale()
    }

    func show(page: PDFPage, sourceSize: CGSize) {
        pdfView.go(to: page)
        frame.size = CGSize(
            width: sourceSize.width * renderingScale,
            height: sourceSize.height * renderingScale
        )
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func beginLoading(
        document: PDFDocument,
        page: PDFPage
    ) throws -> PDFLoadingReceipt {
        guard pdfView.document == nil else {
            throw PresentationPreparationError.renderingFailed
        }
        loadingRevision &+= 1
        let revision = loadingRevision
        pdfView.loadingRevision = revision
        pdfView.document = document
        pdfView.go(to: page)
        pdfView.layoutSubtreeIfNeeded()
        pdfView.needsDisplay = true
        pdfView.displayIfNeeded()
        return PDFLoadingReceipt(
            revision: revision,
            document: document,
            page: page
        )
    }

    func matches(_ receipt: PDFLoadingReceipt) -> Bool {
        loadingRevision == receipt.revision
            && pdfView.document === receipt.document
            && pdfView.currentPage === receipt.page
    }

    func waitForFirstDisplay(
        _ receipt: PDFLoadingReceipt,
        timeout: Duration
    ) async throws {
        try Task.checkCancellation()
        guard matches(receipt) else { throw CancellationError() }
        try await displayReadiness.wait(for: receipt.revision, timeout: timeout)
        guard matches(receipt) else { throw CancellationError() }
    }

    func invalidate() {
        loadingRevision &+= 1
        displayReadiness.cancelAll()
        pdfView.onDisplayCycle = nil
        pdfView.document = nil
        removeFromSuperview()
    }

    @objc private func primaryClick() {
        singleClick()
    }

    private func applyRenderingScale() {
        guard pdfView.document != nil else { return }
        pdfView.scaleFactor = renderingScale
    }

    private func completeDisplayCycle(revision: UInt64) {
        guard revision == loadingRevision,
              pdfView.document != nil,
              pdfView.currentPage != nil
        else { return }
        displayReadiness.acceptDisplay(revision: revision)
    }
}

extension PDFCanvasView: NSGestureRecognizerDelegate {
    func gestureRecognizer(
        _: NSGestureRecognizer,
        shouldRecognizeSimultaneouslyWith _: NSGestureRecognizer
    ) -> Bool {
        true
    }
}

extension PDFCanvasView: ImageCanvasDocumentScaling {
    func imageCanvasSetMagnification(_ magnification: CGFloat, centeredAt _: CGPoint) {
        guard magnification.isFinite, magnification > 0 else { return }
        renderingScale = magnification
        applyRenderingScale()
    }
}
