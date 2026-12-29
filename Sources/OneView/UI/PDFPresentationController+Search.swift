import AppKit
@preconcurrency import PDFKit

package extension PDFPresentationController {
    internal func observeSearch(in document: PDFDocument) {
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

    internal func detachSearch() {
        if let document = ownedDocument {
            for name in [Notification.Name.PDFDocumentDidFindMatch, .PDFDocumentDidEndFind] {
                NotificationCenter.default.removeObserver(self, name: name, object: document)
            }
        }
        resetSearch()
    }

    func openSearch() {
        searchFocusRequest &+= 1
        guard !showsSearch else { return }
        showsSearch = true
        if !searchQuery.isEmpty, searchResults.isEmpty, !isSearching {
            search(searchQuery)
        }
    }

    /// Closing search ends it: no hidden query keeps highlighting pages or
    /// answering Find Next. The field keeps its text and reruns on reopen.
    func closeSearch() {
        showsSearch = false
        resetSearch()
        restoreKeyboardFocus()
    }

    func search(_ query: String, preservingCamera: Bool = false) {
        guard !isInvalidated, let document = canvasView.pdfView.document else { return }
        resetSearch()
        if searchQuery != query { searchQuery = query }
        guard !query.isEmpty else { return }
        preservesCameraDuringSearch = preservingCamera
        isSearching = true
        document.beginFindString(query, withOptions: .caseInsensitive)
    }

    private func resetSearch() {
        let view = canvasView.pdfView
        if isSearching { isSearching = false }
        if view.document?.isFinding == true { view.document?.cancelFindString() }
        // The user may select other text while the find field stays open.
        if let searchSelection, view.currentSelection === searchSelection { view.clearSelection() }
        searchSelection = nil
        searchResults.removeAll()
        if searchResultIndex != nil { searchResultIndex = nil }
        preservesCameraDuringSearch = false
        view.highlightedSelections = nil
    }

    @objc private func foundSearchMatch(_ notification: Notification) {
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

    @objc private func finishedSearch() {
        guard isSearching else { return }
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
            guard let self, !isInvalidated else { return }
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
        searchSelection = view.currentSelection
        if let before = captureJumpSnapshot() { linkPreview.recordJump(from: before) }
        view.go(to: selection)
        nativeStateChanged()
    }
}
