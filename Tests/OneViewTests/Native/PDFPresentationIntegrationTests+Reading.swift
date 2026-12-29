import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import PDFKit
import Testing

extension PDFPresentationIntegrationTests {
    @MainActor
    @Test func historyStopsAtBothEndsAndNewNavigationDropsForwardHistory() async throws {
        let url = try makeOutlinedDocument(firstPageHeight: 770, secondPageHeight: 770, thirdPageHeight: 770)
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = try await loadPDFPresentation(url, pageIndex: 0)
        defer { reader.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(reader))
        try await reader.prepare()
        let row = try #require(reader.outlineRows.first)
        #expect(reader.activeOutlineRowID == nil)
        reader.jumpToPageRecordingHistory(at: 1)
        #expect(reader.activeOutlineRowID == row.id)
        #expect(reader.sectionTitle(forPageIndex: 2) == row.title)
        reader.selectPage(at: 2)
        reader.goBack()
        #expect(reader.pageIndex == 1)
        for _ in 0 ..< 5 {
            reader.canvasView.pdfView.goBack(nil)
        }
        #expect(reader.pageIndex == 0)
        #expect(!reader.canGoBack)
        #expect(reader.canGoForward)
        for _ in 0 ..< 5 {
            reader.canvasView.pdfView.goForward(nil)
        }
        #expect(reader.pageIndex == 2)
        #expect(!reader.canGoForward)
        reader.goBack()
        reader.selectPage(at: 0)
        #expect(!reader.canGoForward)
        reader.goForward()
        reader.canvasView.displayIfNeeded()
        await Task.yield()
        #expect(reader.pageIndex == 0)
        reader.invalidate()
        #expect(reader.outlineRows.isEmpty)
        #expect(reader.activeOutlineRowID == nil)
    }

    @MainActor
    @Test func navigatorRejectsNonPositiveNumbersWithoutOverflow() {
        #expect(PDFNavigatorPopover.pageIndex(for: Int.min, pageCount: 12) == nil)
        #expect(PDFNavigatorPopover.pageIndex(for: 0, pageCount: 12) == nil)
        #expect(PDFNavigatorPopover.pageIndex(for: 1, pageCount: 12) == 0)
        #expect(PDFNavigatorPopover.pageIndex(for: Int.max, pageCount: 12) == 11)
    }

    @MainActor
    @Test func searchPageEntryAndOutlineUseTheLiveUnlockedDocument() async throws {
        let url = try makeOutlinedDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()
        #expect(presentation.outline.count == 1)
        let destination = try #require(presentation.outline.first?.destination)
        presentation.go(to: destination)
        #expect(presentation.pageIndex == 1)
        #expect(presentation.canGoBack)
        presentation.goBack()
        #expect(presentation.pageIndex == 0)
        #expect(presentation.selectPage(at: 1))
        presentation.search("Selectable")
        presentation.search("Second")
        try await waitForPDFPreparation { !presentation.isSearching }
        #expect(presentation.searchResults.count == 1)
        #expect(presentation.searchResults.first?.string == "Second")
        #expect(presentation.pageIndex == 1)
        presentation.closeSearch()
        #expect(presentation.pageIndex == 1)
        presentation.search("no such text")
        try await waitForPDFPreparation { !presentation.isSearching }
        #expect(presentation.searchResults.isEmpty)

        #expect(presentation.cachedThumbnail(at: 0) == nil)
        let firstThumb = await presentation.asyncThumbnail(at: 0, maxPixelSize: 220)
        #expect(firstThumb != nil)
        #expect(presentation.cachedThumbnail(at: 0) === firstThumb)
    }

    @MainActor
    @Test func closingFindOnlyClearsTheSelectionMadeByFind() async throws {
        let url = try makeOutlinedDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()
        let view = presentation.canvasView.pdfView
        presentation.openSearch()
        presentation.search("Selectable")
        try await waitForPDFPreparation { !presentation.isSearching }
        #expect(view.currentSelection?.string == "Selectable")
        presentation.closeSearch()
        #expect(view.currentSelection?.string?.isEmpty != false)

        presentation.openSearch()
        try await waitForPDFPreparation { !presentation.isSearching }
        #expect(view.currentSelection?.string == "Selectable")
        let page = try #require(presentation.document.page(at: 0))
        let manual = try #require(page.selection(for: NSRange(location: 0, length: 4)))
        view.setCurrentSelection(manual, animate: false)
        presentation.closeSearch()
        #expect(view.currentSelection?.string == "Sele")
        #expect(presentation.searchResults.isEmpty)
        #expect(view.highlightedSelections?.isEmpty != false)
    }

