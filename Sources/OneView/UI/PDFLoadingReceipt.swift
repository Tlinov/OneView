@preconcurrency import PDFKit

@MainActor
enum PDFFirstFrameProbe {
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

// Owns the one-shot deadline of PDFKit's first visible display cycle. PDFKit
// only announces a draw; this gate turns that announcement, cancellation, or
