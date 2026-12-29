import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing
import WebKit

@MainActor
struct RecoveryOwnershipTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var first: URL {
        folder.appendingPathComponent("first.md").standardizedFileURL
    }

    private var next: URL {
        folder.appendingPathComponent("next.md").standardizedFileURL
    }

    private var copy: URL {
        folder.appendingPathComponent("copy.md")
    }

    private func prepare() throws {
        _ = NSApplication.shared
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("[Next](next.md)".utf8).write(to: first)
        try Data("other".utf8).write(to: next)
    }

    private func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while !condition() {
            if ContinuousClock.now > deadline { throw CocoaError(.fileReadUnknown) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func findEditor(_ view: NSView) -> WKWebView? {
        if let editor = view as? WKWebView { return editor }
        for child in view.subviews {
            if let editor = findEditor(child) { return editor }
        }
        return nil
    }

    private func mount(_ controller: OneViewContentController) async throws -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 650, height: 480),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 650, height: 480))
        try await wait { controller.state == .ready(first) }
        controller.view.layoutSubtreeIfNeeded()
        return window
    }

    private func edit(_ controller: OneViewContentController) async throws -> WKWebView {
        let editor = try #require(findEditor(controller.view))
        _ = try await editor.evaluateJavaScript("""
        window.OneViewDocumentBridge.selectAll()
        document.execCommand('insertText', false, 'after')
        """)
        try await wait { controller.ownedDocument?.source == "after" }
        return editor
    }

    @Test func webProcessFailureKeepsTheWindowDraftAfterConflict() async throws {
        try prepare()
        defer { try? FileManager.default.removeItem(at: folder) }
        let viewer = ViewerModel()
        viewer.open(first)
        await viewer.loadingTask?.value
        defer { viewer.clearCommittedPresentation() }
        weak let owner = viewer.currentTextDocument
        let editor = try #require(viewer.currentTextPresentation?.inputState)
        owner?.replaceSource("draft")
        try Data("external".utf8).write(to: first, options: .atomic)
        #expect(await owner?.flush() == false)
        editor.navigationDelegate?.webViewWebContentProcessDidTerminate?(editor)
        try await wait { viewer.currentTextPresentation == nil }
        #expect(viewer.requiresTerminationPreparation)
        #expect(viewer.currentTextDocument === owner)
        #expect(owner?.source == "draft")
        #expect(try await owner?.saveCopy(to: copy) == true)
        #expect(await viewer.prepareForTermination())
        #expect(try String(contentsOf: first, encoding: .utf8) == "external")
        #expect(try String(contentsOf: copy, encoding: .utf8) == "draft")
    }

    @Test func navigationAndModeChangesShareTheSameWrite() async throws {
        try prepare()
        defer { try? FileManager.default.removeItem(at: folder) }
        let controller = OneViewContentController()
        controller.setFileURL(first)
        controller.setMode(.edit)
        _ = controller.view
        controller.suspend()
        controller.setFileURL(first)
        controller.setMode(.edit)
        let window = try await mount(controller)
        defer { controller.suspend(); window.orderOut(nil) }
        _ = try await edit(controller)
        #expect(await !controller.flushDraft())
        controller.setFileURL(next)
        controller.setMode(.read)
        controller.setMode(.edit)
        try await wait { controller.state == .ready(next) }
        #expect(controller.mode == .edit)
        #expect(try String(contentsOf: first, encoding: .utf8) == "after")
        #expect(try String(contentsOf: next, encoding: .utf8) == "other")
    }

    @Test func pendingAutosaveAndWebProcessLossKeepTheHostDraft() async throws {
        try prepare()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = OneViewDraftStore(directory: folder, profileID: "host")
        let controller = OneViewContentController(fileURL: first, mode: .edit, draftStore: store)
        let window = try await mount(controller)
        defer { controller.suspend(); window.orderOut(nil) }
        let unlock = await blockForExternalWrite(first)
        defer { unlock.signal() }
        let editor = try await edit(controller)
        #expect(await controller.flushDraft())
        #expect(try await store.pendingDrafts().first?.source == "after")
        try await wait { controller.ownedDocument?.saveState == .saving }
        var ready: [URL] = []
        controller.stateDidChange = { if case let .ready(url) = $0 { ready.append(url) } }
        controller.setFileURL(next)
        controller.setMode(.read)
        unlock.signal()
        try await wait { if case .failed = controller.state { return true }; return false }
        #expect(controller.fileURL == first)
        #expect(!ready.contains(next))
        editor.navigationDelegate?.webViewWebContentProcessDidTerminate?(editor)
        try await wait { findEditor(controller.view) == nil }
        #expect(controller.hasUnsavedEdits)
        #expect(await !controller.save())
        #expect(try await controller.saveCopy(to: copy))
        #expect(try String(contentsOf: first, encoding: .utf8) == "external")
        #expect(try String(contentsOf: copy, encoding: .utf8) == "after")
        #expect(try await store.pendingDrafts().isEmpty)
        controller.setFileURL(next)
        try await wait { controller.state == .ready(next) }
    }

    @Test func failedWebProcessBeforeMountReturnsTheAcceptedFile() async throws {
        try prepare()
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = folder.appendingPathComponent("A.png").standardizedFileURL
        try TextDocumentEditorIntegrationTests().onePixelPNG().write(to: image)
        let viewer = ViewerModel()
        viewer.requirePresentationMountReceipts()
        viewer.open([image, first])
        await viewer.loadingTask?.value
        defer { viewer.clearCommittedPresentation() }
        guard case let .presented(asset, presentation) = viewer.state else {
            Issue.record("The first raster failed to open")
            return
        }
        #expect(viewer.presentationDidMount(asset: asset, presentation: presentation))
        viewer.showNext()
        await viewer.loadingTask?.value
        let editor = try #require(viewer.currentTextPresentation?.inputState)
        try #require(viewer.presentationHandoff != nil)
        editor.navigationDelegate?.webViewWebContentProcessDidTerminate?(editor)
        try await wait { viewer.presentationHandoff == nil }
        #expect(viewer.pendingCandidate == nil)
        #expect(viewer.visibleFileContext?.asset.url == image)
        #expect(viewer.selectedIndex == 0)
        #expect(viewer.replacementFailure?.asset.url == first)
        viewer.showNext()
        await viewer.loadingTask?.value
        #expect(viewer.currentTextDocument?.url == first)
    }

    @Test(arguments: [true, false])
    func completedWindowWriteReleasesTheDetachedDocument(started: Bool) async throws {
        try prepare()
        defer { try? FileManager.default.removeItem(at: folder) }
        let viewer = ViewerModel()
        viewer.open(first)
        await viewer.loadingTask?.value
        defer { viewer.clearCommittedPresentation() }
        let editor = try #require(viewer.currentTextPresentation?.inputState)
        let owner = try #require(viewer.currentTextDocument)
        let unlock = await blockForExternalWrite(first, replace: false)
        defer { unlock.signal() }
        owner.replaceSource("after")
        if started { owner.save() }
        try #require(owner.saveState == (started ? .saving : .modified))
        editor.navigationDelegate?.webViewWebContentProcessDidTerminate?(editor)
        try await wait { viewer.strandedDocument === owner }
        unlock.signal()
        #expect(await viewer.prepareForTermination())
        try await wait { !viewer.requiresTerminationPreparation }
        #expect(try String(contentsOf: first, encoding: .utf8) == "after")
    }

    @Test(arguments: [true, false])
    func interruptedSurfaceFinishesAnExitAlreadyWaitingForTheWrite(closing: Bool) async throws {
        try prepare()
        defer { try? FileManager.default.removeItem(at: folder) }
        let viewer = ViewerModel()
        viewer.open([first, next])
        await viewer.loadingTask?.value
        defer { viewer.clearCommittedPresentation() }
        let editor = try #require(viewer.currentTextPresentation?.inputState)
        let owner = try #require(viewer.currentTextDocument)
        let unlock = await blockForExternalWrite(first, replace: false)
        defer { unlock.signal() }
        _ = try await editor.evaluateJavaScript("""
        window.OneViewDocumentBridge.selectAll()
        document.execCommand('insertText', false, 'after')
        """)
        try await wait { owner.source == "after" }
        let exit = Task {
            if closing { return await viewer.prepareForTermination() }
            viewer.showNext()
            await viewer.textDocumentTransitions.task?.value
            await viewer.loadingTask?.value
            return viewer.currentTextDocument?.url == next
        }
        try await wait { owner.saveState == .saving }
        editor.navigationDelegate?.webViewWebContentProcessDidTerminate?(editor)
        try await wait { viewer.strandedDocument === owner }
        unlock.signal()
        #expect(await exit.value)
        #expect(try String(contentsOf: first, encoding: .utf8) == "after")
    }

    @Test func completedHostWriteReleasesTheDetachedDocument() async throws {
        try prepare()
        defer { try? FileManager.default.removeItem(at: folder) }
        let controller = OneViewContentController(fileURL: first, mode: .edit)
        let window = try await mount(controller)
        defer { controller.suspend(); window.orderOut(nil) }
        let unlock = await blockForExternalWrite(first, replace: false)
        defer { unlock.signal() }
        let editor = try await edit(controller)
        try await wait { controller.ownedDocument?.saveState == .saving }
        editor.navigationDelegate?.webViewWebContentProcessDidTerminate?(editor)
        try await wait { findEditor(controller.view) == nil }
        unlock.signal()
        #expect(await controller.save())
        #expect(!controller.hasUnsavedEdits)
        #expect(try String(contentsOf: first, encoding: .utf8) == "after")
        controller.setFileURL(first)
        try await wait { controller.state == .ready(first) }
        controller.setFileURL(next)
        try await wait { controller.state == .ready(next) }
    }

    private func blockForExternalWrite(_ url: URL, replace: Bool = true) async -> DispatchSemaphore {
        let gate = DispatchSemaphore(value: 0)
        await withCheckedContinuation { (started: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                var error: NSError?
                NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { url in
                    started.resume()
                    _ = gate.wait(timeout: .now() + 10)
                    if replace { try? Data("external".utf8).write(to: url) }
                }
                if error != nil { started.resume() }
            }
        }
        return gate
    }

    @Test func failedDestinationDoesNotDisableVisibleReferences() async throws {
        try prepare()
        defer { try? FileManager.default.removeItem(at: folder) }
        let viewer = ViewerModel()
        viewer.open(first)
        await viewer.loadingTask?.value
        defer { viewer.clearCommittedPresentation() }
        viewer.open(folder.appendingPathComponent("missing.md"))
        try await wait { viewer.replacementFailure != nil }
        let editor = try #require(viewer.currentTextPresentation?.inputState)
        _ = try await editor.evaluateJavaScript("document.querySelector('.oneview-reference').click();true")
        try await wait { viewer.currentTextDocument?.url == next }
    }

    @Test func disappearingDestinationReturnsEditingToTheMountedNote() async throws {
        try prepare()
        defer { try? FileManager.default.removeItem(at: folder) }
        let viewer = ViewerModel()
        viewer.open([first, next])
        await viewer.loadingTask?.value
        defer { viewer.clearCommittedPresentation() }
        let controller = try #require(viewer.currentTextPresentation)
        viewer.showNext()
        viewer.publishCatalog([viewer.catalog[0]])
        await viewer.textDocumentTransitions.task?.value
        try await wait { controller.acceptsUserEdits && viewer.pendingAsset == nil }
        let editable = try await controller.inputState.evaluateJavaScript(
            "window.OneViewDocumentBridge.inspect().editor.editable"
        )
        #expect(editable as? Bool == true)
        #expect(controller.document?.url == first)
    }
}
