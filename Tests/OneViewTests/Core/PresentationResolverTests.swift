import Foundation
import ImageIO
@testable import OneView
import Testing
import UniformTypeIdentifiers

struct PresentationResolverTests {
    @Test func longSVGPrologueIsReadUntilTheFirstRealElementWithinBudget() async throws {
        let comment = "<!-- <svg/> " + String(repeating: "A", count: 5000) + "-->"
        let svg = try ResolverFixture(
            name: "long.SVG", data: Data((comment + "<svg width='24' height='24'/>").utf8)
        )
        let other = try ResolverFixture(
            name: "other.svg", data: Data((comment + "<html><svg/></html>").utf8)
        )
        defer { svg.cleanUp(); other.cleanUp() }
        #expect(try await PresentationResolver().resolve(svg.url) == .svg)
        #expect(try await PresentationResolver().resolve(other.url) == .systemPreview)
        #expect(try SVGSourceSniffer.recognizes(svg.url))
        #expect(try !SVGSourceSniffer.recognizes(svg.url, maximumCount: 4096))
    }

    @Test func realSVGSignatureOwnsRuntimeClassificationEvenUnderAWrongExtension() async throws {
        let fixture = try ResolverFixture(
            name: "misnamed.png",
            data: Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"/>".utf8)
        )
        defer { fixture.cleanUp() }

        #expect(try await PresentationResolver().resolve(fixture.url) == .svg)
    }

    @Test func runtimeEvidenceSelectsRasterTextAndSVGOwners() async throws {
        let resolver = PresentationResolver()
        let png = try ResolverFixture(name: "image.data", data: Self.pngData())
        let markdown = try ResolverFixture(name: "readme.md", data: Data("# OneView".utf8))
        let svg = try ResolverFixture(
            name: "vector.data",
            data: Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)
        )
        defer {
            png.cleanUp()
            markdown.cleanUp()
            svg.cleanUp()
        }

        #expect(try await resolver.resolve(png.url) == .raster)
        #expect(try await resolver.resolve(markdown.url) == .text(.markdown))
        #expect(try await resolver.resolve(svg.url) == .svg)
    }

    @Test func PDFSignatureResolvesWhenTheExtensionHasNoUsefulHint() async throws {
        let fixture = try ResolverFixture(name: "document.data", data: Data("%PDF-1.7\n".utf8))
        defer { fixture.cleanUp() }

        #expect(try await PresentationResolver().resolve(fixture.url) == .pdf)
    }

    @Test func SVGTextInsideACommentCannotClaimAnotherXMLDocument() async throws {
        let fixture = try ResolverFixture(
            name: "commented.data",
            data: Data("<!-- <svg/> --><html><body/></html>".utf8)
        )
        defer { fixture.cleanUp() }

        #expect(try await PresentationResolver().resolve(fixture.url) == .text(.source(.plain)))
    }

    @Test func aCorruptImageHintFallsThroughToTheSystemPresentation() async throws {
        let fixture = try ResolverFixture(name: "broken.png", data: Data("not an image".utf8))
        defer { fixture.cleanUp() }

        #expect(try await PresentationResolver().resolve(fixture.url) == .systemPreview)
    }

    @Test func declaredTextRequiresReversibleByteEvidence() async throws {
        let binary = try ResolverFixture(
            name: "binary.txt",
            data: Data([0x00, 0x01, 0x02, 0x03, 0x7F, 0x80])
        )
        let cp1251Source = "Привет, OneView\n"
        let cp1251 = try ResolverFixture(
            name: "archive.txt",
            data: #require(cp1251Source.data(using: .windowsCP1251))
        )
        var utf16Data = Data([0xFF, 0xFE])
        try utf16Data.append(#require("OneView".data(using: .utf16LittleEndian)))
        let utf16 = try ResolverFixture(name: "unicode.txt", data: utf16Data)
        defer {
            binary.cleanUp()
            cp1251.cleanUp()
            utf16.cleanUp()
        }

        let resolver = PresentationResolver()
        #expect(try await resolver.resolve(binary.url) == .systemPreview)
        #expect(try await resolver.resolve(cp1251.url) == .text(.source(.plain)))
        #expect(try await resolver.resolve(utf16.url) == .text(.source(.plain)))
    }

    @Test func extensionlessTextUsesReversibleDecodingAndKeepsBinaryOrRichTextInQuickLook() async throws {
        let source = "A note with several lines\r\n"
        let bytes = try #require(source.data(using: .utf16LittleEndian))
        let plain = try ResolverFixture(name: "README", data: bytes)
        let binary = try ResolverFixture(name: "data.unknown", data: Data([0, 1, 2, 3, 4]))
        let rich = try ResolverFixture(name: "rich.unknown", data: Data(#"{\rtf1 Reading}"#.utf8))
        defer { plain.cleanUp(); binary.cleanUp(); rich.cleanUp() }
        let resolver = PresentationResolver()
        #expect(try await resolver.resolve(plain.url) == .text(.source(.plain)))
        #expect(try await resolver.resolve(binary.url) == .systemPreview)
        #expect(try await resolver.resolve(rich.url) == .systemPreview)
        let loaded = try await TextDocumentLoader.loadDocument(plain.url)
        #expect(try loaded.fileSnapshot.encoding.encode(loaded.source) == bytes)
        #expect(loaded.source == source)
    }

    @Test func truncatedUTF8PrefixStillCarriesTextEvidence() async throws {
        var data = Data(repeating: 0x61, count: 4095)
        data.append(contentsOf: "€ continues".utf8)
        let fixture = try ResolverFixture(name: "long.txt", data: data)
        defer { fixture.cleanUp() }

        #expect(try await PresentationResolver().resolve(fixture.url) == .text(.source(.plain)))
    }

    @Test func vectorExtensionsRemainHintsUntilTheirSignaturesAgree() async throws {
        let svg = try ResolverFixture(name: "broken.svg", data: Self.pngData())
        let pdf = try ResolverFixture(name: "broken.pdf", data: Self.pngData())
        defer {
            svg.cleanUp()
            pdf.cleanUp()
        }

        #expect(try await PresentationResolver().resolve(svg.url) == .systemPreview)
        #expect(try await PresentationResolver().resolve(pdf.url) == .systemPreview)
    }

    private static func pngData() throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ))
        let context = try #require(CGContext(
            data: nil,
            width: 2,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        try CGImageDestinationAddImage(destination, #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

private struct ResolverFixture {
    let directory: URL
    let url: URL

    init(name: String, data: Data) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-resolver-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent(name)
        try data.write(to: url)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}
