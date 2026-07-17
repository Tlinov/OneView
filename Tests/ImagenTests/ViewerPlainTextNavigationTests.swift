import AppKit
import Foundation
@testable import Imagen
import SwiftUI
import Testing

struct ViewerPlainTextNavigationTests {
    @MainActor
    @Test("Plain-text navigation gives each document its own editor lifecycle")
    func plainTextNavigationDoesNotReuseEditorBindingSelectionOrUndo() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        let viewer = ViewerModel()
        viewer.open(fixture.firstURL)
        try await waitUntil("first plain-text document and its folder catalog") {
            viewer.currentPlainTextDocumentURL == fixture.firstURL && viewer.catalog.count == 2
        }
        let firstDocument = try #require(viewer.currentPlainTextDocument)

        let (window, firstTextView) = try await makeViewerWindow(for: viewer)
        defer { window.orderOut(nil) }
        #expect(firstTextView.string == fixture.firstSource)

        firstTextView.setSelectedRange(NSRange(location: 5, length: 0))
        let firstUndoManager = try #require(firstTextView.undoManager)
        firstUndoManager.registerUndo(withTarget: firstTextView) { target in
            target.string = "undo from the first document"
        }
        #expect(firstUndoManager.canUndo)

        viewer.showNext()
        try await waitUntil("second plain-text document") {
            viewer.currentPlainTextDocumentURL == fixture.secondURL
        }
        let secondDocument = try #require(viewer.currentPlainTextDocument)
        let secondTextView = try await waitForTextView(in: #require(window.contentView))

        #expect(secondTextView !== firstTextView)
        #expect(secondTextView.string == fixture.secondSource)
        #expect(secondTextView.selectedRange() != NSRange(location: 5, length: 0))
        try await waitUntil("new editor undo lifecycle reset") {
            secondTextView.undoManager?.canUndo == false
        }
        #expect(secondTextView.undoManager?.canUndo == false)

        replaceText(in: secondTextView, with: fixture.secondEditedSource)
        try await waitUntil("second document edit to reach the model") {
            secondDocument.source == fixture.secondEditedSource
        }
        #expect(firstDocument.source == fixture.firstSource)

        viewer.saveTextDocument()
        try await waitUntil("second document save") {
            secondDocument.saveState == .saved
        }

        #expect(try String(contentsOf: fixture.firstURL, encoding: .utf8) == fixture.firstSource)
        #expect(try String(contentsOf: fixture.secondURL, encoding: .utf8) == fixture.secondEditedSource)
    }

    private func makeFixture() throws -> PlainTextNavigationFixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-plain-text-navigation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = PlainTextNavigationFixture(
            directory: directory,
            firstSource: "first plain text document",
            secondSource: "second plain text document",
            secondEditedSource: "second plain text document edited"
        )
        try Data(fixture.firstSource.utf8).write(to: fixture.firstURL)
        try Data(fixture.secondSource.utf8).write(to: fixture.secondURL)
        return fixture
    }

    @MainActor
    private func makeViewerWindow(for viewer: ViewerModel) async throws -> (NSWindow, NSTextView) {
        let rootView = ViewerScreen(
            viewer: viewer,
            controls: ViewerControls(),
            resizeWindow: { _ in false },
            didAppear: {}
        )
        .environmentObject(viewer)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 420),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = NSHostingController(rootView: rootView)
        window.orderFrontRegardless()
        return try await (window, waitForTextView(in: #require(window.contentView)))
    }

    @MainActor
    private func waitForTextView(
        in view: NSView,
        timeout: Duration = .seconds(2)
    ) async throws -> NSTextView {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            view.layoutSubtreeIfNeeded()
            if let textView = findTextView(in: view) {
                return textView
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(findTextView(in: view))
    }

    @MainActor
    private func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(2),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        if !condition() {
            Issue.record("Timed out waiting for \(description)")
        }
    }

    @MainActor
    private func findTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        return view.subviews.lazy.compactMap(findTextView).first
    }

    @MainActor
    private func replaceText(in textView: NSTextView, with source: String) {
        textView.string = source
        textView.didChangeText()
    }
}

private struct PlainTextNavigationFixture {
    let directory: URL
    let firstSource: String
    let secondSource: String
    let secondEditedSource: String

    var firstURL: URL {
        directory.appendingPathComponent("01.txt")
    }

    var secondURL: URL {
        directory.appendingPathComponent("02.txt")
    }
}

private extension ViewerModel {
    var currentPlainTextDocument: EditableTextDocument? {
        guard case let .text(_, document) = state else { return nil }
        return document
    }

    var currentPlainTextDocumentURL: URL? {
        currentPlainTextDocument?.url
    }
}
