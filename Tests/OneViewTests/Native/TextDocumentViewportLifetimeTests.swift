import AppKit
@testable import OneView
@testable import OneViewApplication
import Testing
@preconcurrency import WebKit

extension TextDocumentViewportRetirementTests {
    @MainActor
    @Test func invalidationRetiresTheWindowScalingCapability() {
        var resolutionCount = 0
        let webView = TextDocumentWebView(
            frame: CGRect(x: 0, y: 0, width: 640, height: 480),
            configuration: WKWebViewConfiguration()
        )
        webView.windowScaler = TextDocumentWindowScaler(
            resolveMagnification: { requested in
                resolutionCount += 1
                return requested * 2
            },
            plan: { _ in nil },
            commit: { _ in nil }
        )

        #expect(webView.windowScaler.resolveMagnification(2) == 4)
        webView.invalidateDocumentViewport()

        #expect(webView.windowScaler.resolveMagnification(2) == 2)
        #expect(resolutionCount == 1)
    }

    @MainActor
    @Test func retainedTextScalerDoesNotRetainARetiredWindowOrWebView() {
        var retainedScaler: TextDocumentWindowScaler?
        weak var retiredWindow: NSWindow?
        weak var retiredWebView: TextDocumentWebView?

        autoreleasepool {
            let window = NSWindow(
                contentRect: CGRect(x: 120, y: 120, width: 640, height: 480),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            let webView = TextDocumentWebView(
                frame: window.contentView?.bounds ?? .zero,
                configuration: WKWebViewConfiguration()
            )
            let geometry = ViewerPresentationGeometryController()
            let scaler = geometry.textWindowScaler(for: window)
            window.contentView = webView
            webView.windowScaler = scaler
            retainedScaler = scaler
            retiredWindow = window
            retiredWebView = webView

            webView.invalidateDocumentViewport()
            window.contentView = nil
            window.close()
        }

        #expect(retiredWindow == nil)
        #expect(retiredWebView == nil)
        #expect(retainedScaler?.resolveMagnification(2) == nil)
    }
}
