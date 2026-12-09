import AppKit
import Darwin
import Foundation
@preconcurrency import PDFKit

extension PDFPresentationController {
    private struct PreparedReloadPayload {
        let metadata: PDFWarmMetadata
        let contentColumn: PDFContentColumn
    }

    private struct LiveReloadCameraSnapshot {
        let pageIndex: Int
        let anchorNormalizedX: CGFloat
        let anchorNormalizedY: CGFloat
        let viewportPoint: CGPoint
        let fitIntent: PDFFitIntent?
        let wasAtWindowCoupledScale: Bool
        let scaleFactor: CGFloat
        let windowCoupledScale: CGFloat
        let showsSearch: Bool
        let searchQuery: String
    }

    func startObservingFileChanges() {
        guard !isInvalidated, fileChangeMonitor == nil else { return }
        fileChangeMonitor = PDFFileChangeMonitor(
            url: url,
            settleDelay: liveReloadSettleDelay
        ) { [weak self] in
            self?.scheduleLiveReloadEvaluation()
        }
    }

    func scheduleLiveReloadEvaluation() {
        guard isActive, !isInvalidated else { return }
        liveReloadRevision &+= 1
        let revision = liveReloadRevision
        liveReloadTask?.cancel()

        liveReloadTask = Task { @MainActor [weak self] in
            await self?.runLiveReloadAttempts(revision: revision)
        }
    }

    private func runLiveReloadAttempts(revision: UInt64) async {
        let targetURL = url
        let knownFingerprint = sourceFingerprint
        let rejectedFingerprint = lastRejectedReloadFingerprint
        let password = unlockedPassword
        let preferredPage = pageIndex

        for attempt in 0 ..< 3 {
            if attempt > 0 {
                try? await Task.sleep(for: .milliseconds(160), clock: .continuous)
            }
            guard !Task.isCancelled, !isInvalidated, liveReloadRevision == revision else { return }
            let outcome = await Self.prepareReloadOffMainThread(
                url: targetURL,
                knownFingerprint: knownFingerprint,
                rejectedFingerprint: rejectedFingerprint,
                password: password,
                preferredPageIndex: preferredPage
            )
            guard !Task.isCancelled, !isInvalidated, liveReloadRevision == revision else { return }
            if consumeReloadOutcome(outcome, password: password) { return }
        }
    }

    private func consumeReloadOutcome(_ outcome: OffThreadReloadOutcome, password: String?) -> Bool {
        switch outcome {
        case .unchanged:
            return true
        case .incompleteWrite:
            return false
        case let .corrupted(badFingerprint):
            lastRejectedReloadFingerprint = badFingerprint
            return true
        case let .ready(payload):
            guard applyPreparedReload(payload, password: password) else { return false }
            lastRejectedReloadFingerprint = nil
            return true
        }
    }

    private enum OffThreadReloadOutcome {
        case unchanged
        case incompleteWrite
        case corrupted(String)
        case ready(PreparedReloadPayload)
    }

    private nonisolated static func prepareReloadOffMainThread(
        url: URL,
        knownFingerprint: String,
        rejectedFingerprint: String?,
        password: String?,
        preferredPageIndex: Int
    ) async -> OffThreadReloadOutcome {
        let candidateFingerprint = FileContentFingerprint.make(for: url)
        if candidateFingerprint == knownFingerprint || candidateFingerprint == rejectedFingerprint {
            return .unchanged
        }
        if candidateFingerprint.hasPrefix("missing|") {
            return .incompleteWrite
        }
        guard hasCompletePDFTrailer(at: url) else {
            return .incompleteWrite
        }
        do {
            let metadata = try await PDFWarmMetadata.load(
                url,
                password: password,
                priority: .utility,
                memoryBudget: .shared
            )
            guard metadata.sourceFingerprint == FileContentFingerprint.make(for: url) else {
                return .incompleteWrite
            }
            let column = await Task.detached(priority: .utility) {
                PDFContentColumnDetector.detect(
                    url: url,
                    password: password,
                    preferredPageIndex: preferredPageIndex
                )
            }.value
            guard metadata.sourceFingerprint == FileContentFingerprint.make(for: url) else {
                return .incompleteWrite
            }
            return .ready(PreparedReloadPayload(metadata: metadata, contentColumn: column))
        } catch PresentationPreparationError.sourceChangedDuringPreparation {
            return .incompleteWrite
        } catch is CancellationError {
            return .unchanged
        } catch {
            let current = FileContentFingerprint.make(for: url)
            return current == candidateFingerprint ? .corrupted(candidateFingerprint) : .incompleteWrite
        }
    }

