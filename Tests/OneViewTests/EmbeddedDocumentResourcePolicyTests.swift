import Foundation
@testable import OneView
import Testing

struct EmbeddedDocumentResourcePolicyTests {
    @Test("SVG and text documents expose only their authored subordinate capabilities")
    func separatesEmbeddedCapabilities() throws {
        #expect(try EmbeddedDocumentResourcePolicy.svg.mimeType(forFileName: "image.webp") == "image/webp")
        #expect(try EmbeddedDocumentResourcePolicy.svg.mimeType(forFileName: "style.css") == "text/css")
        #expect(try EmbeddedDocumentResourcePolicy.svg.mimeType(forFileName: "font.woff2") == "font/woff2")
        #expect(throws: URLError.self) {
            try EmbeddedDocumentResourcePolicy.svg.mimeType(forFileName: "movie.mp4")
        }

        #expect(try EmbeddedDocumentResourcePolicy.textDocument.mimeType(forFileName: "movie.mp4") == "video/mp4")
        #expect(try EmbeddedDocumentResourcePolicy.textDocument.mimeType(forFileName: "sound.mp3") == "audio/mpeg")
        #expect(try EmbeddedDocumentResourcePolicy.textDocument.mimeType(forFileName: "page.pdf") == "application/pdf")
        #expect(throws: URLError.self) {
            try EmbeddedDocumentResourcePolicy.textDocument.mimeType(forFileName: "style.css")
        }
    }

    @Test("Package directories are excluded from both resource capabilities")
    func excludesPackageDirectories() {
        for component in ["Sibling.app", "Renderer.bundle", "Plugin.framework"] {
            #expect(!EmbeddedDocumentResourcePolicy.svg.admitsDirectoryComponent(component))
            #expect(!EmbeddedDocumentResourcePolicy.textDocument.admitsDirectoryComponent(component))
        }
        #expect(EmbeddedDocumentResourcePolicy.svg.admitsDirectoryComponent("assets"))
    }
}
