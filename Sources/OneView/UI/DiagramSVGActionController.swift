import AppKit
import UniformTypeIdentifiers
import WebKit

@MainActor
final class DiagramSVGActionController: NSObject {
    private weak var selectedWebView: WKWebView?
    private var selectedBlockIndex = 0

    func presentMenu(
        from message: [String: Any],
        expectedDocumentID: String,
        in webView: WKWebView?
    ) {
        guard let webView,
              message["documentID"] as? String == expectedDocumentID,
              let blockIndex = message["blockIndex"] as? Int,
              let locationX = message["x"] as? NSNumber,
              let locationY = message["y"] as? NSNumber
        else { return }
        presentMenu(
            in: webView,
            blockIndex: blockIndex,
            location: NSPoint(x: locationX.doubleValue, y: locationY.doubleValue)
        )
    }

    func presentMenu(in webView: WKWebView, blockIndex: Int, location: NSPoint) {
        selectedWebView = webView
        selectedBlockIndex = blockIndex

        let menu = NSMenu()
        let copy = NSMenuItem(
            title: OneViewL10n.string("svg.copy"),
            action: #selector(copySelectedSVG),
            keyEquivalent: ""
        )
        copy.target = self
        menu.addItem(copy)

        let export = NSMenuItem(
            title: OneViewL10n.string("svg.export"),
            action: #selector(exportSelectedSVG),
            keyEquivalent: ""
        )
        export.target = self
        menu.addItem(export)
        menu.popUp(positioning: nil, at: location, in: webView)
    }

    @discardableResult
    func copySVG(
        from webView: WKWebView,
        blockIndex: Int,
        to pasteboard: NSPasteboard = .general
    ) async throws -> String {
        let svg = try await screenSVG(from: webView, blockIndex: blockIndex)
        pasteboard.clearContents()
        pasteboard.setString(svg, forType: .string)
        pasteboard.setData(Data(svg.utf8), forType: NSPasteboard.PasteboardType(UTType.svg.identifier))
        return svg
    }

    @discardableResult
    func exportSVG(from webView: WKWebView, blockIndex: Int, to url: URL) async throws -> String {
        let svg = try await screenSVG(from: webView, blockIndex: blockIndex)
        try Data(svg.utf8).write(to: url, options: .atomic)
        return svg
    }

    @objc private func copySelectedSVG() {
        guard let selectedWebView else { return }
        let blockIndex = selectedBlockIndex
        Task {
            do {
                try await copySVG(from: selectedWebView, blockIndex: blockIndex)
            } catch {
                presentError(
                    title: OneViewL10n.string("svg.copy.failed"),
                    error: error,
                    window: selectedWebView.window
                )
            }
        }
    }

    @objc private func exportSelectedSVG() {
        guard let selectedWebView else { return }
        let blockIndex = selectedBlockIndex
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.svg]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "diagram-\(blockIndex + 1).svg"
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self, weak selectedWebView] response in
            guard response == .OK, let url = panel.url, let self, let selectedWebView else { return }
            Task {
                do {
                    try await exportSVG(from: selectedWebView, blockIndex: blockIndex, to: url)
                } catch {
                    presentError(
                        title: OneViewL10n.string("svg.export.failed"),
                        error: error,
                        window: selectedWebView.window
                    )
                }
            }
        }
        if let window = selectedWebView.window {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(panel.runModal())
        }
    }

    private func presentError(title: String, error: Error, window: NSWindow?) {
        let alert = NSAlert(error: error)
        alert.messageText = title
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    private func screenSVG(from webView: WKWebView, blockIndex: Int) async throws -> String {
        let value = try await webView.callAsyncJavaScript(
            "return window.OneViewDocumentBridge?.svgForBlock(blockIndex) ?? null",
            arguments: ["blockIndex": blockIndex],
            in: nil,
            contentWorld: .page
        )
        guard let svg = value as? String, svg.hasPrefix("<svg") else {
            throw DiagramSVGActionError.unavailable
        }
        return svg
    }
}

private enum DiagramSVGActionError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        OneViewL10n.string("svg.unavailable")
    }
}
