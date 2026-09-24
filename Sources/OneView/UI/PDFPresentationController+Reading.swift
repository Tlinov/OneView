import AppKit
@preconcurrency import PDFKit

extension PDFPresentationController {
    func activate() {
        isActive = true
        canvasView.pdfView.isInteractive = true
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
        guard isActive else { return }
        readingSaveTask?.cancel()
        readingSaveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.saveReadingPosition()
        }
    }

    @objc package func saveReadingPosition() {
        guard isActive, let position = readingPosition() else { return }
        readingPositions.remember(position, for: url, fingerprint: sourceFingerprint)
    }

    func readingPosition() -> PDFReadingPosition? {
        let view = canvasView.pdfView
        let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        guard let page = view.page(for: center, nearest: true), let document = view.document else { return nil }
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
