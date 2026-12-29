import AppKit
import Foundation
@preconcurrency import PDFKit

@MainActor
package final class PDFPresentationController: NSObject, ObservableObject {
    typealias FirstFrameReadiness = @MainActor (
        PDFCanvasView,
        PDFLoadingReceipt,
        Duration
    ) async throws -> Void

    @Published package internal(set) var pageIndex: Int {
        didSet { if oldValue != pageIndex { updateOutlineSelection() } }
    }

    @Published package internal(set) var sourceGeometry: ImageSourceGeometry
    @Published package internal(set) var scale: CGFloat = 1
    @Published package internal(set) var canGoBack = false
    @Published package internal(set) var canGoForward = false
    @Published package internal(set) var canCopy = false
    @Published package var showsSearch = false
    @Published package var showsNavigator = false
    // Only the current index and search progress affect the UI while PDFKit
    // streams results. Publishing each appended selection redraws the whole reader.
    var searchResults: [PDFSelection] = []
    weak var searchSelection: PDFSelection?
    @Published var searchResultIndex: Int?
    @Published var isSearching = false
    @Published var searchFocusRequest = 0
    @Published var outline: [PDFOutlineItem] = [] {
        didSet { rebuildOutlineIndex() }
    }

    var outlineRows: [PDFNavigatorOutlineRow] = []
    var sectionStarts: [(page: Int, row: Int)] = []
    var activeOutlineRowID: String?
    @Published var searchQuery = ""
    var preservesCameraDuringSearch = false
    let linkPreview = PDFLinkPreviewController()
    package var windowScaler: ViewerWindowScaler = .inert
    /// The content scale reached by window zoom, independent of page geometry.
    /// Native page changes and sidebar layout must not turn it into detail zoom.
    var windowCoupledScale: CGFloat = 1
    /// The fit chosen by the reader. It survives viewport changes while the
    /// content remains at the window-coupled scale; detail zoom suspends it.
    var fitIntent: PDFFitIntent?
    var isApplyingWindowZoom = false
    var highlightUpdateScheduled = false
    var fullScreenReadingAnchor: FullScreenReadingAnchor?
    var fullScreenResizeRevision: UInt64 = 0
    package let scrollIndicator = DocumentScrollIndicatorModel()
    @Published package internal(set) var thumbnailRevision: UInt64 = 0
    var thumbnails: PDFPageThumbnails?
    var pageRotations: [Int: Int] = [:]

    package var allowsPrinting: Bool {
        ownedDocument?.allowsPrinting == true
    }

    package private(set) var url: URL
    @Published package internal(set) var pageCount: Int
    let canvasView: PDFCanvasView

    var ownedDocument: PDFDocument?
    private var initialPage: PDFPage?
    var sourceFingerprint: String
    var unlockedPassword: String?
    var cachedContentColumn: (fingerprint: String, column: PDFContentColumn)?
    var fileChangeMonitor: PDFFileChangeMonitor?
    var liveReloadTask: Task<Void, Never>?
    var liveReloadRevision: UInt64 = 0
    var lastRejectedReloadFingerprint: String?
    var liveReloadSettleDelay: Duration = .milliseconds(120)
    var sourceRenameIdentity: String?
    let memoryBudget: PresentationMemoryBudget
    let memoryPolicy: PDFPreparationMemoryPolicy
    let readingPositions: PDFReadingPositionStore
    var readingSaveDeadline: ContinuousClock.Instant?
    var readingSaveTask: Task<Void, Never>?
    package internal(set) var isActive = false
    private let firstFrameReadiness: FirstFrameReadiness
    private var nativeUpdateScheduled = false
    private var isPrepared = false
    var isInvalidated = false

    private init(
        source: PDFPreparedSource,
        document: PDFDocument,
        unlockedPassword: String?,
        pageIndex: Int,
        readingPositions: PDFReadingPositionStore,
        liveReloadSettleDelay: Duration,
        firstFrameReadiness: @escaping FirstFrameReadiness
    ) throws {
        guard document.pageCount > 0 else {
            throw PresentationPreparationError.unreadable
        }
        guard !document.isLocked else {
            throw PresentationPreparationError.passwordProtected
        }
        let url = source.url
        let sourceFingerprint = source.sourceFingerprint
        let rememberedPage = readingPositions.position(for: url, fingerprint: sourceFingerprint)?.pageIndex ?? pageIndex
        let pageIndex = min(max(rememberedPage, 0), document.pageCount - 1)
        guard let page = document.page(at: pageIndex) else {
            throw PresentationPreparationError.unreadable
        }

        self.url = url.standardizedFileURL
        self.readingPositions = readingPositions
        ownedDocument = document
        pageCount = document.pageCount
        self.sourceFingerprint = sourceFingerprint
        memoryBudget = source.memoryBudget
        memoryPolicy = source.memoryPolicy
        self.unlockedPassword = unlockedPassword
        self.liveReloadSettleDelay = liveReloadSettleDelay
        sourceRenameIdentity = FileContentFingerprint.renameStableIdentity(for: url)
        self.pageIndex = pageIndex
        initialPage = page
        self.firstFrameReadiness = firstFrameReadiness
        sourceGeometry = .points(Self.displayedSize(of: page))
        canvasView = PDFCanvasView()
        super.init()
        canvasView.frame.size = sourceGeometry.size
        canvasView.assetURL = self.url
        canvasView.pdfView.owner = self
        for name in [
            Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged,
            .PDFViewSelectionChanged,
        ] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(scheduleNativeStateUpdate),
                name: name,
                object: canvasView.pdfView
            )
        }
    }

    static func load(
        _ source: PDFPreparedSource,
        pageIndex: Int,
        password: String? = nil,
        readingPositions: PDFReadingPositionStore = .shared,
        liveReloadSettleDelay: Duration = .milliseconds(120),
        firstFrameReadiness: @escaping FirstFrameReadiness = PDFFirstFrameProbe.wait
    ) async throws -> PDFPresentationController {
        let document = try await PDFVisibleDocumentLoadSlot.open(source, password: password)
        return try PDFPresentationController(
            source: source,
            document: document,
            unlockedPassword: password,
            pageIndex: pageIndex,
            readingPositions: readingPositions,
            liveReloadSettleDelay: liveReloadSettleDelay,
            firstFrameReadiness: firstFrameReadiness
        )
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
        self.initialPage = nil
        observeReadingPosition()
        prepareNavigation()
        syncScrollIndicator(userScrolled: false)
    }

    @discardableResult
    package func selectPage(at index: Int) -> Bool {
        guard !isInvalidated, let document = ownedDocument,
              index >= 0, index < document.pageCount,
              let page = document.page(at: index)
        else { return false }
        if index != pageIndex, let before = captureJumpSnapshot() {
            linkPreview.recordJump(from: before)
        }
        goToPageTop(page)
        return true
    }

    @objc private func scheduleNativeStateUpdate() {
        guard !nativeUpdateScheduled, !isInvalidated else { return }
        nativeUpdateScheduled = true
        // PDFKit also notifies during SwiftUI/AppKit layout. Publish its final
        // state after that transaction, never re-enter the reader's view update.
        DispatchQueue.main.async { [weak self] in
            guard let self, nativeUpdateScheduled else { return }
            nativeStateChanged()
        }
    }

    func nativeStateChanged(userScrolled: Bool = false) {
        nativeUpdateScheduled = false
        let view = canvasView.pdfView
        guard !isInvalidated, let document = ownedDocument, let page = view.currentPage else { return }
        let index = document.index(for: page)
        if pageIndex != index { pageIndex = index }
        let geometry = ImageSourceGeometry.points(Self.displayedSize(of: page))
        if sourceGeometry != geometry { sourceGeometry = geometry }
        if scale != view.scaleFactor { scale = view.scaleFactor }
        let backAvailable = linkPreview.hasBackHistory
        if canGoBack != backAvailable { canGoBack = backAvailable }
        let forwardAvailable = linkPreview.hasForwardHistory
        if canGoForward != forwardAvailable { canGoForward = forwardAvailable }
        let copyAllowed = document.allowsCopying && !(view.currentSelection?.string?.isEmpty ?? true)
        if canCopy != copyAllowed { canCopy = copyAllowed }
        syncScrollIndicator(userScrolled: userScrolled)
    }

    package func move(to url: URL) {
        liveReloadRevision &+= 1
        liveReloadTask?.cancel()
        liveReloadTask = nil
        readingPositions.rename(from: self.url, to: url)
        let sameFile = sourceRenameIdentity != nil &&
            sourceRenameIdentity == FileContentFingerprint.renameStableIdentity(for: url)
        if sameFile {
            sourceFingerprint = FileContentFingerprint.make(for: url)
            if let cachedContentColumn { self.cachedContentColumn = (sourceFingerprint, cachedContentColumn.column) }
        }
        self.url = url.standardizedFileURL
        resetThumbnails()
        canvasView.assetURL = self.url
        fileChangeMonitor?.retarget(to: self.url)
        if !sameFile { scheduleLiveReloadEvaluation() }
    }

    func invalidate() {
        guard !isInvalidated else { return }
        liveReloadRevision &+= 1
        liveReloadTask?.cancel()
        liveReloadTask = nil
        fileChangeMonitor?.invalidate()
        fileChangeMonitor = nil
        unlockedPassword = nil
        cachedContentColumn = nil
        showsNavigator = false
        linkPreview.invalidate()
        saveReadingPosition()
        readingSaveDeadline = nil
        readingSaveTask?.cancel()
        readingSaveTask = nil
        isActive = false
        detachDocument()
        scrollIndicator.invalidate()
        isInvalidated = true
        stopObserving()
        canvasView.invalidate()
        initialPage = nil
        ownedDocument = nil
    }

    func detachDocument() {
        detachSearch()
        outline = []
        pageRotations.removeAll()
        resetThumbnails()
    }

    private func stopObserving() {
        for name in [
            Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged,
            .PDFViewSelectionChanged,
        ] {
            NotificationCenter.default.removeObserver(self, name: name, object: canvasView.pdfView)
        }
        NotificationCenter.default.removeObserver(
            self,
            name: NSView.boundsDidChangeNotification,
            object: canvasView.pdfView.nativeScrollView?.contentView
        )
        NotificationCenter.default.removeObserver(self, name: NSApplication.willTerminateNotification, object: nil)
    }

    static func displayedSize(of page: PDFPage) -> CGSize {
        let size = page.bounds(for: .cropBox).size
        let rotation = ((page.rotation % 360) + 360) % 360
        guard rotation == 90 || rotation == 270 else { return size }
        return CGSize(width: size.height, height: size.width)
    }
}
