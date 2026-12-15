import AppKit
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
@testable import OneView
@preconcurrency import PDFKit
import Testing
@preconcurrency import WebKit

@Suite(.enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_FIDELITY_EVIDENCE"] == "1"))
struct PresentationFidelityTextEvidenceTests {
    @Test func multiMegabyteSourceLoadsExactlyUnderTheVisibleLimit() async throws {
        let line = "Every format. One view. Привет. こんにちは。\n"
        let repetitions = (4 * 1024 * 1024 / line.utf8.count) + 1
        let source = String(repeating: line, count: repetitions)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-large-text-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(source.utf8).write(to: url)

        let document = try await TextDocumentLoader.loadDocument(url)

        #expect(document.source == source)
        #expect(document.fileSnapshot.encoding == .utf8(hasBOM: false))
        #expect(document.source.utf8.count >= 4 * 1024 * 1024)
        #expect(document.fileSnapshot.fingerprint == FileContentFingerprint.make(for: url))
    }
}

func fixtureURL(_ name: String, extension pathExtension: String) throws -> URL {
    try #require(Bundle.module.url(
        forResource: name,
        withExtension: pathExtension,
        subdirectory: "Fixtures"
    ))
}

@MainActor
func makeFidelityWindow(contentView: NSView) -> NSWindow {
    let window = NSWindow(
        contentRect: contentView.bounds,
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    window.contentView = contentView
    window.backgroundColor = .clear
    NativeTestApplication.order(window)
    return window
}

@MainActor
func findFidelityWebView(in view: NSView) throws -> WKWebView {
    if let webView = view as? WKWebView { return webView }
    for subview in view.subviews {
        if let webView = try? findFidelityWebView(in: subview) { return webView }
    }
    throw PresentationPreparationError.renderingFailed
}

extension Data {
    mutating func appendLittleEndian(_ value: some FixedWidthInteger) {
        var value = value.littleEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }

    mutating func appendTIFFEntry(tag: UInt16, type: UInt16, count: UInt32, value: UInt32) {
        appendLittleEndian(tag)
        appendLittleEndian(type)
        appendLittleEndian(count)
        appendLittleEndian(value)
    }
}
