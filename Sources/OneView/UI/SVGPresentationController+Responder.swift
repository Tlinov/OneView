import AppKit
import UniformTypeIdentifiers

package extension SVGPresentationController {
    @discardableResult
    func copyContent(to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        let wroteURL = pasteboard.writeObjects([fileURL as NSURL])
        let svgType = NSPasteboard.PasteboardType(UTType.svg.identifier)
        let wroteSVG = pasteboard.setData(source.sourceData, forType: svgType)
        if let sourceText = String(data: source.sourceData, encoding: .utf8) {
            pasteboard.setString(sourceText, forType: .string)
        }
        return wroteURL || wroteSVG
    }

    func ownsFocusedResponder(in window: NSWindow) -> Bool {
        guard canvasView.window === window,
              let responder = window.firstResponder as? NSView
        else { return false }
        return responder === canvasView || responder.isDescendant(of: canvasView)
    }
}
