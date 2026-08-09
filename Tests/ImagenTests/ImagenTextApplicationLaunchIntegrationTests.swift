import AppKit
import Foundation
@testable import Imagen
import Testing

extension ImagenApplicationLaunchIntegrationTests {
    @MainActor
    @Test func coldTextOpenFitsTheCodeMirrorViewportBeforePresentation() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-cold-open-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: url) }
        try String(repeating: "A complete Markdown line must stay visible.\n\n", count: 80)
            .write(to: url, atomically: true, encoding: .utf8)
        let viewer = ViewerModel()
        let delegate = ImagenApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

        delegate.application(application, open: [url])
        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )
        let window = try #require(application.windows.first {
            !existingWindows.contains(ObjectIdentifier($0))
        })
        defer {
            window.orderOut(nil)
            window.close()
        }
        try await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()
            return window.isVisible && findLaunchTextWebView(in: window.contentView) != nil
        }
        let webView = try #require(findLaunchTextWebView(in: window.contentView))
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "cold text editor"
        ) { $0.commitCount >= 1 }
        let viewport = try await waitForAppliedViewport(in: webView)
        let physicalScale = webView.magnification * window.backingScaleFactor

        #expect(window.contentRect(forFrameRect: window.frame).width > ViewerWindowSizer.emptyContentSize.width)
        #expect(
            abs(viewport.editorViewportSize.width - viewport.visualViewportSize.width)
                * physicalScale <= 1
        )
        #expect(
            abs(viewport.editorViewportSize.height - viewport.visualViewportSize.height)
                * physicalScale <= 1
        )
    }

    @MainActor
    func waitForAppliedViewport(
        in webView: TextDocumentWebView
    ) async throws -> TextDocumentViewportSnapshot {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while clock.now < deadline {
            let viewport = await webView.captureViewport()
            if let viewport, viewport.appliedRevision > 0, webView.isDocumentViewportSettled {
                return viewport
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        return try #require(await webView.captureViewport())
    }
}
