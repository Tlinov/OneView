import AppKit
import OneView

/// Only the application presents panels. OneViewKit returns snapshots to its
/// host and never assumes that the host has a window or uses this UI.
@MainActor
final class RecoveredTextDrafts {
    private let store: OneViewDraftStore
    private var isPresenting = false

    init(store: OneViewDraftStore) {
        self.store = store
    }

    func present(automatic: Bool, open: @escaping @MainActor (URL) -> Void) {
        guard !isPresenting else { return }
        isPresenting = true
        Task {
            defer { isPresenting = false }
            do {
                let report = try await store.recovery()
                let pending = report.drafts
                if report.unreadableCount > 0 {
                    NSAlert(error: CocoaError(.fileReadCorruptFile)).runModal()
                } else if pending.isEmpty, !automatic {
                    let alert = NSAlert()
                    alert.messageText = OneViewL10n.string("draft.none")
                    alert.runModal()
                }
                for draft in pending {
                    do { try await present(draft, open: open) } catch { NSAlert(error: error).runModal() }
                }
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    private func present(_ draft: OneViewDraftStore.Draft, open: @MainActor (URL) -> Void) async throws {
        let alert = NSAlert()
        alert.messageText = OneViewL10n.string("draft.title", draft.originalURL.lastPathComponent)
        alert.informativeText = OneViewL10n.string("draft.explanation")
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 400, height: 160)
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.isRichText = false
            text.string = draft.source
            text.font = .systemFont(ofSize: 13)
        }
        alert.accessoryView = scroll
        alert.addButton(withTitle: OneViewL10n.string("text.save_copy"))
        alert.addButton(withTitle: OneViewL10n.string("draft.later")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: OneViewL10n.string("draft.discard")).hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let panel = NSSavePanel()
            let source = draft.originalURL
            let name = OneViewL10n.string("text.copy_name", source.deletingPathExtension().lastPathComponent)
            panel.nameFieldStringValue = name + (source.pathExtension.isEmpty ? "" : ".\(source.pathExtension)")
            panel.directoryURL = source.deletingLastPathComponent()
            guard panel.runModal() == .OK, let destination = panel.url else { return }
            try await store.saveCopy(of: draft, to: destination)
            open(destination)
        case .alertThirdButtonReturn:
            let confirm = NSAlert()
            confirm.messageText = OneViewL10n.string("draft.discard_confirmation")
            confirm.addButton(withTitle: OneViewL10n.string("common.cancel"))
            confirm.addButton(withTitle: OneViewL10n.string("draft.discard")).hasDestructiveAction = true
            if confirm.runModal() == .alertSecondButtonReturn { try await store.discard(draft) }
        default: break
        }
    }
}
