import AppKit
import Foundation
@preconcurrency import PDFKit

struct PDFPreparedSource: @unchecked Sendable {
    let url: URL
    let document: PDFDocument

    static func load(
        _ url: URL,
        priority: TaskPriority = Task.currentPriority
    ) async throws -> PDFPreparedSource {
        let normalizedURL = url.standardizedFileURL
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "PrepareSource",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("PrepareSource", interval) }

        return try await Task.detached(priority: priority) {
            guard let document = PDFDocument(url: normalizedURL) else {
                throw PresentationPreparationError.unreadable
            }
            return PDFPreparedSource(url: normalizedURL, document: document)
        }.value
    }
}

@MainActor
final class PDFPresentationController: ObservableObject {
    @Published private(set) var pageIndex: Int
    @Published private(set) var sourceGeometry: ImageSourceGeometry

    private(set) var url: URL
    let document: PDFDocument
    let canvasView: PDFCanvasView

    private var isPrepared = false
    private var isInvalidated = false

    private init(url: URL, document: PDFDocument, pageIndex: Int) throws {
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
        self.document = document
        self.pageIndex = pageIndex
        sourceGeometry = .points(Self.displayedSize(of: page))
        canvasView = PDFCanvasView(document: document, page: page)
        canvasView.frame.size = sourceGeometry.size
        canvasView.assetURL = self.url
    }

    static func load(_ url: URL, pageIndex: Int) async throws -> PDFPresentationController {
        let source = try await PDFPreparedSource.load(url)
        try Task.checkCancellation()
        return try load(source, pageIndex: pageIndex)
    }

    static func load(
        _ source: PDFPreparedSource,
        pageIndex: Int
    ) throws -> PDFPresentationController {
        try PDFPresentationController(
            url: source.url,
            document: source.document,
            pageIndex: pageIndex
        )
    }

    var pageCount: Int {
        document.pageCount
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

        canvasView.layoutSubtreeIfNeeded()
        await Task.yield()
        try Task.checkCancellation()
        guard !isInvalidated else { throw CancellationError() }

        let frameInterval = signposter.beginInterval(
            "FirstExactFrame",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("FirstExactFrame", frameInterval) }
        guard canvasView.proveFirstFrame() else {
            throw PresentationPreparationError.renderingFailed
        }
        isPrepared = true
    }

    @discardableResult
    func selectPage(at index: Int) -> Bool {
        guard !isInvalidated, index >= 0, index < document.pageCount,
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
    }

    private static func displayedSize(of page: PDFPage) -> CGSize {
        let size = page.bounds(for: .mediaBox).size
        let rotation = ((page.rotation % 360) + 360) % 360
        guard rotation == 90 || rotation == 270 else { return size }
        return CGSize(width: size.height, height: size.width)
    }
}

@MainActor
final class PDFCanvasView: NSView {
    let pdfView: ImagenPDFView
    var singleClick: () -> Void = {}
    var assetURL: URL?

    private var renderingScale: CGFloat = 1
    private lazy var clickRecognizer: NSClickGestureRecognizer = {
        let recognizer = NSClickGestureRecognizer(target: self, action: #selector(primaryClick))
        recognizer.numberOfClicksRequired = 1
        recognizer.delaysPrimaryMouseButtonEvents = false
        recognizer.delegate = self
        return recognizer
    }()

    init(document: PDFDocument, page: PDFPage) {
        pdfView = ImagenPDFView(frame: .zero)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        pdfView.document = document
        pdfView.displayMode = .singlePage
        pdfView.displayBox = .mediaBox
        pdfView.displaysPageBreaks = false
        pdfView.pageBreakMargins = NSEdgeInsets()
        pdfView.pageShadowsEnabled = false
        pdfView.autoScales = false
        pdfView.minScaleFactor = 0.01
        pdfView.maxScaleFactor = 64
        pdfView.backgroundColor = .clear
        pdfView.go(to: page)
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

    func proveFirstFrame() -> Bool {
        guard bounds.width > 0, bounds.height > 0 else { return false }
        pdfView.layoutSubtreeIfNeeded()
        guard let representation = bitmapImageRepForCachingDisplay(in: bounds) else {
            return false
        }
        cacheDisplay(in: bounds, to: representation)
        return representation.pixelsWide > 0 && representation.pixelsHigh > 0
    }

    func invalidate() {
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

final class ImagenPDFView: PDFView {
    override func scrollWheel(with event: NSEvent) {
        guard let outerScrollView else {
            super.scrollWheel(with: event)
            return
        }
        outerScrollView.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        guard let outerScrollView else {
            super.magnify(with: event)
            return
        }
        outerScrollView.magnify(with: event)
    }

    private var outerScrollView: ImageCanvasScrollView? {
        var candidate = superview
        while let view = candidate {
            if let scrollView = view as? ImageCanvasScrollView { return scrollView }
            candidate = view.superview
        }
        return nil
    }
}
