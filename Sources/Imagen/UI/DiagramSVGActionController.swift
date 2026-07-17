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
        let copy = NSMenuItem(title: "Копировать SVG", action: #selector(copySelectedSVG), keyEquivalent: "")
        copy.target = self
        menu.addItem(copy)

        let export = NSMenuItem(title: "Экспортировать SVG…", action: #selector(exportSelectedSVG), keyEquivalent: "")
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
        Task { try? await copySVG(from: selectedWebView, blockIndex: blockIndex) }
    }

    @objc private func exportSelectedSVG() {
        guard let selectedWebView else { return }
        let blockIndex = selectedBlockIndex
        Task {
            guard let svg = try? await screenSVG(from: selectedWebView, blockIndex: blockIndex) else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.svg]
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = "diagram-\(blockIndex + 1).svg"
            let completion: (NSApplication.ModalResponse) -> Void = { response in
                guard response == .OK, let url = panel.url else { return }
                try? Data(svg.utf8).write(to: url, options: .atomic)
            }
            if let window = selectedWebView.window {
                panel.beginSheetModal(for: window, completionHandler: completion)
            } else {
                completion(panel.runModal())
            }
        }
    }

    private func screenSVG(from webView: WKWebView, blockIndex: Int) async throws -> String {
        let value = try await webView.callAsyncJavaScript(
            "return window.ImagenDocumentBridge?.svgForBlock(blockIndex) ?? null",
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

private enum DiagramSVGActionError: Error {
    case unavailable
}
