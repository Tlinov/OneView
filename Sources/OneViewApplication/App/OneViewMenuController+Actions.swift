import AppKit
import OneView

extension OneViewMenuController {
    func validateDocumentCommand(_ action: Selector?) -> Bool? {
        switch action {
        case #selector(printPDF): pdfPresentation?.allowsPrinting == true
        case #selector(fitWidth),
             #selector(fitTextColumn),
             #selector(goToPDFPageOrSection): pdfPresentation != nil
        case #selector(rotateLeft), #selector(rotateRight): canRotatePresentation
        case #selector(findNext),
             #selector(findPrevious): pdfPresentation != nil || viewer.currentTextPresentation != nil
        case #selector(pdfBack): !viewer.readingHistory.back.isEmpty || pdfPresentation?.canGoBack == true
        case #selector(pdfForward): !viewer.readingHistory.forward.isEmpty || pdfPresentation?.canGoForward == true
        case #selector(revealInFinder): viewer.visibleFileContext != nil
        case #selector(renameFile), #selector(moveFileToTrash): viewer.visibleFileContext?.allowsMutation == true
        default: nil
        }
    }

    var canRotatePresentation: Bool {
        guard !activeInputOwnsKeys else { return false }
        return switch viewer.committedPresentation {
        case .raster?, .pdf?, .svg?, .video?, .systemPreview?:
            true
        case .text?, nil:
            false
        }
    }

    var pdfPresentation: PDFPresentationController? {
        if case let .pdf(pdf) = viewer.committedPresentation { return pdf }
        return nil
    }

    func validateReadingCommand(_ item: NSMenuItem) -> Bool? {
        let text = viewer.currentTextPresentation
        switch item.action {
        case #selector(copyDisplayedText): return text != nil
        case #selector(toggleTextSource):
            item.state = text?.viewMode == .source ? .on : .off
            return viewer.canToggleTextViewMode
        default: return nil
        }
    }

    @objc func fitWidth() {
        pdfPresentation?.fitWidth()
    }

    @objc func fitTextColumn() {
        pdfPresentation?.fitTextColumn()
    }

    @objc func goToPDFPageOrSection() {
        pdfPresentation?.toggleNavigator()
    }

    @objc func printPDF() {
        pdfPresentation?.printDocument()
    }

    @objc func pdfBack() {
        if viewer.readingHistory.back.isEmpty {
            pdfPresentation?.goBack()
        } else {
            viewer.moveInReadingHistory(backwards: true)
        }
    }

    @objc func pdfForward() {
        if viewer.readingHistory.forward.isEmpty {
            pdfPresentation?.goForward()
        } else {
            viewer.moveInReadingHistory(backwards: false)
        }
    }

    @objc func copyDisplayedText() {
        guard let text = viewer.currentTextPresentation else { return }
        Task { await text.copyDisplayedSelection() }
    }

    @objc func toggleTextSource() {
        viewer.toggleTextViewMode()
    }

    @objc func findNext() {
        if let pdfPresentation {
            pdfPresentation.nextSearchResult()
        } else {
            viewer.currentTextPresentation?.findNext()
        }
    }

    @objc func findPrevious() {
        if let pdfPresentation {
            pdfPresentation.nextSearchResult(forward: false)
        } else {
            viewer.currentTextPresentation?.findNext(forward: false)
        }
    }

