import AppKit
import Foundation
@preconcurrency import PDFKit

@MainActor
final class PDFPresentationController: ObservableObject {
    typealias FirstFrameReadiness = @MainActor (
        PDFCanvasView,
        PDFLoadingReceipt,
        Duration
    ) async throws -> Void

    @Published private(set) var pageIndex: Int
    @Published private(set) var sourceGeometry: ImageSourceGeometry

    private(set) var url: URL
    let pageCount: Int
    let canvasView: PDFCanvasView

    private var ownedDocument: PDFDocument?
    private var initialPage: PDFPage?
    private let sourceFingerprint: String
    private let firstFrameReadiness: FirstFrameReadiness
    private var isPrepared = false
    private var isInvalidated = false

    private init(
        url: URL,
        document: PDFDocument,
        sourceFingerprint: String,
        pageIndex: Int,
        firstFrameReadiness: @escaping FirstFrameReadiness
    ) throws {
        guard document.pageCount > 0 else {
            throw PresentationPreparationError.unreadable
        }
        guard !document.isLocked else {
            throw PresentationPreparationError.passwordProtected
        }
        let pageIndex = min(max(pageIndex, 0), document.pageCount - 1)
        guard let page = document.page(at: pageIndex) else {
            throw PresentationPreparationError.unreadable
        }

        self.url = url.standardizedFileURL
        ownedDocument = document
        pageCount = document.pageCount
        self.sourceFingerprint = sourceFingerprint
        self.pageIndex = pageIndex
        initialPage = page
        self.firstFrameReadiness = firstFrameReadiness
        sourceGeometry = .points(Self.displayedSize(of: page))
        canvasView = PDFCanvasView()
        canvasView.frame.size = sourceGeometry.size
        canvasView.assetURL = self.url
    }

    static func load(
        _ source: PDFPreparedSource,
        pageIndex: Int,
        firstFrameReadiness: @escaping FirstFrameReadiness = PDFFirstFrameProbe.wait
    ) async throws -> PDFPresentationController {
        let slot = PDFVisibleDocumentLoadSlot()
        do {
            try await source.memoryBudget.withReservation(
                cost: source.parseWorkingBytes,
                priority: .visible
            ) {
                try Task.checkCancellation()
                try await slot.load(source)
                try Task.checkCancellation()
            }
            try Task.checkCancellation()
            return try PDFPresentationController(
                url: source.url,
                document: slot.take(),
                sourceFingerprint: source.sourceFingerprint,
                pageIndex: pageIndex,
                firstFrameReadiness: firstFrameReadiness
            )
        } catch {
            slot.discard()
            throw error
        }
    }

    var document: PDFDocument {
        guard let ownedDocument else {
            preconditionFailure("A retired PDF presentation has no document")
        }
        return ownedDocument
    }

    func prepare() async throws {
        guard !isPrepared else { return }
        guard !isInvalidated else { throw CancellationError() }
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "PrepareSurface",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("PrepareSurface", interval) }

        guard let document = ownedDocument, let initialPage else {
            throw CancellationError()
        }
        let loadingReceipt = try canvasView.beginLoading(document: document, page: initialPage)
        let frameInterval = signposter.beginInterval(
            "FirstExactFrame",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("FirstExactFrame", frameInterval) }
        try await firstFrameReadiness(canvasView, loadingReceipt, .seconds(2))
        try Task.checkCancellation()
        guard !isInvalidated, canvasView.matches(loadingReceipt) else {
            throw CancellationError()
        }
        guard sourceFingerprint == FileContentFingerprint.make(for: url) else {
            throw PresentationPreparationError.sourceChangedDuringPreparation
        }
        isPrepared = true
    }

    @discardableResult
    func selectPage(at index: Int) -> Bool {
        guard !isInvalidated, let document = ownedDocument,
              index >= 0, index < document.pageCount,
              index != pageIndex,
              let page = document.page(at: index)
        else { return false }
        pageIndex = index
        sourceGeometry = .points(Self.displayedSize(of: page))
        canvasView.show(page: page, sourceSize: sourceGeometry.size)
        return true
    }

    func move(to url: URL) {
        self.url = url.standardizedFileURL
        canvasView.assetURL = self.url
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        canvasView.invalidate()
        initialPage = nil
        ownedDocument = nil
    }

    private static func displayedSize(of page: PDFPage) -> CGSize {
        let size = page.bounds(for: .mediaBox).size
        let rotation = ((page.rotation % 360) + 360) % 360
        guard rotation == 90 || rotation == 270 else { return size }
        return CGSize(width: size.height, height: size.width)
    }
}

