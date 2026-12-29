import AppKit
import OneView

/// Presents the same safe choices for a failed save, window close and quit.
@MainActor
enum TextDocumentSaveRecovery {
    static func resolve(
        _ document: EditableTextDocument,
        in window: NSWindow,
        synchronized: Bool,
        closing: Bool,
        detached: Bool = false
    ) async -> Bool {
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        if !window.isVisible || window.attachedSheet != nil {
            window.makeKeyAndOrderFront(nil)
        }
        guard window.attachedSheet == nil else { return false }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = OneViewL10n.string("text.save_failed", document.url.lastPathComponent)
        let canExport = synchronized || detached
        if detached {
            alert.informativeText = OneViewL10n.string("draft.interrupted")
        } else if synchronized, case let .failed(message) = document.saveState {
            alert.informativeText = message
        } else {
            alert.informativeText = OneViewL10n.string("error.save_before_transition")
        }
        if canExport {
            alert.addButton(withTitle: OneViewL10n.string("text.save_copy"))
        }
        let cancel = alert.addButton(withTitle: OneViewL10n.string("common.cancel"))
        cancel.keyEquivalent = "\u{1b}"
        if closing {
            let discard = alert.addButton(withTitle: OneViewL10n.string("text.close_without_saving"))
            discard.hasDestructiveAction = true
            discard.keyEquivalent = ""
        }
        let response = await alert.beginSheetModal(for: window)
        if canExport, response == .alertFirstButtonReturn {
            return await saveCopy(document, in: window)
        }
        let discard: NSApplication.ModalResponse = canExport ? .alertThirdButtonReturn : .alertSecondButtonReturn
        guard closing, response == discard else { return false }
        return await document.discardDraft()
    }

    private static func saveCopy(_ document: EditableTextDocument, in window: NSWindow) async -> Bool {
        let panel = NSSavePanel()
        panel.title = OneViewL10n.string("text.save_copy")
        panel.nameFieldStringValue = OneViewL10n.string(
            "text.copy_name", document.url.deletingPathExtension().lastPathComponent
        ) + (document.url.pathExtension.isEmpty ? "" : ".\(document.url.pathExtension)")
        panel.directoryURL = document.url.deletingLastPathComponent()
        panel.canCreateDirectories = true
        guard await panel.beginSheetModal(for: window) == .OK, let destination = panel.url else { return false }
        do {
            return try await document.saveCopy(to: destination)
        } catch {
            let alert = NSAlert(error: error)
            _ = await alert.beginSheetModal(for: window)
            return false
        }
    }
}
