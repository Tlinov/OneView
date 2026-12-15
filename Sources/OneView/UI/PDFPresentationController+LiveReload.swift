import AppKit
import Foundation
@preconcurrency import PDFKit

extension PDFPresentationController {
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
        let request = PDFReloadRequest(
            url: url,
            knownFingerprint: sourceFingerprint,
            rejectedFingerprint: lastRejectedReloadFingerprint,
            password: unlockedPassword,
            columnSamplePage: (fitIntent == .textColumn || cachedContentColumn != nil) ? pageIndex : nil,
            memoryBudget: memoryBudget,
            memoryPolicy: memoryPolicy
        )
        for attempt in 0 ..< 3 {
            if attempt > 0 {
                try? await Task.sleep(for: .milliseconds(160), clock: .continuous)
            }
            guard ownsReload(revision) else { return }
            let outcome = await request.prepare()
            guard ownsReload(revision) else { return }
            switch outcome {
            case .unchanged: return
            case .incompleteWrite: continue
            case let .corrupted(fingerprint):
                lastRejectedReloadFingerprint = fingerprint
                return
            case let .ready(source):
                if await openReplacement(source, revision: revision) { return }
            }
        }
    }

    private func openReplacement(_ source: PDFPreparedSource, revision: UInt64) async -> Bool {
        guard let next = try? await PDFVisibleDocumentLoadSlot.open(source, password: unlockedPassword),
              ownsReload(revision), applyPreparedReload(source, document: next)
        else { return false }
        lastRejectedReloadFingerprint = nil
        return true
    }

    private func ownsReload(_ revision: UInt64) -> Bool {
        !Task.isCancelled && isActive && !isInvalidated && liveReloadRevision == revision
    }

    private func applyPreparedReload(_ source: PDFPreparedSource, document nextDocument: PDFDocument) -> Bool {
        let snapshot = captureLiveReloadCamera()
        let clampedIndex = min(max(snapshot.pageIndex, 0), nextDocument.pageCount - 1)
        guard let targetPage = nextDocument.page(at: clampedIndex) else { return false }

        retireDocumentAttachmentsBeforeSwap()
        ownedDocument = nextDocument
        pageCount = nextDocument.pageCount
        sourceFingerprint = source.sourceFingerprint
        sourceRenameIdentity = FileContentFingerprint.renameStableIdentity(for: source.url)
        cachedContentColumn = source.contentColumn.map { (source.sourceFingerprint, $0) }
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
        linkPreview.resetForDocumentReload()
        thumbnailWarmTask?.cancel()
        thumbnailWarmTask = nil
        for task in thumbnailTasks.values {
            task.cancel()
        }
        thumbnailTasks.removeAll()
        thumbnailCache.removeAllObjects()
    }
}
