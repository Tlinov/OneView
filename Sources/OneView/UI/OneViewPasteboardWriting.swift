import AppKit

package protocol OneViewPasteboardWriting: AnyObject {
    @discardableResult
    func clearContents() -> Int

    @discardableResult
    func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool

    @discardableResult
    func setData(_ data: Data?, forType dataType: NSPasteboard.PasteboardType) -> Bool

    @discardableResult
    func setString(_ string: String, forType dataType: NSPasteboard.PasteboardType) -> Bool
}

extension NSPasteboard: OneViewPasteboardWriting {}
