import Foundation
import ImageIO
@testable import OneView
import Testing
import UniformTypeIdentifiers

struct PresentationResolverTests {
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

        #expect(try await PresentationResolver().resolve(fixture.url) == .systemPreview)
    }

    @Test func aCorruptImageHintFallsThroughToTheSystemPresentation() async throws {
        let fixture = try ResolverFixture(name: "broken.png", data: Data("not an image".utf8))
        defer { fixture.cleanUp() }

        #expect(try await PresentationResolver().resolve(fixture.url) == .systemPreview)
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
