import AppKit
@preconcurrency import PDFKit

extension PDFPresentationController {
    func activate() {
        isActive = true
        canvasView.pdfView.isInteractive = true
        startObservingFileChanges()
        scheduleThumbnailWarmup()
    }

    func observeReadingPosition() {
        guard let clip = canvasView.pdfView.nativeScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(readingPositionChanged),
            name: NSView.boundsDidChangeNotification,
            object: clip
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(saveReadingPosition),
            name: NSApplication.willTerminateNotification,
            object: nil
        )
    }

    @objc func readingPositionChanged() {
        syncScrollIndicator(userScrolled: isActive)
        if isActive, linkPreview.activePreview?.isPinned == false, !linkPreview.isPointerInsideCard {
            linkPreview.dismiss()
        }
        guard isActive else { return }
        readingSaveDeadline = ContinuousClock.now.advanced(by: .milliseconds(350))
        guard readingSaveTask == nil else { return }
        readingSaveTask = Task { [weak self] in
            while let self, let deadline = readingSaveDeadline {
                if ContinuousClock.now >= deadline { break }
                do {
                    try await Task.sleep(until: deadline, clock: .continuous)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
            }
            guard let self, !Task.isCancelled else { return }
            readingSaveDeadline = nil
            readingSaveTask = nil
            saveReadingPosition()
        }
    }

    func syncScrollIndicator(userScrolled: Bool) {
        guard let metrics = currentScrollMetrics() else {
            scrollIndicator.update(.empty, userScrolled: false)
            return
        }
        scrollIndicator.update(metrics, userScrolled: userScrolled)
    }

    func currentScrollMetrics() -> MinimalScrollMetrics? {
        guard let scroll = canvasView.pdfView.nativeScrollView,
              let documentView = scroll.documentView
        else { return nil }
        let docBounds = documentView.bounds
        let visibleRect = scroll.documentVisibleRect
        let contentHeight = docBounds.height
        let visibleHeight = visibleRect.height
        guard contentHeight > 0, visibleHeight > 0 else { return nil }
        let rawOffset: CGFloat = if documentView.isFlipped {
            visibleRect.minY - docBounds.minY
        } else {
            docBounds.maxY - visibleRect.maxY
        }
        let maxOffset = max(contentHeight - visibleHeight, 0)
        return MinimalScrollMetrics(
            contentOffsetY: min(max(rawOffset, 0), maxOffset),
            contentHeight: contentHeight,
            visibleHeight: visibleHeight
        )
    }

    package func scrollToVerticalOffset(_ offsetFromTop: CGFloat) {
        canvasView.pdfView.stopSmoothScroll()
        guard let scroll = canvasView.pdfView.nativeScrollView,
              let documentView = scroll.documentView
        else { return }
        let clip = scroll.contentView
        let docBounds = documentView.bounds
        var targetDocRect = scroll.documentVisibleRect
        let maxOffset = max(docBounds.height - targetDocRect.height, 0)
        let clampedOffset = min(max(offsetFromTop, 0), maxOffset)
        if documentView.isFlipped {
            targetDocRect.origin.y = docBounds.minY + clampedOffset
        } else {
            targetDocRect.origin.y = docBounds.maxY - targetDocRect.height - clampedOffset
        }
        let proposedInClip = clip.convert(targetDocRect, from: documentView)
        clip.setBoundsOrigin(clip.constrainBoundsRect(proposedInClip).origin)
        clip.needsDisplay = true
        scroll.reflectScrolledClipView(clip)
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        nativeStateChanged()
        syncScrollIndicator(userScrolled: true)
    }

    @objc package func saveReadingPosition() {
        guard isActive, let position = readingPosition() else { return }
        readingPositions.remember(position, for: url, fingerprint: sourceFingerprint)
    }

    func readingPosition() -> PDFReadingPosition? {
        let view = canvasView.pdfView
        let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        guard let page = view.currentPage, let document = view.document else { return nil }
        let bounds = page.bounds(for: .cropBox)
        let point = view.convert(center, to: page)
        return PDFReadingPosition(
            pageIndex: document.index(for: page),
            normalizedX: min(max((point.x - bounds.minX) / max(bounds.width, 1), 0), 1),
            normalizedY: min(max((point.y - bounds.minY) / max(bounds.height, 1), 0), 1),
            scale: view.scaleFactor
        )
    }

    func restoreReadingPosition() {
        guard let position = readingPositions.position(for: url, fingerprint: sourceFingerprint),
              let page = canvasView.pdfView.document?.page(at: position.pageIndex)
        else { return }
        let view = canvasView.pdfView
        view.scaleFactor = position.scale
        view.layoutDocumentView()
        let bounds = page.bounds(for: .cropBox)
        let point = CGPoint(
            x: bounds.minX + bounds.width * position.normalizedX,
            y: bounds.minY + bounds.height * position.normalizedY
        )
        view.go(to: PDFDestination(page: page, at: point))
        positionDocument(point: point, on: page, at: CGPoint(x: view.bounds.midX, y: view.bounds.midY))
        nativeStateChanged()
    }
}
