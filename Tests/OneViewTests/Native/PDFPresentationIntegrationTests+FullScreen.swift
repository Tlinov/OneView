import AppKit
@testable import OneView
import PDFKit
import Testing

extension PDFPresentationIntegrationTests {
    @MainActor
    @Test(.requiresDesktop) func nativeFullScreenHistoryRoundTripKeepsReadingPageAndScale() async throws {
        // The first page crosses PDFKit's reading line in the normal window;
        // fullscreen exposes all three pages and puts that line on a later one.
        let url = try makeOutlinedDocument(firstPageHeight: 240, secondPageHeight: 120, thirdPageHeight: 120)
        defer { try? FileManager.default.removeItem(at: url) }
        let controller = OneViewContentController(fileURL: url, mode: .read)
        let visible = try #require(NSScreen.main?.visibleFrame)
        let frame = CGRect(x: visible.midX - 310, y: visible.midY - 180, width: 620, height: 360)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = .fullScreenPrimary
        controller.view.frame = CGRect(origin: .zero, size: frame.size)
        window.contentViewController = controller
        NativeTestApplication.present(window)
        defer {
            controller.suspend()
            window.orderOut(nil)
            window.close()
        }
        try await NativeTestApplication.withInputFocus(in: window) {
            try await waitForPDFPreparation { controller.state == .ready(url) }
            let view = try #require(findNativeView(OneViewPDFView.self, in: controller.view))
            let owner = try #require(view.owner)
            #expect(owner.isActive)
            do {
                try await assertNativeFullScreenReadingRoundTrip(owner: owner, window: window)
            } catch {
                try? await setNativePDFFullScreen(false, owner: owner, window: window)
                throw error
            }
        }
    }
}

@MainActor
private func assertNativeFullScreenReadingRoundTrip(owner: PDFPresentationController, window: NSWindow) async throws {
    let view = owner.canvasView.pdfView
    owner.setScale(1.25)
    let scale = view.scaleFactor
    try await setNativePDFFullScreen(true, owner: owner, window: window)
    #expect(window.styleMask.contains(.fullScreen))
    let clip = try #require(view.nativeScrollView?.contentView)
    let viewport = view.convert(clip.bounds, from: clip)
    for index in 0 ..< owner.pageCount {
        let page = try #require(owner.document.page(at: index))
        // The failure occurs when fullscreen exposes the complete document:
        // its viewport centre cannot identify the user's reading destination.
        #expect(viewport.contains(view.convert(page.bounds(for: .cropBox), from: page)))
    }
    let firstPage = try #require(owner.document.page(at: 0))
    #expect(view.page(for: CGPoint(x: viewport.midX, y: viewport.midY), nearest: true) !== firstPage)
    #expect(owner.captureAnchor(at: nil)?.page === firstPage)
    #expect(window.makeFirstResponder(view))
    let fitWidth = try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil,
        characters: "2", charactersIgnoringModifiers: "2", isARepeat: false, keyCode: 19
    ))
    NSApp.sendEvent(fitWidth)
    #expect(owner.captureAnchor(at: nil)?.page === firstPage)
    #expect(view.currentDestination?.page === firstPage)
    owner.setScale(scale)
    let destination = try #require(owner.outline.first?.destination)
    owner.go(to: destination)
    try await waitForPDFPreparation { owner.pageIndex == 1 }
    #expect(view.currentPage === owner.document.page(at: 1))
    #expect(owner.canGoBack)
    #expect(NSApp.keyWindow === window)
    #expect(window.makeFirstResponder(view))
    let back = try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil,
        characters: "[", charactersIgnoringModifiers: "[", isARepeat: false, keyCode: 33
    ))
    NSApp.sendEvent(back)
    try await waitForPDFPreparation { owner.pageIndex == 0 }
    #expect(view.currentDestination?.page === owner.document.page(at: 0))
    #expect(owner.readingPosition()?.pageIndex == owner.pageIndex)
    try await setNativePDFFullScreen(false, owner: owner, window: window)
    #expect(!window.styleMask.contains(.fullScreen))
    #expect(view.currentPage === owner.document.page(at: 0))
    #expect(owner.pageIndex == 0)
    #expect(owner.canGoForward)
    #expect(abs(view.scaleFactor - scale) < 0.000_000_001)
}

@MainActor
private func setNativePDFFullScreen(
    _ isFullScreen: Bool, owner: PDFPresentationController, window: NSWindow
) async throws {
    guard window.styleMask.contains(.fullScreen) != isFullScreen else { return }
    let receipt = NativePDFFullScreenReceipt()
    let name = isFullScreen ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification
    let token = NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { _ in
        MainActor.assumeIsolated { receipt.didComplete = true }
    }
    defer { NotificationCenter.default.removeObserver(token) }
    window.toggleFullScreen(nil)
    try await waitForPDFPreparation(timeout: .seconds(5)) { receipt.didComplete }
    try await waitForPDFPreparation {
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return owner.fullScreenReadingAnchor == nil
            && owner.canvasView.pdfView.bounds.height == (window.contentView?.bounds.height ?? 0)
    }
}

@MainActor
private final class NativePDFFullScreenReceipt {
    var didComplete = false
}

@MainActor
private func findNativeView<View: NSView>(_ type: View.Type, in root: NSView) -> View? {
    if let view = root as? View, !view.isHiddenOrHasHiddenAncestor { return view }
    return root.subviews.lazy.compactMap { findNativeView(type, in: $0) }.first
}
