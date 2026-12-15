import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import SwiftUI
import Testing
import WebKit

struct ViewerTextNavigationTests {
    @MainActor
    @Test("Horizontal swipes navigate across rendered and plain-text files")
    func everyTextSurfaceRoutesFileNavigation() async throws {
        let fixture = try TextNavigationFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let viewer = ViewerModel()
        viewer.open(fixture.firstMarkdownURL)
        try await waitUntil("first Markdown document and complete catalog") {
            currentDocumentURL(in: viewer) == fixture.firstMarkdownURL && viewer.catalog.count == 3
        }
        let window = makeViewerWindow(for: viewer)
        defer { window.orderOut(nil) }

        let firstWebView = try await waitForSubview(TextDocumentWebView.self, in: window)
        #expect(firstWebView.navigationArbitrationTimeout == 0.25)
        firstWebView.navigationArbitrationTimeout = 2
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            firstWebView,
            description: "first swipable Markdown document"
        ) { $0.source == fixture.firstMarkdownSource }
        try firstWebView.scrollWheel(with: #require(horizontalScrollEvent(delta: 1)))
        try await waitUntil("plain-text document after Markdown swipe") {
            currentDocumentURL(in: viewer) == fixture.plainTextURL
        }

        let textWebView = try await waitForSubview(TextDocumentWebView.self, in: window)
        #expect(textWebView === firstWebView)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            textWebView,
            description: "plain-text document in the unified editor"
        ) { $0.source == fixture.plainTextSource }
        try textWebView.scrollWheel(with: #require(horizontalScrollEvent(delta: 1)))
        try await waitUntil("second Markdown document after plain-text swipe") {
            currentDocumentURL(in: viewer) == fixture.secondMarkdownURL
        }

        let secondWebView = try await waitForSubview(TextDocumentWebView.self, in: window)
        #expect(secondWebView === firstWebView)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            secondWebView,
            description: "second Markdown document"
        ) { $0.source == fixture.secondMarkdownSource }
    }
}

private extension ViewerTextNavigationTests {
    @MainActor
    func makeViewerWindow(for viewer: ViewerModel) -> NSWindow {
        let rootView = ViewerScreen(
            viewer: viewer,
            controls: ViewerControls()
        )
        .environmentObject(viewer)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 860, height: 620),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = NSHostingController(rootView: rootView)
        NativeTestApplication.order(window)
        window.setContentSize(NSSize(width: 860, height: 620))
        return window
    }

    @MainActor
    func waitForSubview<View: NSView>(
        _ type: View.Type,
        in window: NSWindow,
        timeout: Duration = .seconds(5)
    ) async throws -> View {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            if let view = window.contentView.flatMap({ findSubview(type, in: $0) }) {
                return view
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(window.contentView.flatMap { findSubview(type, in: $0) })
    }

    @MainActor
    func findSubview<View: NSView>(_ type: View.Type, in root: NSView) -> View? {
        if let view = root as? View { return view }
        return root.subviews.lazy.compactMap { findSubview(type, in: $0) }.first
    }

    @MainActor
    func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(10),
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

    func horizontalScrollEvent(delta: Int32) -> NSEvent? {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .line,
            wheelCount: 2,
            wheel1: 0,
            wheel2: delta,
            wheel3: 0
        ) else { return nil }
        event.flags = []
        return NSEvent(cgEvent: event)
    }

    @MainActor
    func currentDocumentURL(in viewer: ViewerModel) -> URL? {
        guard case let .presented(_, .text(presentation)) = viewer.state else { return nil }
        return presentation.document?.url
    }
}

private struct TextNavigationFixture {
    let directory: URL
    let firstMarkdownSource = "# First rendered document"
    let plainTextSource = "Second plain-text document"
    let secondMarkdownSource = "# Third rendered document"

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-text-swipe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(firstMarkdownSource.utf8).write(to: firstMarkdownURL)
        try Data(plainTextSource.utf8).write(to: plainTextURL)
        try Data(secondMarkdownSource.utf8).write(to: secondMarkdownURL)
    }

    var firstMarkdownURL: URL {
        directory.appendingPathComponent("01.md")
    }

    var plainTextURL: URL {
        directory.appendingPathComponent("02.txt")
    }

    var secondMarkdownURL: URL {
        directory.appendingPathComponent("03.md")
    }
}
