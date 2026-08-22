import AppKit
import Foundation
@testable import OneView
import Testing

struct SystemPreviewIntegrationTests {
    @Test func unknownQuickLookDocumentResolvesToTheSystemPresentation() async throws {
        let fixture = try makeWebLocation()
        defer { fixture.cleanUp() }

        #expect(try await PresentationResolver().resolve(fixture.url) == .systemPreview)
    }

    @MainActor
    @Test func systemPresentationMountsOneClosableQuickLookView() async throws {
        let fixture = try makeWebLocation()
        defer { fixture.cleanUp() }
        let presentation = SystemPreviewController(url: fixture.url, autoplay: false)
        let host = PresentationPreparationHostView(frame: CGRect(x: 0, y: 0, width: 640, height: 420))
        let window = NSWindow(
            contentRect: host.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        host.mount(.systemPreview(presentation))
        try await presentation.prepare()

        #expect(host.subviews.count == 1)
        #expect(host.subviews.first === presentation.canvasView)
        #expect(presentation.canvasView.previewView.previewItem != nil)
        presentation.canvasView.frame.size = CGSize(width: 800, height: 560)
        #expect(presentation.canvasView.previewView.frame == presentation.canvasView.bounds)

        presentation.invalidate()
        #expect(presentation.canvasView.superview == nil)
    }

    private func makeWebLocation() throws -> SystemPreviewFixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-system-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("OneView.webloc")
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["URL": "https://example.com"],
            format: .xml,
            options: 0
        )
        try data.write(to: url)
        return SystemPreviewFixture(directory: directory, url: url)
    }
}

private struct SystemPreviewFixture {
    let directory: URL
    let url: URL

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}