/// The visible parse crosses an async memory-admission boundary, but the
/// PDFKit object never does. This main-actor slot creates the document, checks
/// its exact source identity, and transfers it directly to the main-actor
/// presentation controller. Every failure clears the slot on the same actor.
@MainActor
private final class PDFVisibleDocumentLoadSlot {
    private var document: PDFDocument?

    func load(_ source: PDFPreparedSource) throws {
        precondition(document == nil)
        try Task.checkCancellation()
        guard source.sourceFingerprint == FileContentFingerprint.make(for: source.url) else {
            throw PresentationPreparationError.sourceChangedDuringPreparation
        }
        guard let document = PDFDocument(url: source.url) else {
            throw PresentationPreparationError.unreadable
        }
        guard !document.isLocked else {
            throw PresentationPreparationError.passwordProtected
        }
        guard document.pageCount > 0 else {
            throw PresentationPreparationError.unreadable
        }
        try Task.checkCancellation()
        guard source.sourceFingerprint == FileContentFingerprint.make(for: source.url),
              source.pageCount == document.pageCount
        else {
            throw PresentationPreparationError.sourceChangedDuringPreparation
        }
        self.document = document
    }

    func take() throws -> PDFDocument {
        guard let document else { throw PresentationPreparationError.unreadable }
        self.document = nil
        return document
    }

    func discard() {
        document = nil
    }
}

@MainActor
private enum PDFFirstFrameProbe {
    static func wait(
        for canvasView: PDFCanvasView,
        receipt: PDFLoadingReceipt,
        timeout: Duration
    ) async throws {
        try await canvasView.waitForFirstDisplay(receipt, timeout: timeout)
    }
}

struct PDFLoadingReceipt {
    let revision: UInt64
    let document: PDFDocument
    let page: PDFPage
}

@MainActor
final class PDFCanvasView: NSView {
    let pdfView: OneViewPDFView
    var singleClick: () -> Void = {}
    var assetURL: URL?

    private var renderingScale: CGFloat = 1
    private var loadingRevision: UInt64 = 0
    private var displayedRevision: UInt64 = 0
    private var displayWaiters: [UUID: PDFDisplayWaiter] = [:]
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
        if displayedRevision >= receipt.revision { return }

        let waiterID = UUID()
        let timeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: timeout)
                self?.failDisplayWaiter(
                    id: waiterID,
                    error: PresentationPreparationError.timedOut
                )
            } catch {}
        }
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    if displayedRevision >= receipt.revision {
                        continuation.resume()
                        return
                    }
                    displayWaiters[waiterID] = PDFDisplayWaiter(
                        revision: receipt.revision,
                        continuation: continuation,
                        timeoutTask: timeoutTask
                    )
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.failDisplayWaiter(id: waiterID, error: CancellationError())
                }
            }
        } catch {
            timeoutTask.cancel()
            throw error
        }
        timeoutTask.cancel()
        guard matches(receipt) else { throw CancellationError() }
    }

    func invalidate() {
        loadingRevision &+= 1
        failAllDisplayWaiters(with: CancellationError())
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
        displayedRevision = max(displayedRevision, revision)
        let completed = displayWaiters.filter { $0.value.revision <= displayedRevision }
        for (id, waiter) in completed {
            displayWaiters[id] = nil
            waiter.timeoutTask.cancel()
            waiter.continuation.resume()
        }
    }

    private func failDisplayWaiter(id: UUID, error: Error) {
        guard let waiter = displayWaiters.removeValue(forKey: id) else { return }
        waiter.timeoutTask.cancel()
        waiter.continuation.resume(throwing: error)
    }

    private func failAllDisplayWaiters(with error: Error) {
        let waiters = displayWaiters.values
        displayWaiters.removeAll(keepingCapacity: false)
        for waiter in waiters {
            waiter.timeoutTask.cancel()
            waiter.continuation.resume(throwing: error)
        }
    }
}

private struct PDFDisplayWaiter {
    let revision: UInt64
    let continuation: CheckedContinuation<Void, Error>
    let timeoutTask: Task<Void, Never>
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

final class OneViewPDFView: PDFView {
    var loadingRevision: UInt64 = 0
    var onDisplayCycle: ((UInt64) -> Void)?

    override func viewWillDraw() {
        super.viewWillDraw()
        let revision = loadingRevision
        guard revision > 0 else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, loadingRevision == revision else { return }
            onDisplayCycle?(revision)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let outerScrollView = enclosingImageCanvasScrollView else {
            super.scrollWheel(with: event)
            return
        }
        outerScrollView.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        guard let outerScrollView = enclosingImageCanvasScrollView else {
            super.magnify(with: event)
            return
        }
        outerScrollView.magnify(with: event)
    }
}
