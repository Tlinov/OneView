import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import SwiftUI
import Testing
import WebKit

struct ViewerPlaceholderNavigationTests {
    @MainActor
    @Test("A slow accepted file can be bypassed while its first load is pending")
    func loadingFileDoesNotTrapNavigation() async throws {
        let fixture = try PlaceholderNavigationFixture(fileCount: 2)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let slowURL = fixture.urls[0]
        let viewer = ViewerModel(
            sourceRepository: PresentationSourceRepository { url in
                if url.standardizedFileURL == slowURL {
                    try await Task.sleep(for: .seconds(30))
                }
                return try await TextDocumentLoader.loadDocument(url)
            }
        )

        viewer.open(slowURL)
        try await waitUntil("pending first file and discovered neighbor") {
            viewer.pendingAssetURL == slowURL && viewer.catalog.count == 2
        }
        let window = makeViewerWindow(for: viewer)
        defer { window.orderOut(nil) }
        let navigationView = try await waitForNavigationSurface(in: window)

        try navigationView.scrollWheel(with: #require(horizontalScrollEvent(delta: 1)))

        try await waitUntil("second file after swiping the loading surface") {
            viewer.textDocumentURL == fixture.urls[1]
        }
    }

    @MainActor
    @Test("A failed accepted file remains horizontally navigable")
    func failedFileDoesNotTrapNavigation() async throws {
        let fixture = try PlaceholderNavigationFixture(fileCount: 3)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let failedURL = fixture.urls[1]
        let viewer = ViewerModel(
            sourceRepository: PresentationSourceRepository { url in
                if url.standardizedFileURL == failedURL {
                    throw ExpectedNavigationFailure()
                }
                return try await TextDocumentLoader.loadDocument(url)
            }
        )

        viewer.open(fixture.urls[0])
        try await waitUntil("first document and complete catalog") {
            viewer.textDocumentURL == fixture.urls[0] && viewer.catalog.count == 3
        }
        let window = makeViewerWindow(for: viewer)
        defer { window.orderOut(nil) }
        let webView = try await waitForSubview(WKWebView.self, in: window)
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "document before the failing neighbor"
        ) { $0.source == PlaceholderNavigationFixture.source(at: 0) }

        try webView.scrollWheel(with: #require(horizontalScrollEvent(delta: 1)))
        try await waitUntil("intentionally failed accepted file") {
            viewer.failedAssetURL == failedURL
        }
        let failureNavigationView = try await waitForNavigationSurface(in: window)

        try failureNavigationView.scrollWheel(
            with: #require(horizontalScrollEvent(delta: 1))
        )

        try await waitUntil("document beyond the failed file") {
            viewer.textDocumentURL == fixture.urls[2]
        }
    }
}

private extension ViewerPlaceholderNavigationTests {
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
        window.orderFrontRegardless()
        return window
    }

    @MainActor
    func waitForSubview<View: NSView>(
        _ type: View.Type,
        in window: NSWindow,
        timeout: Duration = .seconds(3)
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
    func waitForNavigationSurface(
        in window: NSWindow,
        timeout: Duration = .seconds(3)
    ) async throws -> NSView {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            if let view = window.contentView.flatMap({ findNavigationSurface(in: $0) }) {
                return view
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(window.contentView.flatMap { findNavigationSurface(in: $0) })
    }

    @MainActor
    func findNavigationSurface(in root: NSView) -> NSView? {
        if root is any HorizontalMediaNavigationSurfaceHosting { return root }
        return root.subviews.lazy.compactMap { findNavigationSurface(in: $0) }.first
    }

    @MainActor
    func findSubview<View: NSView>(_ type: View.Type, in root: NSView) -> View? {
        if let view = root as? View { return view }
        return root.subviews.lazy.compactMap { findSubview(type, in: $0) }.first
    }

    @MainActor
    func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(3),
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
        return NSEvent(cgEvent: event)
    }
}

private extension ViewerModel {
    var pendingAssetURL: URL? {
        pendingAsset?.url
    }

    var failedAssetURL: URL? {
        guard case let .failed(asset, _) = state else { return nil }
        return asset.url
    }

    var textDocumentURL: URL? {
        guard case let .presented(_, .text(presentation)) = state else { return nil }
        return presentation.document?.url
    }
}

private struct PlaceholderNavigationFixture {
    let directory: URL
    let urls: [URL]

    init(fileCount: Int) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-placeholder-swipe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        urls = try (0 ..< fileCount).map { index in
            let url = directory.appendingPathComponent(String(format: "%02d.md", index + 1))
            try Data(Self.source(at: index).utf8).write(to: url)
            return url
        }
    }

    static func source(at index: Int) -> String {
        "# Document \(index + 1)"
    }
}

private struct ExpectedNavigationFailure: LocalizedError {
    var errorDescription: String? {
        "Expected navigation fixture failure"
    }
}
