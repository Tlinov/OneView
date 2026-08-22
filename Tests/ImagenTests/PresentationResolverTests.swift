import Foundation
@testable import Imagen
import Testing

struct PresentationResolverTests {
    @Test func realSVGSignatureOwnsRuntimeClassificationEvenUnderAWrongExtension() async throws {
        let fixture = try ResolverFixture(
            name: "misnamed.png",
            data: Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"/>".utf8)
        )
        defer { fixture.cleanUp() }

        #expect(try await PresentationResolver().resolve(fixture.url) == .svg)
    }

    @Test func knownFamiliesResolveWithoutDecoderFallback() async throws {
        let resolver = PresentationResolver()
        #expect(try await resolver.resolve(URL(fileURLWithPath: "/tmp/image.png")) == .raster)
        #expect(try await resolver.resolve(URL(fileURLWithPath: "/tmp/movie.mov")) == .video)
        #expect(
            try await resolver.resolve(URL(fileURLWithPath: "/tmp/readme.md"))
                == .text(.markdown)
        )
        #expect(try await resolver.resolve(URL(fileURLWithPath: "/tmp/vector.svg")) == .svg)
    }

    @Test func PDFSignatureResolvesWhenTheExtensionHasNoUsefulHint() async throws {
        let fixture = try ResolverFixture(name: "document.data", data: Data("%PDF-1.7\n".utf8))
        defer { fixture.cleanUp() }

        #expect(try await PresentationResolver().resolve(fixture.url) == .raster)
    }

    @Test func SVGTextInsideACommentCannotClaimAnotherXMLDocument() async throws {
        let fixture = try ResolverFixture(
            name: "commented.data",
            data: Data("<!-- <svg/> --><html><body/></html>".utf8)
        )
        defer { fixture.cleanUp() }

        await #expect(throws: ImageDecodingError.unsupported) {
            _ = try await PresentationResolver().resolve(fixture.url)
        }
    }
}

private struct ResolverFixture {
    let directory: URL
    let url: URL

    init(name: String, data: Data) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("imagen-resolver-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent(name)
        try data.write(to: url)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}
