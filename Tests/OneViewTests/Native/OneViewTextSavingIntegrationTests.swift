import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

@MainActor
extension OneViewApplicationLaunchIntegrationTests {
    @Test(arguments: [false, true])
    func closingEditedTextFlushesOrOffersRecovery(externalEdit: Bool) async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-close-edit-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("# Before".utf8).write(to: url)
        let viewer = ViewerModel()
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
        delegate.application(application, open: [url])
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let window = try #require(application.windows.first { !existingWindows.contains(ObjectIdentifier($0)) })
        defer {
            if let sheet = window.attachedSheet {
                window.endSheet(sheet, returnCode: .cancel)
            }
            window.close()
        }

        try await waitUntil {
            viewer.currentTextDocument != nil && viewer.pendingCandidate == nil && window.isVisible
        }
        let webView = try #require(findLaunchTextWebView(in: window.contentView))
        let draft = "# Edits from the editor"
        try await NativeTestApplication.withInputFocus(in: window) {
            try await replaceAllText(in: webView, with: draft)
            if externalEdit {
                try Data("# External edit".utf8).write(to: url, options: .atomic)
            } else {
                try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
            }
            window.performClose(nil)
            if externalEdit {
                try await exerciseConflictSheet(in: window, webView: webView, viewer: viewer, draft: draft)
            }
            try await waitUntil { !window.isVisible }
        }
        #expect(viewer.currentTextDocument == nil)
        #expect(try String(contentsOf: url, encoding: .utf8) == (externalEdit ? "# External edit" : draft))
    }

    private func exerciseConflictSheet(
        in window: NSWindow, webView: TextDocumentWebView, viewer: ViewerModel, draft: String
    ) async throws {
        try await waitUntil { window.attachedSheet?.isVisible == true }
        let sheet = try #require(window.attachedSheet)
        let document = try #require(viewer.currentTextDocument)
        // A simultaneous Quit cannot start a second write or thaw the editor
        // while the Close sheet still owns the decision.
        #expect(await !viewer.prepareForTermination(in: window))
        #expect(window.attachedSheet === sheet)
        #expect(document.saveState == .failed(OneViewL10n.string("error.file_changed_save")))
        #expect(document.source == draft)
        #expect(try await editorAcceptsInput(webView) == false)
        #expect(findSaveButton("text.save_copy", in: sheet.contentView) != nil)
        let cancel = try #require(findSaveButton("common.cancel", in: sheet.contentView))
        cancel.performClick(nil)
        try await waitUntil { window.attachedSheet == nil }
        #expect(window.isVisible)
        #expect(document.source == draft)
        // The sheet dismisses before its completion re-enables the editor.
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while try await !editorAcceptsInput(webView), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try await editorAcceptsInput(webView))
        try await replaceAllText(in: webView, with: draft + " after Cancel")

        window.performClose(nil)
        try await waitUntil { window.attachedSheet?.isVisible == true }
        let discard = try #require(findSaveButton("text.close_without_saving", in: window.attachedSheet?.contentView))
        #expect(discard.keyEquivalent.isEmpty)
        discard.performClick(nil)
    }

    private func editorAcceptsInput(_ webView: TextDocumentWebView) async throws -> Bool {
        try await webView.callAsyncJavaScript(
            "return window.OneViewDocumentBridge.inspect().editor.editable;",
            arguments: [:], in: nil, contentWorld: .page
        ) as? Bool == true
    }

    private func findSaveButton(_ key: String, in root: NSView?) -> NSButton? {
        guard let root else { return nil }
        if let button = root as? NSButton, button.title == OneViewL10n.string(key) {
            return button
        }
        return root.subviews.lazy.compactMap { findSaveButton(key, in: $0) }.first
    }
}
