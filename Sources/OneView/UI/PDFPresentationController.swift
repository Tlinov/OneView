import AppKit
import Foundation
@preconcurrency import PDFKit

@MainActor
package final class PDFPresentationController: ObservableObject {
    typealias FirstFrameReadiness = @MainActor (
        PDFCanvasView,
        PDFLoadingReceipt,
        Duration
    ) async throws -> Void

    @Published package private(set) var pageIndex: Int
    @Published package private(set) var sourceGeometry: ImageSourceGeometry

    package private(set) var url: URL
    package let pageCount: Int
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
    package func selectPage(at index: Int) -> Bool {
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

    package func move(to url: URL) {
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
