import AppKit
@preconcurrency import PDFKit

/// A viewport, not a second scroll view. PDFKit alone lays out and scrolls pages.
@MainActor
final class PDFCanvasView: NSView {
    private static let multiPageBreakMargins = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
    private static let documentBackdropColor = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(srgbRed: 0.145, green: 0.145, blue: 0.155, alpha: 1)
        }
        return NSColor(srgbRed: 0.86, green: 0.86, blue: 0.88, alpha: 1)
    }

    let pdfView = OneViewPDFView(frame: .zero)
    var assetURL: URL?
    private var loadingRevision: UInt64 = 0
    private let displayReadiness = PDFDisplayReadinessGate()
    private weak var observedWindow: NSWindow?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displayBox = .cropBox
        pdfView.displaysPageBreaks = true
        pdfView.pageBreakMargins = Self.multiPageBreakMargins
        pdfView.pageShadowsEnabled = true
        pdfView.autoScales = false
        pdfView.minScaleFactor = 0.01
        pdfView.maxScaleFactor = 64
        pdfView.backgroundColor = Self.documentBackdropColor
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
        // SwiftUI can repeat the same proposal while reflecting PDFKit's
        // viewport. Repositioning an unchanged canvas would invalidate it again.
        guard newSize != frame.size else { return }
        let owner = pdfView.owner
        let anchor = owner?.fullScreenReadingAnchor == nil ? owner?.captureAnchor(at: nil) : nil
        super.setFrameSize(newSize)
        guard newSize.width > 0, newSize.height > 0 else { return }
        pdfView.frame = bounds
        pdfView.layoutSubtreeIfNeeded()
        owner?.refitAfterViewportChange()
        if owner?.restoreFullScreenReadingAnchor() != true, let anchor { owner?.restoreAnchor(anchor) }
        owner?.syncScrollIndicator(userScrolled: false)
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        pdfView.frame = bounds
        // Never reassign scale here: layout also follows native links and zoom.
        if pdfView.owner?.fullScreenReadingAnchor != nil {
            pdfView.layoutSubtreeIfNeeded()
            pdfView.owner?.restoreFullScreenReadingAnchor()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard observedWindow !== window else { return }
        stopObservingFullScreen()
        guard let window else { return }
        observedWindow = window
        for name in [NSWindow.willEnterFullScreenNotification, NSWindow.willExitFullScreenNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(fullScreenResizeWillBegin), name: name, object: window
            )
        }
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(fullScreenResizeDidEnd), name: name, object: window
            )
        }
    }

    func beginLoading(document: PDFDocument, page: PDFPage) throws -> PDFLoadingReceipt {
        guard pdfView.document == nil else {
            throw PresentationPreparationError.renderingFailed
        }
        loadingRevision &+= 1
        let hasMultiplePages = document.pageCount > 1
        pdfView.displaysPageBreaks = hasMultiplePages
        pdfView.pageBreakMargins = hasMultiplePages ? Self.multiPageBreakMargins : NSEdgeInsets()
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

    func replaceDocument(_ document: PDFDocument, page: PDFPage) {
        loadingRevision &+= 1
        let hasMultiplePages = document.pageCount > 1
        pdfView.stopSmoothScroll()
        pdfView.scrollRouter.reset()
        pdfView.displaysPageBreaks = hasMultiplePages
        pdfView.pageBreakMargins = hasMultiplePages ? Self.multiPageBreakMargins : NSEdgeInsets()
        pdfView.loadingRevision = loadingRevision
        pdfView.document = document
        pdfView.layoutDocumentView()
        pdfView.layoutSubtreeIfNeeded()
        pdfView.go(to: PDFDestination(page: page, at: CGPoint(x: 0, y: page.bounds(for: .cropBox).maxY)))
        pdfView.needsDisplay = true
    }

    func matches(_ receipt: PDFLoadingReceipt) -> Bool {
        loadingRevision == receipt.revision && pdfView.document === receipt.document
            && (pdfView.currentPage === receipt.page
                || pdfView.visiblePages.contains(where: { $0 === receipt.page }))
    }

    func waitForFirstDisplay(_ receipt: PDFLoadingReceipt, timeout: Duration) async throws {
        try Task.checkCancellation()
        guard loadingRevision == receipt.revision, pdfView.document === receipt.document else {
            throw CancellationError()
        }
        try await displayReadiness.wait(for: receipt.revision, timeout: timeout)
        guard matches(receipt) else { throw CancellationError() }
    }

    func invalidate() {
        loadingRevision &+= 1
        displayReadiness.cancelAll()
        stopObservingFullScreen()
        pdfView.stopMonitoring()
        pdfView.onDisplayCycle = nil
        pdfView.document = nil
        pdfView.owner = nil
        removeFromSuperview()
        pdfView.stopObservingViewport()
    }

    private func completeDisplayCycle(revision: UInt64) {
        guard revision == loadingRevision, pdfView.document != nil, pdfView.currentPage != nil else { return }
        displayReadiness.acceptDisplay(revision: revision)
    }

    @objc private func fullScreenResizeWillBegin(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        pdfView.owner?.beginFullScreenResize()
    }

    @objc private func fullScreenResizeDidEnd(_ notification: Notification) {
        guard let window, notification.object as? NSWindow === window else { return }
        pdfView.owner?.finishFullScreenResize(in: window)
    }

    private func stopObservingFullScreen() {
        for name in [
            NSWindow.willEnterFullScreenNotification, NSWindow.didEnterFullScreenNotification,
            NSWindow.willExitFullScreenNotification, NSWindow.didExitFullScreenNotification,
        ] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
        }
        observedWindow = nil
        pdfView.owner?.cancelFullScreenResize()
    }
}