    @MainActor
    @Test func passwordRetriesAreEphemeralAndCancellationDoesNotPublishACandidate() async throws {
        let url = try makeLockedDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let prompt = PDFPasswordPrompt()
        let factory = PresentationCandidateFactory()
        var options = PresentationCandidateOptions()
        var retries: [Bool] = []
        options.requestPDFPassword = { retry in
            retries.append(retry)
            return try await prompt.request(for: url, retry: retry)
        }
        let opening = Task { try await factory.makeCandidate(for: ImageAsset(url: url), options: options) }
        try await waitForPDFPreparation { prompt.fileName != nil }
        prompt.submit("incorrect")
        try await waitForPDFPreparation { prompt.isRetry && prompt.fileName != nil }
        prompt.submit("secret")
        let candidate = try await opening.value
        guard case let .pdf(presentation) = candidate.presentation else { Issue.record("Not a native PDF"); return }
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await candidate.prepare()
        _ = try await candidate.commit()
        #expect(!presentation.document.isLocked)
        #expect(!presentation.document.allowsCopying)
        #expect(!presentation.allowsPrinting)
        presentation.search("OneView")
        try await waitForPDFPreparation { !presentation.isSearching }
        #expect(presentation.searchResults.count == 1)
        let view = presentation.canvasView.pdfView
        let selection = try #require(presentation.searchResults.first)
        view.setCurrentSelection(selection, animate: false)
        #expect(view.currentSelection?.string?.isEmpty == false)
        presentation.nativeStateChanged()
        #expect(!presentation.canCopy)
        #expect(await presentation.asyncThumbnail(at: 0) != nil)
        #expect(presentation.cachedThumbnail(at: 0) != nil)
        #expect(retries == [false, true])
        #expect(prompt.fileName == nil)
        let cancelled = Task { try await factory.makeCandidate(for: ImageAsset(url: url), options: options) }
        try await waitForPDFPreparation { prompt.fileName != nil }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
        try await waitForPDFPreparation { prompt.fileName == nil }
    }

    @MainActor
    @Test(.requiresDesktop)
    func protectedCopyLeavesTheClipboardUntouched() async throws {
        let url = try makeLockedDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        var options = PresentationCandidateOptions()
        options.requestPDFPassword = { _ in "secret" }
        let candidate = try await PresentationCandidateFactory().makeCandidate(
            for: ImageAsset(url: url), options: options
        )
        guard case let .pdf(presentation) = candidate.presentation else { Issue.record("Not a native PDF"); return }
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await candidate.prepare()
        _ = try await candidate.commit()
        try #require(!presentation.document.allowsCopying)
        presentation.search("OneView")
        try await waitForPDFPreparation { !presentation.isSearching }
        try await verifyProtectedCopy(in: presentation)
    }