    private nonisolated static func hasCompletePDFTrailer(at url: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let descriptor = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { Darwin.close(descriptor) }

        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0,
              (info.st_mode & UInt16(S_IFMT)) == UInt16(S_IFREG),
              info.st_size >= 32
        else { return false }

        let tailLength = Int(min(info.st_size, 1024))
        let offset = info.st_size - off_t(tailLength)
        var buffer = [UInt8](repeating: 0, count: tailLength)
        let bytesRead = buffer.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return Darwin.pread(descriptor, base, tailLength, offset)
        }
        guard bytesRead > 0 else { return false }
        let slice = Data(buffer.prefix(bytesRead))
        return slice.range(of: Data("%%EOF".utf8)) != nil
    }

    @discardableResult
    private func applyPreparedReload(_ payload: PreparedReloadPayload, password: String?) -> Bool {
        guard !isInvalidated else { return false }
        let preparedSource: PDFPreparedSource
        do {
            preparedSource = try PDFPreparedSource(
                url: url,
                metadata: payload.metadata,
                memoryBudget: .shared
            )
        } catch {
            return false
        }

        let slot = PDFVisibleDocumentLoadSlot()
        let nextDocument: PDFDocument
        do {
            try slot.load(preparedSource, password: password)
            nextDocument = try slot.take()
        } catch {
            slot.discard()
            return false
        }

        let snapshot = captureLiveReloadCamera()
        let clampedIndex = min(max(snapshot.pageIndex, 0), nextDocument.pageCount - 1)
        guard let targetPage = nextDocument.page(at: clampedIndex) else { return false }

        retireDocumentAttachmentsBeforeSwap()
        ownedDocument = nextDocument
        pageCount = nextDocument.pageCount
        sourceFingerprint = preparedSource.sourceFingerprint
        cachedContentColumn = (preparedSource.sourceFingerprint, payload.contentColumn)
        pageIndex = clampedIndex
        sourceGeometry = .points(Self.displayedSize(of: targetPage))

        canvasView.replaceDocument(nextDocument, page: targetPage)
        restoreCameraAfterLiveReload(snapshot, on: targetPage)

        prepareNavigation()
        if snapshot.showsSearch, !snapshot.searchQuery.isEmpty {
            search(snapshot.searchQuery, preservingCamera: true)
        }
        nativeStateChanged()
        saveReadingPosition()
        scheduleThumbnailWarmup()
        return true
    }

    private func captureLiveReloadCamera() -> LiveReloadCameraSnapshot {
        let view = canvasView.pdfView
        let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        if let anchor = captureAnchor(at: nil), let doc = ownedDocument {
            let index = doc.index(for: anchor.page)
            let bounds = anchor.page.bounds(for: .cropBox)
            let normX = min(max((anchor.point.x - bounds.minX) / max(bounds.width, 1), 0), 1)
            let normY = min(max((anchor.point.y - bounds.minY) / max(bounds.height, 1), 0), 1)
            return LiveReloadCameraSnapshot(
                pageIndex: index >= 0 ? index : pageIndex,
                anchorNormalizedX: normX,
                anchorNormalizedY: normY,
                viewportPoint: anchor.viewportPoint,
                fitIntent: fitIntent,
                wasAtWindowCoupledScale: isAtWindowCoupledScale,
                scaleFactor: view.scaleFactor,
                windowCoupledScale: windowCoupledScale,
                showsSearch: showsSearch,
                searchQuery: searchQuery
            )
        }
        let fallback = readingPosition()
        return LiveReloadCameraSnapshot(
            pageIndex: fallback?.pageIndex ?? pageIndex,
            anchorNormalizedX: CGFloat(fallback?.normalizedX ?? 0.5),
            anchorNormalizedY: CGFloat(fallback?.normalizedY ?? 1),
            viewportPoint: center,
            fitIntent: fitIntent,
            wasAtWindowCoupledScale: isAtWindowCoupledScale,
            scaleFactor: view.scaleFactor,
            windowCoupledScale: windowCoupledScale,
            showsSearch: showsSearch,
            searchQuery: searchQuery
        )
    }

    private func restoreCameraAfterLiveReload(_ snapshot: LiveReloadCameraSnapshot, on targetPage: PDFPage) {
        let view = canvasView.pdfView
        if snapshot.wasAtWindowCoupledScale, let intent = snapshot.fitIntent {
            _ = applyFit(intent)
        } else {
            fitIntent = snapshot.fitIntent
            windowCoupledScale = snapshot.windowCoupledScale
            view.scaleFactor = min(max(snapshot.scaleFactor, view.minScaleFactor), view.maxScaleFactor)
            view.layoutDocumentView()
            view.layoutSubtreeIfNeeded()
        }

        let bounds = targetPage.bounds(for: .cropBox)
        let targetPoint = CGPoint(
            x: bounds.minX + bounds.width * snapshot.anchorNormalizedX,
            y: bounds.minY + bounds.height * snapshot.anchorNormalizedY
        )
        view.go(to: PDFDestination(page: targetPage, at: targetPoint))
        let desiredX = (snapshot.wasAtWindowCoupledScale && snapshot.fitIntent == .textColumn)
            ? view.bounds.midX
            : snapshot.viewportPoint.x
        let desiredPoint: CGPoint
        if snapshot.wasAtWindowCoupledScale, snapshot.fitIntent == .textColumn {
            let column = resolvedContentColumn()
            let columnCenterX = bounds.minX + bounds.width * column.normalizedMidX
            desiredPoint = CGPoint(x: desiredX, y: snapshot.viewportPoint.y)
            positionDocument(
                point: CGPoint(x: columnCenterX, y: targetPoint.y),
                on: targetPage,
                at: desiredPoint
            )
        } else {
            positionDocument(point: targetPoint, on: targetPage, at: snapshot.viewportPoint)
        }
    }

    private func retireDocumentAttachmentsBeforeSwap() {
        if let oldDocument = ownedDocument {
            oldDocument.cancelFindString()
            for name in [Notification.Name.PDFDocumentDidFindMatch, .PDFDocumentDidEndFind] {
                NotificationCenter.default.removeObserver(self, name: name, object: oldDocument)
            }
        }
        searchResults = []
        searchResultIndex = nil
        isSearching = false
        canvasView.pdfView.highlightedSelections = nil
        outline = []
        linkPreview.dismiss()
        thumbnailWarmTask?.cancel()
        thumbnailWarmTask = nil
        for task in thumbnailTasks.values {
            task.cancel()
        }
        thumbnailTasks.removeAll()
        thumbnailCache.removeAllObjects()
    }
}
