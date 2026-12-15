import AppKit
@testable import OneView
import SwiftUI
import Testing

struct ViewerFullBleedIntegrationTests {
    @MainActor
    @Test func imageCanvasCoversTheTitlebarSafeArea() async throws {
        let canvas = try ZoomableImageCanvas(
            image: #require(makeImage()),
            presentationID: .asset(URL(fileURLWithPath: "/tmp/full-bleed.png")),
            sourceGeometry: .pixels(CGSize(width: 800, height: 500)),
            command: nil,
            windowScaler: .inert,
            fitWindow: { _, _ in nil },
            navigateHorizontally: { _ in },
            navigatePagesVertically: nil,
            horizontalNavigationEnabled: true,
            verticalPageNavigationEnabled: true,
            singleClick: {},
            requestRender: { _ in },
            accessibilityName: "Full bleed"
        )
        let hostingController = NSHostingController(rootView: ZStack { canvas }.ignoresSafeArea())
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 800, height: 500),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.titleVisibility = .hidden
        window.contentViewController = hostingController
        window.setFrame(CGRect(x: 0, y: 0, width: 800, height: 500), display: false)
        NativeTestApplication.order(window)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(30))
        window.contentView?.layoutSubtreeIfNeeded()

        let contentView = try #require(window.contentView)
        let scrollView = try #require(findScrollView(in: contentView))
        let canvasFrame = scrollView.convert(scrollView.bounds, to: contentView)

        #expect(abs(canvasFrame.minY - contentView.bounds.minY) < 0.5)
        #expect(abs(canvasFrame.maxY - contentView.bounds.maxY) < 0.5)
        #expect(abs(scrollView.contentView.bounds.minY) < 0.5)
        #expect(!scrollView.automaticallyAdjustsContentInsets)
        let insets = scrollView.contentInsets
        #expect(insets.top == 0 && insets.left == 0 && insets.bottom == 0 && insets.right == 0)
    }

    @MainActor
    private func findScrollView(in view: NSView) -> ImageCanvasScrollView? {
        if let scrollView = view as? ImageCanvasScrollView { return scrollView }
        return view.subviews.lazy.compactMap(findScrollView).first
    }

    private func makeImage() -> CGImage? {
        let context = CGContext(
            data: nil,
            width: 800,
            height: 500,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        return context?.makeImage()
    }
}
