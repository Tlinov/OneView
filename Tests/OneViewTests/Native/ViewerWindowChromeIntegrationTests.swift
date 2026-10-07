import AppKit
@testable import OneView
@testable import OneViewApplication
import SwiftUI
import Testing

@Suite(.serialized)
struct ViewerWindowChromeIntegrationTests {
    @MainActor
    @Test func windowButtonsFollowTheSharedViewerChromeState() throws {
        let viewer = ViewerModel()
        let delegate = OneViewApplicationDelegate(viewer: viewer)
        let application = NSApplication.shared
        let existingWindows = Set(application.windows.map(ObjectIdentifier.init))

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
        let buttons = viewerWindowButtons(in: window)

        #expect(viewer.showsChrome)
        #expect(buttons.count == 3)
        #expect(buttons.allSatisfy { !$0.isHidden })

        viewer.handlePrimaryMediaClick()

        #expect(!viewer.showsChrome)
        #expect(!buttons.contains { !$0.isHidden })

        viewer.handlePrimaryMediaClick()

        #expect(viewer.showsChrome)
        #expect(buttons.allSatisfy { !$0.isHidden })
    }

    @MainActor
    @Test func pdfChromeIsAnOverlayAndNeverMovesThePaintedDocument() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("full-bleed-pdf-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let generated = try PDFPresentationIntegrationTests().makeDocument()
        let url = directory.appendingPathComponent("reading.pdf")
        try FileManager.default.moveItem(at: generated, to: url)
        let harness = try await ViewerDocumentNavigationHarness.open(urls: [url], directory: directory)
        defer { harness.close() }
        let pdf = try #require(harness.pdf)
        let view = pdf.canvasView.pdfView
        let root = try #require(harness.window.contentView)
        pdf.fitWidth()
        let page = try #require(pdf.document.page(at: 0))
        let before = try await PDFPresentationIntegrationTests().renderedMark(view, page: page)
        let scale = view.scaleFactor
        for _ in 0 ..< 2 {
            harness.viewer.toggleChrome()
            try await waitForPDFPreparation {
                root.layoutSubtreeIfNeeded()
                harness.window.displayIfNeeded()
                return view.convert(view.bounds, to: root) == root.bounds
            }
            #expect(view.scaleFactor == scale)
            let after = try await PDFPresentationIntegrationTests().renderedMark(view, page: page)
            let tolerance = ReleasePerformanceBudgets.shared.manifest.interaction.maximumAnchorErrorPhysicalPixels
            #expect(Double(abs(before.center.x - after.center.x)) <= tolerance)
            #expect(Double(abs(before.center.y - after.center.y)) <= tolerance)
        }
    }

    @MainActor
    @Test func inlinePDFPageNumberRepaintsFromTheNativeOwnerWithoutShellChanges() async throws {
        let url = try PDFPresentationIntegrationTests().makeDocument()
        defer { try? FileManager.default.removeItem(at: url) }
        let pdf = try await loadPDFPresentation(url, pageIndex: 0)
        defer { pdf.invalidate() }
        PDFPresentationTestWindow.shared.host.mount(.pdf(pdf))
        try await pdf.prepare()
        let controls = PDFReaderControls(
            presentation: pdf, showsNavigation: .constant(false), navigationTab: .constant(0),
            usesPopover: false, showsPageEntry: .constant(false)
        )
        let capsule = NSHostingView(rootView: controls.inlineControls
            .foregroundStyle(.white).frame(width: 180, height: 44).background(.black))
        let window = NSWindow(contentRect: CGRect(x: 80, y: 80, width: 180, height: 44),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = capsule
        NativeTestApplication.present(window)
        defer {
            window.orderOut(nil)
            window.close()
        }
        let before = try paintedCapsule(capsule, in: window)
        #expect(try paintedCapsule(capsule, in: window) == before)
        #expect(pdf.selectPage(at: 1))
        // Only the page digit can change in this mounted piece. No chrome state,
        // root view replacement or interaction is allowed to refresh it.
        try await waitForPDFPreparation {
            guard let after = try? paintedCapsule(capsule, in: window) else { return false }
            return after != before
        }
        pdf.goBack()
        try await waitForPDFPreparation {
            guard let after = try? paintedCapsule(capsule, in: window) else { return false }
            return after == before
        }
    }

    @MainActor
    private func paintedCapsule(_ view: NSView, in window: NSWindow) throws -> Data {
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try #require(bitmap.bitmapData)
        return Data(bytes: data, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    }

    @MainActor
    private func viewerWindowButtons(in window: NSWindow) -> [NSButton] {
        [
            NSWindow.ButtonType.closeButton,
            .miniaturizeButton,
            .zoomButton,
        ].compactMap(window.standardWindowButton)
    }
}
