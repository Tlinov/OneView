import AppKit
@preconcurrency import PDFKit

struct PDFOutlineItem: Identifiable {
    let id: String
    let title: String
    let destination: PDFDestination?
    let children: [PDFOutlineItem]?

    static func items(in outline: PDFOutline, path: String = "") -> [Self] {
        (0 ..< outline.numberOfChildren).compactMap { index in
            guard let child = outline.child(at: index) else { return nil }
            let id = "\(path)/\(index)"
            let children = items(in: child, path: id)
            return Self(
                id: id,
                title: child.label ?? OneViewL10n.string("pdf.section"),
                destination: child.destination ?? (child.action as? PDFActionGoTo)?.destination,
                children: children.isEmpty ? nil : children
            )
        }
    }
}

package extension PDFPresentationController {
    internal func prepareNavigation() {
        let document = document
        if let root = document.outlineRoot { outline = PDFOutlineItem.items(in: root) }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(foundSearchMatch(_:)),
            name: .PDFDocumentDidFindMatch,
            object: document
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(finishedSearch),
            name: .PDFDocumentDidEndFind,
            object: document
        )
    }

    func openSearch() {
        showsSearch = true
        searchFocusRequest &+= 1
        if !searchQuery.isEmpty, searchResults.isEmpty, !isSearching {
            search(searchQuery)
        }
    }

    /// Closing search ends it: no hidden query keeps highlighting pages or
    /// answering Find Next. The field keeps its text and reruns on reopen.
    func closeSearch() {
        showsSearch = false
        clearSearch(keepingQuery: true)
        canvasView.pdfView.window?.makeFirstResponder(canvasView.pdfView)
    }

    func search(_ query: String, preservingCamera: Bool = false) {
        guard let document = canvasView.pdfView.document else { return }
        clearSearch(keepingQuery: false)
        searchQuery = query
        preservesCameraDuringSearch = preservingCamera
        isSearching = !query.isEmpty
        guard !query.isEmpty else {
            preservesCameraDuringSearch = false
            return
        }
        document.beginFindString(query, withOptions: .caseInsensitive)
    }

    private func clearSearch(keepingQuery: Bool) {
        let view = canvasView.pdfView
        view.document?.cancelFindString()
        // Only a selection that search itself made belongs to search.
        if searchResultIndex != nil, view.currentSelection != nil { view.clearSelection() }
        if !keepingQuery { searchQuery = "" }
        searchResults = []
        searchResultIndex = nil
        isSearching = false
        preservesCameraDuringSearch = false
        view.highlightedSelections = nil
    }

    @objc internal func foundSearchMatch(_ notification: Notification) {
        guard isSearching, let selection = notification.userInfo?[PDFDocumentFoundSelectionKey] as? PDFSelection,
              selection.string?.range(of: searchQuery, options: .caseInsensitive) != nil
        else { return }
        searchResults.append(selection)
        if searchResultIndex == nil {
            if preservesCameraDuringSearch {
                searchResultIndex = 0
            } else {
                showSearchResult(at: 0)
            }
        }
        scheduleSearchHighlights()
    }

    @objc internal func finishedSearch() {
        if canvasView.pdfView.document?.isFinding == false {
            isSearching = false
            preservesCameraDuringSearch = false
        }
        scheduleSearchHighlights()
    }

    /// Every match stays visible while the current one is selected. Matches
    /// arrive one notification at a time, so highlights publish once per turn.
    private func scheduleSearchHighlights() {
        guard !highlightUpdateScheduled else { return }
        highlightUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            highlightUpdateScheduled = false
            canvasView.pdfView.highlightedSelections = searchResults.isEmpty ? nil : searchResults
        }
    }

    func nextSearchResult(forward: Bool = true) {
        guard !searchResults.isEmpty else { return }
        let index = searchResultIndex ?? (forward ? -1 : 0)
        showSearchResult(at: (index + (forward ? 1 : -1) + searchResults.count) % searchResults.count)
    }

    private func showSearchResult(at index: Int) {
        guard searchResults.indices.contains(index) else { return }
        searchResultIndex = index
        let selection = searchResults[index]
        let view = canvasView.pdfView
        view.setCurrentSelection(selection, animate: false)
        view.go(to: selection)
        nativeStateChanged()
    }

    internal func go(to destination: PDFDestination) {
        if let before = captureJumpSnapshot() {
            linkPreview.recordJump(from: before)
        }
        canvasView.pdfView.go(to: destination)
        nativeStateChanged()
    }

    func openNavigator() {
        showsNavigator = true
    }

    func toggleNavigator() {
        if showsNavigator {
            closeNavigator()
        } else {
            showsNavigator = true
        }
    }

    func closeNavigator() {
        guard showsNavigator else { return }
        showsNavigator = false
        restoreKeyboardFocus()
    }

    func jumpToPageRecordingHistory(at index: Int) {
        guard index >= 0, index < pageCount else { return }
        if index != pageIndex, let before = captureJumpSnapshot() {
            linkPreview.recordJump(from: before)
        }
        _ = selectPage(at: index)
    }

    internal func flattenedOutlineRows() -> [PDFNavigatorOutlineRow] {
        guard let document = ownedDocument else { return [] }
        var rows: [PDFNavigatorOutlineRow] = []
        func appendItems(_ items: [PDFOutlineItem], depth: Int) {
            for item in items {
                let pageIdx = item.destination?.page.map { document.index(for: $0) }
                let resolvedIndex = (pageIdx != nil && pageIdx! >= 0) ? pageIdx : nil
                rows.append(PDFNavigatorOutlineRow(
                    id: item.id,
                    title: item.title,
                    depth: depth,
                    pageIndex: resolvedIndex,
                    destination: item.destination
                ))
                if let children = item.children {
                    appendItems(children, depth: depth + 1)
                }
            }
        }
        appendItems(outline, depth: 0)
        return rows
    }

    internal func activeOutlineRowID(in rows: [PDFNavigatorOutlineRow]) -> String? {
        var activeID: String?
        var bestPage = -1
        for row in rows {
            guard let rowPage = row.pageIndex, rowPage <= pageIndex else { continue }
            if rowPage >= bestPage {
                bestPage = rowPage
                activeID = row.id
            }
        }
        return activeID
    }

    internal func sectionTitle(forPageIndex targetIndex: Int) -> String? {
        let rows = flattenedOutlineRows()
        var activeTitle: String?
        var bestPage = -1
        for row in rows {
            guard let rowPage = row.pageIndex, rowPage <= targetIndex else { continue }
            if rowPage >= bestPage {
                bestPage = rowPage
                activeTitle = row.title
            }
        }
        return activeTitle
    }

    internal func navigateFromOutlineRow(_ row: PDFNavigatorOutlineRow) {
        if let destination = row.destination {
            go(to: destination)
        } else if let targetIndex = row.pageIndex {
            jumpToPageRecordingHistory(at: targetIndex)
        }
        closeNavigator()
    }

    internal func navigateToPreviewItem(_ item: PDFLinkPreviewItem) {
        guard let document = ownedDocument,
              let targetPage = document.page(at: item.targetPageIndex)
        else { return }
        if let before = captureJumpSnapshot() {
            linkPreview.recordJump(from: before)
        }
        linkPreview.dismiss()
        let view = canvasView.pdfView
        view.stopSmoothScroll()
        view.go(to: PDFDestination(page: targetPage, at: item.destinationPagePoint))
        let upperReadingY = view.isFlipped ? (view.bounds.height * 0.24) : (view.bounds.height * 0.76)
        positionDocument(
            point: item.destinationPagePoint,
            on: targetPage,
            at: CGPoint(x: view.bounds.midX, y: upperReadingY)
        )
        nativeStateChanged()
    }

    @discardableResult
    internal func evaluateLinkPreview(at viewPoint: CGPoint, pinned: Bool) -> Bool {
        guard let document = ownedDocument else { return false }
        let view = canvasView.pdfView
        guard let resolved = PDFLinkPreviewController.resolveInternalLink(
            at: viewPoint,
            in: view,
            document: document
        ) else {
            if !pinned {
                linkPreview.scheduleUnpinnedDismiss()
            }
            return false
        }
        return linkPreview.presentPreview(
            for: resolved,
            in: view,
            column: resolvedContentColumn(),
            sectionTitle: sectionTitle(forPageIndex: resolved.targetPageIndex),
            pinned: pinned
        )
    }

    internal func commitRecordedJump(_ snapshot: PDFJumpSnapshot) {
        linkPreview.recordJump(from: snapshot)
        nativeStateChanged()
    }

    func cachedThumbnail(at index: Int) -> NSImage? {
        thumbnailCache.object(forKey: NSNumber(value: index))
    }

    func thumbnail(at index: Int) -> NSImage? {
        let key = NSNumber(value: index)
        if let cached = thumbnailCache.object(forKey: key) {
            return cached
        }
        guard let image = canvasView.pdfView.document?.page(at: index)?
            .thumbnail(of: CGSize(width: 224, height: 296), for: .cropBox)
        else { return nil }
        thumbnailCache.setObject(image, forKey: key)
        return image
    }

    /// Renders page thumbnails off the main thread via the passive PDFKit
    /// executor so opening or scrolling the page rail never drops animation frames.
    func asyncThumbnail(at index: Int, maxPixelSize: Int = 296) async -> NSImage? {
        guard index >= 0, index < pageCount else { return nil }
        if let cached = cachedThumbnail(at: index) {
            return cached
        }
        if let existing = thumbnailTasks[index] {
            return await existing.value
        }
        let targetURL = url
        let request = PassivePreviewRequest(
            url: targetURL,
            itemIndex: index,
            maxPixelSize: max(maxPixelSize, 1),
            priority: .userInitiated
        )
        let task = Task<NSImage?, Never> { [weak self] in
            let rendered = try? await PDFPreviewRenderer().render(request)
            guard let self, !Task.isCancelled else { return nil }
            if let cgImage = rendered?.image {
                let image = NSImage(cgImage: cgImage, size: .zero)
                thumbnailCache.setObject(image, forKey: NSNumber(value: index))
                return image
            }
            // Password-protected PDFs unlocked only in memory fall back to the
            // live document after yielding so the animation frame stays smooth.
            await Task.yield()
            guard !Task.isCancelled else { return nil }
            return thumbnail(at: index)
        }
        thumbnailTasks[index] = task
        let image = await task.value
        if thumbnailTasks[index] == task {
            thumbnailTasks[index] = nil
        }
        return image
    }

    internal func scheduleThumbnailWarmup() {
        guard pageCount > 1, thumbnailWarmTask == nil else { return }
        let centerIndex = pageIndex
        let indices = Self.warmupPageIndices(around: centerIndex, pageCount: pageCount, limit: 8)
        thumbnailWarmTask = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            for index in indices {
                guard let self, !Task.isCancelled else { return }
                _ = await asyncThumbnail(at: index)
            }
        }
    }

    private static func warmupPageIndices(around center: Int, pageCount: Int, limit: Int) -> [Int] {
        guard pageCount > 0, limit > 0 else { return [] }
        let clampedCenter = min(max(center, 0), pageCount - 1)
        var result = [clampedCenter]
        var distance = 1
        while result.count < min(pageCount, limit) {
            let next = clampedCenter + distance
            if next < pageCount { result.append(next) }
            if result.count < min(pageCount, limit) {
                let previous = clampedCenter - distance
                if previous >= 0 { result.append(previous) }
            }
            distance += 1
        }
        return result
    }

    func restoreKeyboardFocus() {
        let view = canvasView.pdfView
        guard let window = view.window, window.firstResponder !== view else { return }
        window.makeFirstResponder(view)
    }
}
