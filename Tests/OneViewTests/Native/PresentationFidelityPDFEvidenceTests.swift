import AppKit
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
@testable import OneView
@preconcurrency import PDFKit
import Testing
@preconcurrency import WebKit

@Suite(
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_FIDELITY_EVIDENCE"] == "1")
)
struct PresentationFidelityPDFEvidenceTests {
    @MainActor
    @Test func rotatedPageKeepsItsAuthoredPDFKitGeometry() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-rotated-fidelity-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let document = PDFDocument()
        let image = NSImage(size: CGSize(width: 300, height: 500))
        image.lockFocus()
        NSColor.white.setFill()
        NSBezierPath(rect: CGRect(x: 0, y: 0, width: 300, height: 500)).fill()
        image.unlockFocus()
        let page = try #require(PDFPage(image: image))
        page.rotation = 90
        document.insert(page, at: 0)
        #expect(document.write(to: url))

        let source = try await PDFPreparedSource.load(url)
        #expect(source.pageCount == 1)
        #expect(source.firstPageGeometry == .points(CGSize(width: 500, height: 300)))
        let loaded = try #require(PDFDocument(url: url))
        #expect(loaded.page(at: 0)?.rotation == 90)
    }
}
