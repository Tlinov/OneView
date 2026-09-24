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

extension PDFPresentationController {
    func prepareNavigation() {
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

    package func openSearch() {
        showsSearch = true
        searchFocusRequest &+= 1
    }

    package func closeSearch() {
        showsSearch = false
        canvasView.pdfView.window?.makeFirstResponder(canvasView.pdfView)
    }

    package func search(_ query: String) {
        guard let document = canvasView.pdfView.document else { return }
        document.cancelFindString()
        searchQuery = query
        searchResults = []
        searchResultIndex = nil
        canvasView.pdfView.highlightedSelections = nil
        isSearching = !query.isEmpty
        guard !query.isEmpty else { return }
        document.beginFindString(query, withOptions: .caseInsensitive)
    }

    @objc func foundSearchMatch(_ notification: Notification) {
        guard isSearching, let selection = notification.userInfo?[PDFDocumentFoundSelectionKey] as? PDFSelection,
              selection.string?.range(of: searchQuery, options: .caseInsensitive) != nil
        else { return }
        searchResults.append(selection)
        if searchResultIndex == nil { showSearchResult(at: 0) }
    }

    @objc func finishedSearch() {
        if canvasView.pdfView.document?.isFinding == false { isSearching = false }
    }

    package func nextSearchResult(forward: Bool = true) {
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

    func go(to destination: PDFDestination) {
        canvasView.pdfView.go(to: destination)
        nativeStateChanged()
    }

    func thumbnail(at index: Int) -> NSImage? {
        canvasView.pdfView.document?.page(at: index)?.thumbnail(of: CGSize(width: 116, height: 150), for: .cropBox)
    }

    @discardableResult
    package func enterPageNumber(_ input: String) -> Bool {
        guard let number = Int(input.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1 ... pageCount).contains(number)
        else { return false }
        return selectPage(at: number - 1)
    }
}
