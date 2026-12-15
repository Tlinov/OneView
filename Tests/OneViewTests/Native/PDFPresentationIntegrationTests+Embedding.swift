import AppKit
@testable import OneView
import PDFKit
import Testing

extension PDFPresentationIntegrationTests {
    @MainActor
    @Test func embeddingUsesTheSameReaderUnlockCancellationAndNativeScrollOwner() async throws {
        let first = try makeDocument()
        let locked = try makeLockedDocument()
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: locked)
        }
        let controller = OneViewContentController(fileURL: first, mode: .read)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 620, height: 420),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        controller.view.frame = CGRect(x: 0, y: 0, width: 620, height: 420)
        window.contentViewController = controller
        NativeTestApplication.present(window)
        defer { controller.suspend(); window.orderOut(nil) }
        try await waitForPDFPreparation { controller.state == .ready(first) }
        let firstView = try #require(nativePDF(in: controller.view))
        #expect(firstView.enclosingScrollView == nil)
        #expect(firstView.nativeScrollView != nil)
        #expect(firstView.displayMode == .singlePageContinuous)
        #expect(firstView.convert(firstView.bounds, to: controller.view) == controller.view.bounds)
        controller.setFileURL(locked)
        try await waitForPDFPreparation { controller.pdfPasswordPrompt.fileName != nil }
        #expect(nativePDF(in: controller.view) === firstView)
        #expect(controller.fileURL == first)
        controller.pdfPasswordPrompt.submit("wrong")
        try await waitForPDFPreparation { controller.pdfPasswordPrompt.isRetry }
        controller.pdfPasswordPrompt.cancel()
        try await waitForPDFPreparation { controller.state == .ready(first) }
        #expect(nativePDF(in: controller.view) === firstView)
        controller.setFileURL(locked)
        try await waitForPDFPreparation { controller.pdfPasswordPrompt.fileName != nil }
        controller.pdfPasswordPrompt.submit("secret")
        try await waitForPDFPreparation { controller.state == .ready(locked) }
        let unlocked = try #require(nativePDF(in: controller.view))
        #expect(unlocked !== firstView)
        #expect(unlocked.document?.isLocked == false)
        #expect(firstView.document == nil)
        let owner = try #require(unlocked.owner)
        try await verifyMountedSearchInput(owner, in: window)
        #expect(await owner.asyncThumbnail(at: 0) != nil)
        controller.setFileURL(nil)
        try await waitForPDFPreparation { controller.state == .empty }
        #expect(unlocked.document == nil)
        #expect(nativePDF(in: controller.view) == nil)
        #expect((window.firstResponder as? NSTextView)?.isFieldEditor != true)
    }

    @MainActor
    private func verifyMountedSearchInput(_ owner: PDFPresentationController, in window: NSWindow) async throws {
        NativeTestApplication.order(window, asKey: true)
        owner.openSearch()
        try await waitForPDFPreparation {
            (window.firstResponder as? NSTextView)?.isFieldEditor == true
        }
        let searchEditor = try #require(window.firstResponder as? NSTextView)
        #expect(searchEditor.isEditable)
        searchEditor.insertText("OneView", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await waitForPDFPreparation { owner.searchResults.count == 1 && !owner.isSearching }
        #expect(owner.searchQuery == "OneView")
        #expect(owner.searchResults.count == 1)
        owner.closeSearch()
        #expect(window.firstResponder === owner.canvasView.pdfView)
        owner.openSearch()
        try await waitForPDFPreparation {
            (window.firstResponder as? NSTextView)?.isFieldEditor == true
        }
        #expect(owner.searchQuery == "OneView")
    }

    @MainActor
    @Test func passiveLockedPreviewNeverPromptsAndColdUnlockCanBeCancelled() async throws {
        let locked = try makeLockedDocument()
        defer { try? FileManager.default.removeItem(at: locked) }
        let preview = OneViewContentController(fileURL: locked, mode: .preview)
        _ = preview.view
        try await waitForPDFPreparation {
            if case .failed = preview.state { return true }
            return false
        }
        #expect(preview.pdfPasswordPrompt.fileName == nil)
        #expect(nativePDF(in: preview.view) == nil)
        preview.suspend()
        let reader = OneViewContentController(fileURL: locked, mode: .read)
        _ = reader.view
        try await waitForPDFPreparation { reader.pdfPasswordPrompt.fileName != nil }
        reader.pdfPasswordPrompt.cancel()
        try await waitForPDFPreparation { reader.state == .empty }
        #expect(reader.fileURL == nil)
        #expect(nativePDF(in: reader.view) == nil)
        reader.suspend()
    }

    @MainActor
    private func nativePDF(in root: NSView) -> OneViewPDFView? {
        if let pdf = root as? OneViewPDFView { return pdf }
        return root.subviews.lazy.compactMap { nativePDF(in: $0) }.first
    }
}
