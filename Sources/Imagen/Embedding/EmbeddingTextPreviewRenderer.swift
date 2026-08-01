import AppKit
import CoreGraphics
import SwiftUI
import WebKit

@MainActor
enum EmbeddingTextPreviewRenderer {
    private static let renderGate = EmbeddingSnapshotGate(limit: 2)

    static func render(
        source: String,
        format: TextDocumentFormat,
        fileURL: URL,
        maximumPixelDimension: Int
    ) async throws -> CGImage {
        await renderGate.acquire()
        do {
            let image = switch format {
            case .plainText:
                try renderPlainText(source, maximumPixelDimension: maximumPixelDimension)
            case .markdown, .mermaid:
                try await renderFormattedText(
                    source,
                    format: format,
                    fileURL: fileURL,
                    maximumPixelDimension: maximumPixelDimension
                )
            }
            await renderGate.release()
            return image
        } catch {
            await renderGate.release()
            throw error
        }
    }

    private static func renderPlainText(
        _ source: String,
        maximumPixelDimension: Int
    ) throws -> CGImage {
        let size = previewSize(maximumPixelDimension)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width),
            pixelsHigh: Int(size.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { throw ImagenPreviewError.renderingFailed }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.textBackgroundColor.setFill()
        NSRect(origin: .zero, size: size).fill()
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        let attributed = NSAttributedString(
            string: source,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: style,
            ]
        )
        attributed.draw(
            with: NSRect(x: 36, y: 32, width: size.width - 72, height: size.height - 64),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        )
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        guard let image = bitmap.cgImage else { throw ImagenPreviewError.renderingFailed }
        return image
    }

    private static func renderFormattedText(
        _ source: String,
        format: TextDocumentFormat,
        fileURL: URL,
        maximumPixelDimension: Int
    ) async throws -> CGImage {
        let document = EditableTextDocument(url: fileURL, format: format, source: source)
        let controller = NSHostingController(
            rootView: TextDocumentCanvas(document: document, allowsEditing: false)
        )
        let size = previewSize(maximumPixelDimension)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        let webView = try await waitForWebView(in: controller.view)
        try await waitForDocumentCommit(in: webView)
        let snapshot = try await snapshot(webView)
        return try rasterize(snapshot)
    }

    private static func previewSize(_ maximumPixelDimension: Int) -> CGSize {
        let width = CGFloat(maximumPixelDimension)
        return CGSize(width: width, height: max(48, width * 0.75))
    }

    private static func findWebView(in view: NSView) -> WKWebView? {
        if let webView = view as? WKWebView { return webView }
        for subview in view.subviews {
            if let webView = findWebView(in: subview) { return webView }
        }
        return nil
    }

    private static func waitForWebView(in view: NSView) async throws -> WKWebView {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
            view.layoutSubtreeIfNeeded()
            if let webView = findWebView(in: view) { return webView }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw EmbeddingTextPreviewError("SwiftUI did not mount WKWebView")
    }

    private static func waitForDocumentCommit(in webView: WKWebView) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(4))
        while clock.now < deadline {
            let committed = try? await evaluateCommitState(in: webView)
            if committed == true { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw EmbeddingTextPreviewError("Markdown renderer did not commit")
    }

    private static func evaluateCommitState(in webView: WKWebView) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(
                "window.ImagenDocumentBridge?.inspect?.().commitCount > 0"
            ) { value, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: value as? Bool ?? false)
                }
            }
        }
    }

    private static func snapshot(_ webView: WKWebView) async throws -> NSImage {
        try await withCheckedThrowingContinuation { continuation in
            webView.takeSnapshot(with: nil) { image, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: EmbeddingTextPreviewError("WKWebView returned no snapshot"))
                }
            }
        }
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
        else { throw EmbeddingTextPreviewError("could not allocate snapshot raster") }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        guard let rendered = bitmap.cgImage else {
            throw EmbeddingTextPreviewError("snapshot raster has no CGImage")
        }
        return rendered
    }
}

private struct EmbeddingTextPreviewError: LocalizedError {
    let errorDescription: String?

    init(_ description: String) {
        errorDescription = description
    }
}

private actor EmbeddingSnapshotGate {
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        available = max(limit, 1)
    }

    func acquire() async {
        if available > 0 {
            available -= 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if waiters.isEmpty {
            available += 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}