    @MainActor
    private func verifyProtectedCopy(in presentation: PDFPresentationController) async throws {
        let view = presentation.canvasView.pdfView
        let renderWindow = try #require(view.window)
        let host = try #require(renderWindow.contentView)
        let originalFrame = host.frame
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: host.bounds.size),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        renderWindow.contentView = nil
        window.contentView = host
        defer {
            window.makeFirstResponder(nil)
            window.contentView = nil
            renderWindow.contentView = host
            host.frame = originalFrame
            window.orderOut(nil)
            window.close()
        }
        let selection = try #require(presentation.searchResults.first)
        try await NativeTestApplication.withInputFocus(in: window) {
            #expect(view.window === window)
            #expect(window.makeFirstResponder(view))
            #expect(NSApp.keyWindow === window)
            view.setCurrentSelection(selection, animate: false)
            #expect(view.currentSelection?.string?.isEmpty == false)

            let viewer = ViewerModel()
            viewer.publishState(.presented(ImageAsset(url: presentation.url), .pdf(presentation)))
            let menu = OneViewMenuController(viewer: viewer, controls: ViewerControls())
            let clipboard = NSPasteboard.general
            let changeCount = clipboard.changeCount
            let types = clipboard.types
            view.copy(nil)
            #expect(clipboard.changeCount == changeCount)
            #expect(clipboard.types == types)
            menu.copyContent(nil)
            #expect(clipboard.changeCount == changeCount)
            #expect(clipboard.types == types)
        }
    }

    @MainActor
    @Test func positionSurvivesStoreAndControllerRestartButNotContentReplacement() async throws {
        let suite = "oneview-pdf-position-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let store = PDFReadingPositionStore(defaults: defaults)
        let source = try await PDFPreparedSource.load(url)
        let first = try await PDFPresentationController.load(source, pageIndex: 0, readingPositions: store)
        PDFPresentationTestWindow.shared.host.mount(.pdf(first))
        try await first.prepare()
        first.activate()
        first.setScale(2)
        first.selectPage(at: 1)
        first.scrollViewport(forward: true)
        let saved = try #require(first.readingPosition())
        first.invalidate()
        let restartedStore = PDFReadingPositionStore(defaults: defaults)
        let restored = try await PDFPresentationController.load(source, pageIndex: 0, readingPositions: restartedStore)
        PDFPresentationTestWindow.shared.host.mount(.pdf(restored))
        try await restored.prepare()
        let current = try #require(restored.readingPosition())
        #expect(current.pageIndex == saved.pageIndex)
        #expect(current.scale == saved.scale)
        #expect(abs(current.normalizedX - saved.normalizedX) < 0.002)
        #expect(abs(current.normalizedY - saved.normalizedY) < 0.002)
        restored.invalidate()
        try Data("changed contents".utf8).write(to: url, options: .atomic)
        #expect(restartedStore.position(for: url, fingerprint: FileContentFingerprint.make(for: url)) == nil)
    }

    @MainActor
    @Test func cropAndZoomHaveVisibleLandmarksRatherThanOnlyMatchingProperties() async throws {
        let url = try makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try #require(PDFDocument(url: url))
        try #require(document.page(at: 0)).setBounds(CGRect(x: 50, y: 30, width: 300, height: 180), for: .cropBox)
        try #require(document.dataRepresentation()).write(to: url, options: .atomic)
        let presentation = try await loadPDFPresentation(url, pageIndex: 0)
        defer { presentation.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(presentation))
        try await presentation.prepare()
        let view = presentation.canvasView.pdfView
        let page = try #require(presentation.document.page(at: 0))
        var colors = PDFRenderedSurfaceProbe.LandmarkCounts()
        do {
            // A native tile may exist before PDFKit has painted its contents.
            // Accept the current CropBox's actual ink, not a blank IOSurface.
            try await waitForPDFPreparation {
                guard let image = PDFRenderedSurfaceProbe.snapshot(view, page: page),
                      let counts = await PDFRenderedSurfaceProbe.landmarkCounts(in: image)
                else { return false }
                colors = counts
                return colors.magenta > 20 && colors.cyan > 20
            }
        } catch {
            let geometry = PDFRenderedSurfaceProbe.geometryDescription(view, page: page, point: CGPoint(x: 188, y: 98))
            Issue.record("""
            CropBox paint did not arrive: magenta=\(colors.magenta), cyan=\(colors.cyan), green=\(colors.green)
            \(geometry)
            """)
            throw error
        }
        #expect(colors.magenta > 20)
        #expect(colors.cyan > 20)
        #expect(colors.green == 0)
    }

    func makeOutlinedDocument(
        firstPageHeight: Int = 240, secondPageHeight: Int = 500, thirdPageHeight: Int? = nil
    ) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-outline-\(UUID().uuidString).pdf")
        let first = "BT /F1 28 Tf 40 \(firstPageHeight - 100) Td (Selectable OneView) Tj ET"
        let second = "BT /F1 28 Tf 40 \(secondPageHeight - 100) Td (Second page) Tj ET"
        let children = thirdPageHeight == nil ? "3 0 R 4 0 R" : "3 0 R 4 0 R 10 0 R"
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R /Outlines 7 0 R >>",
            "<< /Type /Pages /Count \(thirdPageHeight == nil ? 2 : 3) /Kids [\(children)] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 \(firstPageHeight)]"
                + " /Resources << /Font << /F1 8 0 R >> >> /Contents 5 0 R >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 \(secondPageHeight)]"
                + " /Resources << /Font << /F1 8 0 R >> >> /Contents 6 0 R >>",
            "<< /Length \(first.utf8.count) >>\nstream\n\(first)\nendstream",
            "<< /Length \(second.utf8.count) >>\nstream\n\(second)\nendstream",
            "<< /Type /Outlines /First 9 0 R /Last 9 0 R /Count 1 >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /Title (Second chapter) /Parent 7 0 R /Dest [4 0 R /XYZ 0 \(secondPageHeight) null] >>",
        ]
        if let thirdPageHeight {
            let third = "BT /F1 28 Tf 40 \(thirdPageHeight - 100) Td (Final page) Tj ET"
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 \(thirdPageHeight)]"
                + " /Resources << /Font << /F1 8 0 R >> >> /Contents 11 0 R >>")
            objects.append("<< /Length \(third.utf8.count) >>\nstream\n\(third)\nendstream")
        }
        var output = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(output.utf8.count)
            output += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = output.utf8.count
        output += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets {
            output += String(format: "%010d 00000 n \n", offset)
        }
        output += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        try Data(output.utf8).write(to: url)
        return url
    }
}
