import AppKit
import CoreGraphics
@preconcurrency import WebKit

@MainActor
enum EmbeddingTextPreviewRenderer {
    private static let renderGate = EmbeddingSnapshotGate(limit: 2)

    static func render(
        source: String,
        format: TextDocumentFormat,
        fileURL: URL,
        maximumPixelDimension: Int
    ) async throws -> CGImage {
        try await renderGate.acquire()
        defer { renderGate.release() }
        try Task.checkCancellation()
        return try await renderFormattedText(
            source,
            format: format,
            fileURL: fileURL,
            maximumPixelDimension: maximumPixelDimension
        )
    }

    private static func renderFormattedText(
        _ source: String,
        format: TextDocumentFormat,
        fileURL: URL,
        maximumPixelDimension: Int
    ) async throws -> CGImage {
        let document = EditableTextDocument(
            url: fileURL,
            format: format,
            source: source,
            writer: { _, _ in }
        )
        let presentation = TextPresentationController()
        let size = previewSize(maximumPixelDimension)
        presentation.canvasView.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = presentation.canvasView
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFrontRegardless()
        defer {
            presentation.invalidate()
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }

        try await presentation.prepareReplacement(document, allowsEditing: false)
        try Task.checkCancellation()
        try await presentation.commitPreparedReplacement(document)

        let configuration = WKSnapshotConfiguration()
        configuration.rect = presentation.surface.renderingView.bounds
        configuration.afterScreenUpdates = true
        let image = try await WebKitFrameProbe().snapshot(
            of: presentation.surface.renderingView,
            configuration: configuration,
            timeout: .seconds(2)
        )
        return try rasterize(image)
    }

    private static func previewSize(_ maximumPixelDimension: Int) -> CGSize {
        let width = CGFloat(maximumPixelDimension)
        return CGSize(width: width, height: max(48, width * 0.75))
    }

    private static func rasterize(_ image: NSImage) throws -> CGImage {
        let width = max(Int(ceil(image.size.width)), 1)
        let height = max(Int(ceil(image.size.height)), 1)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { throw PresentationPreparationError.renderingFailed }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        guard let rendered = bitmap.cgImage else {
            throw PresentationPreparationError.renderingFailed
        }
        return rendered
    }
}

@MainActor
final class EmbeddingSnapshotGate {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    private var available: Int
    private var waiters: [Waiter] = []

    init(limit: Int) {
        available = max(limit, 1)
    }

    func acquire() async throws {
        try Task.checkCancellation()
        if available > 0 {
            available -= 1
            return
        }
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append(Waiter(id: waiterID, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancel(waiterID)
            }
        }
        do {
            try Task.checkCancellation()
        } catch {
            // `release()` may have granted this waiter just before its task was
            // cancelled. Return that already-consumed slot before the caller
            // gets a chance to install its own lease defer.
            release()
            throw error
        }
    }

    func release() {
        if waiters.isEmpty {
            available += 1
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    private func cancel(_ waiterID: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == waiterID }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}
