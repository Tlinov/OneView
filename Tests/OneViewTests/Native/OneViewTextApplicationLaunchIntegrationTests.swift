import AppKit
import Foundation
@testable import OneView
@testable import OneViewApplication
import Testing

extension OneViewApplicationLaunchIntegrationTests {
    @MainActor
    @Test func liveTextMaximumZoomOutKeepsTheWebAreaFillingTheWindow() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-live-minimum-zoom-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try String(repeating: "The minimum text viewport must stay fully covered.\n", count: 80)
            .write(to: url, atomically: true, encoding: .utf8)
        let viewer = ViewerModel()
        let delegate = OneViewApplicationDelegate(viewer: viewer)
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
            description: "live minimum zoom editor"
        ) { $0.commitCount >= 1 }
        _ = try await waitForAppliedViewport(in: webView)

        for _ in 0 ..< 2 {
            let previousMagnification = webView.magnification
            delegate.controls.perform(.zoomOut)
            try await waitUntil {
                webView.isDocumentViewportSettled
                    && webView.magnification < previousMagnification - 0.001
            }
        }
        try await expectViewportFillsWindow(webView, window: window)
    }

    @MainActor
    @Test func liveTextZoomRoundTripKeepsTheWebViewFillingItsWindow() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-live-zoom-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let firstURL = directory.appendingPathComponent("first.md")
        let secondURL = directory.appendingPathComponent("second.txt")
        try "# First document\n\nVisible before the warm switch."
            .write(to: firstURL, atomically: true, encoding: .utf8)
        let secondSource = String(
            repeating: "Every line must stay inside the full window after zooming out.\n",
            count: 80
        )
        try secondSource.write(to: secondURL, atomically: true, encoding: .utf8)
        let viewer = ViewerModel()
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

        delegate.application(application, open: [firstURL])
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
        let firstState = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "live zoom text editor"
        ) { $0.commitCount >= 1 }
        _ = try await waitForAppliedViewport(in: webView)

        delegate.application(application, open: [secondURL])
        _ = try await MermaidDiagramIntegrationHarness.waitForState(
            webView,
            description: "warm plain-text switch"
        ) { $0.commitCount > firstState.commitCount && $0.source == secondSource }
        _ = try await waitForAppliedViewport(in: webView)

        try await performZoomRoundTrip(in: webView, controls: delegate.controls)
        #expect(abs(webView.magnification - 1) < 0.000_01)
        try await expectViewportFillsWindow(webView, window: window)
    }

    @MainActor
    @Test func coldTextOpenFitsTheCodeMirrorViewportBeforePresentation() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-cold-open-\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: url) }
        try String(repeating: "A complete Markdown line must stay visible.\n\n", count: 80)
            .write(to: url, atomically: true, encoding: .utf8)
        let viewer = ViewerModel()
        let delegate = OneViewApplicationDelegate(viewer: viewer)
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
        _ = try await waitForAppliedViewport(in: webView)

        #expect(
            window.contentRect(forFrameRect: window.frame).width
                > ViewerPresentationGeometryController.emptyContentSize.width
        )
        try await expectViewportFillsWindow(webView, window: window)
    }

    @MainActor
    func expectViewportFillsWindow(
        _ webView: TextDocumentWebView,
        window: NSWindow
    ) async throws {
        try await Task.sleep(for: .milliseconds(250))
        let viewport = try #require(await webView.captureViewport())
        let physicalScale = webView.magnification * window.backingScaleFactor
        let insets = webView.safeAreaInsets
        let nativeViewport = CGSize(
            width: (webView.bounds.width - insets.left - insets.right) / webView.magnification,
            height: (webView.bounds.height - insets.top - insets.bottom) / webView.magnification
        )
        let webViewFrame = webView.convert(webView.bounds, to: window.contentView)
        let contentBounds = try #require(window.contentView?.bounds)
        let surface = try await viewportSurfaceGeometry(in: webView)

        #expect(
            abs(viewport.editorViewportSize.width - nativeViewport.width)
                * physicalScale <= 1
        )
        #expect(
            abs(viewport.editorViewportSize.height - nativeViewport.height)
                * physicalScale <= 1
        )
        #expect(abs(webViewFrame.minX - contentBounds.minX) * window.backingScaleFactor <= 1)
        #expect(abs(webViewFrame.minY - contentBounds.minY) * window.backingScaleFactor <= 1)
        #expect(abs(webViewFrame.width - contentBounds.width) * window.backingScaleFactor <= 1)
        #expect(abs(webViewFrame.height - contentBounds.height) * window.backingScaleFactor <= 1)
        #expect(abs(surface.width - surface.editorWidth) * physicalScale <= 1)
        #expect(abs(surface.height - surface.editorHeight) * physicalScale <= 1)
        #expect(surface.rootCoversSurface)
        #expect(surface.bodyCoversSurface)
        #expect(surface.backgroundColor == "rgba(0, 0, 0, 0)")
        #expect(surface.bodyBackgroundColor == "rgba(0, 0, 0, 0)")
        #expect(surface.backgroundImage == "none")
    }

    @MainActor
    func performZoomRoundTrip(
        in webView: TextDocumentWebView,
        controls: ViewerControls
    ) async throws {
        var expectedMagnification: CGFloat = 1
        let steps: [(ViewerControls.Command, CGFloat)] = [(.zoomIn, 1.25), (.zoomOut, 0.8)]
        for (command, factor) in steps {
            for _ in 0 ..< 8 {
                expectedMagnification *= factor
                controls.perform(command)
                let expected = expectedMagnification
                try await waitUntil {
                    webView.isDocumentViewportSettled
                        && abs(webView.magnification - expected) < 0.000_01
                }
            }
        }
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
