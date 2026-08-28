import AppKit
import OneView

extension OneViewMenuController {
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
        guard let webView = Self.textDocumentWebView(containing: responder) else {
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
        viewer.open(url)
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
        guard let webView = Self.textDocumentWebView(containing: responder) else {
            NSApp.sendAction(fallback, to: responder, from: sender)
            return
        }
        command(webView) { handled in
            if !handled {
                NSApp.sendAction(fallback, to: responder, from: sender)
            }
        }
    }

    static func textDocumentWebView(containing responder: NSResponder?) -> TextDocumentWebView? {
        guard let view = responder as? NSView else { return nil }
        return sequence(first: view, next: \.superview)
            .compactMap { $0 as? TextDocumentWebView }
            .first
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
