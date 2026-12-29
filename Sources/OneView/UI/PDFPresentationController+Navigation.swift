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
        observeSearch(in: document)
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
        selectPage(at: index)
    }

    internal func rebuildOutlineIndex() {
        outlineRows = []
        sectionStarts = []
        activeOutlineRowID = nil
        guard let document = ownedDocument else { return }
        var starts: [Int: Int] = [:]
        func appendItems(_ items: [PDFOutlineItem], depth: Int) {
            for item in items {
                let index = item.destination?.page.flatMap { page -> Int? in
                    let index = document.index(for: page)
                    guard (0 ..< document.pageCount).contains(index) else { return nil }
                    // The last nested heading on this page is the active one.
                    starts[index] = outlineRows.count
                    return index
                }
                outlineRows.append(PDFNavigatorOutlineRow(
                    id: item.id,
                    title: item.title,
                    depth: depth,
                    pageIndex: index,
                    destination: item.destination
                ))
                if let children = item.children { appendItems(children, depth: depth + 1) }
            }
        }
        appendItems(outline, depth: 0)
        sectionStarts = starts.map { (page: $0.key, row: $0.value) }.sorted { $0.page < $1.page }
        updateOutlineSelection()
    }

    internal func updateOutlineSelection() {
        activeOutlineRowID = section(at: pageIndex)?.id
    }

    private func section(at index: Int) -> PDFNavigatorOutlineRow? {
        var lower = 0
        var upper = sectionStarts.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if sectionStarts[middle].page <= index {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        guard lower > 0 else { return nil }
        return outlineRows[sectionStarts[lower - 1].row]
    }

    internal func sectionTitle(forPageIndex targetIndex: Int) -> String? {
        section(at: targetIndex)?.title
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

    func restoreKeyboardFocus() {
        let view = canvasView.pdfView
        guard let window = view.window, window.firstResponder !== view else { return }
        window.makeFirstResponder(view)
    }
}