    @objc func findInDocument(_ sender: Any?) {
        if let pdfPresentation { pdfPresentation.openSearch(); return }
        if let text = viewer.currentTextPresentation { text.openFind(); return }
        _ = sendApplicationAction(#selector(NSResponder.performTextFinderAction(_:)), nil, sender)
    }

    @objc func showAbout() {
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc func showSettings() {
        presentSettings()
    }

    @objc func showHelp() {
        presentHelp()
    }

    @objc func checkForUpdates() {
        updates.checkForUpdates()
    }

    @objc func open() {
        viewer.presentOpenPanel()
    }

    @objc func save() {
        viewer.saveTextDocument()
    }

    @objc func copyContent(_ sender: Any?) {
        if let presentation = focusedSVGPresentation(in: applicationKeyWindow()) {
            presentation.copyContent(to: copyPasteboard())
            return
        }
        _ = sendApplicationAction(
            #selector(NSText.copy(_:)),
            nil,
            sender
        )
    }

    func focusedSVGPresentation(in keyWindow: NSWindow?) -> SVGPresentationController? {
        guard case let .svg(presentation)? = viewer.committedPresentation,
              let keyWindow,
              presentation.ownsFocusedResponder(in: keyWindow)
        else { return nil }
        return presentation
    }

    @objc func selectAll(_ sender: Any?) {
        let responder = NSApp.keyWindow?.firstResponder
        guard let webView = ViewerInputFocus.editor(containing: responder) else {
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: responder, from: sender)
            return
        }
        webView.selectAllDocumentSource { handled in
            if !handled {
                NSApp.sendAction(#selector(NSText.selectAll(_:)), to: responder, from: sender)
            }
        }
    }

    @objc func undoTextEdit(_ sender: Any?) {
        performTextDocumentCommand(
            sender: sender,
            fallback: Selector(("undo:")),
            command: { webView, completion in
                webView.undoDocumentEdit(completion: completion)
            }
        )
    }

    @objc func redoTextEdit(_ sender: Any?) {
        performTextDocumentCommand(
            sender: sender,
            fallback: Selector(("redo:")),
            command: { webView, completion in
                webView.redoDocumentEdit(completion: completion)
            }
        )
    }

    @objc func closeWindow() {
        NSApp.keyWindow?.performClose(nil)
    }

    @objc func revealInFinder() {
        guard let asset = viewer.visibleFileContext?.asset else { return }
        MediaFileActionController.shared.reveal(asset)
    }

    @objc func renameFile() {
        guard let asset = viewer.visibleFileContext?.asset else { return }
        MediaFileActionController.shared.requestRename(asset, viewer: viewer)
    }

    @objc func moveFileToTrash() {
        guard let asset = viewer.visibleFileContext?.asset else { return }
        MediaFileActionController.shared.moveToTrash(asset, viewer: viewer)
    }

    @objc func openRecentDocument(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        viewer.openFromUserInterface([url])
    }

    @objc func previous() {
        viewer.showPrevious()
    }

    @objc func next() {
        viewer.showNext()
    }

    @objc func previousFrame() {
        viewer.showPreviousFrame()
    }

    @objc func nextFrame() {
        viewer.showNextFrame()
    }

    @objc func togglePlayback() {
        viewer.togglePlayback()
    }

    @objc func fit() {
        controls.perform(.fit)
    }

    @objc func actualSize() {
        controls.perform(.actualSize)
    }

    @objc func zoomIn() {
        controls.perform(.zoomIn)
    }

    @objc func zoomOut() {
        controls.perform(.zoomOut)
    }

    @objc func rotateLeft() {
        controls.perform(.rotateLeft)
    }

    @objc func rotateRight() {
        controls.perform(.rotateRight)
    }

    @objc func toggleChrome() {
        viewer.toggleChrome()
    }

    @objc func toggleFullScreen() {
        NSApp.keyWindow?.toggleFullScreen(nil)
    }

    @objc func minimize() {
        NSApp.keyWindow?.performMiniaturize(nil)
    }

    @objc func zoomWindow() {
        NSApp.keyWindow?.performZoom(nil)
    }

    func performTextDocumentCommand(
        sender: Any?,
        fallback: Selector,
        command: (TextDocumentWebView, @escaping @MainActor (Bool) -> Void) -> Void
    ) {
        let responder = NSApp.keyWindow?.firstResponder
        guard let webView = ViewerInputFocus.editor(containing: responder) else {
            NSApp.sendAction(fallback, to: responder, from: sender)
            return
        }
        command(webView) { handled in
            if !handled {
                NSApp.sendAction(fallback, to: responder, from: sender)
            }
        }
    }

    private static func responder(_ responder: NSResponder?, belongsTo ancestor: NSView) -> Bool {
        guard let view = responder as? NSView else { return false }
        return view === ancestor || view.isDescendant(of: ancestor)
    }
}

extension OneViewMenuController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let recentMenu = recentMenuItem?.submenu, menu === recentMenu else { return }
        menu.removeAllItems()
        let urls = recentDocuments.urls
        for url in urls {
            let entry = NSMenuItem(
                title: url.lastPathComponent,
                action: #selector(openRecentDocument(_:)),
                keyEquivalent: ""
            )
            entry.target = self
            entry.representedObject = url
            menu.addItem(entry)
        }
        recentMenuItem?.isEnabled = !urls.isEmpty
    }
}
