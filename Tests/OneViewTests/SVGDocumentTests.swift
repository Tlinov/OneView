import CoreGraphics
import Foundation
@testable import OneView
import Testing

struct SVGDocumentTests {
    @Test func resolvesIntrinsicGeometryFromCSSUnitsAndViewBox() throws {
        let physical = try fixture(
            name: "physical.svg",
            source: """
            <svg xmlns="http://www.w3.org/2000/svg" width="2in" height="25.4mm"/>
            """
        )
        defer { physical.cleanUp() }
        #expect(
            try SVGDocumentLoader.loadSynchronously(physical.url).sourceGeometry
                == .points(CGSize(width: 192, height: 96))
        )

        let viewBoxOnly = try fixture(
            name: "viewbox.vector",
            source: """
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 360"/>
            """
        )
        defer { viewBoxOnly.cleanUp() }
        #expect(
            try SVGDocumentLoader.loadSynchronously(viewBoxOnly.url).sourceGeometry
                == .points(CGSize(width: 640, height: 360))
        )

        let oneAxis = try fixture(
            name: "one-axis.svg",
            source: """
            <svg xmlns="http://www.w3.org/2000/svg" width="320" viewBox="0 0 16 9"/>
            """
        )
        defer { oneAxis.cleanUp() }
        #expect(
            try SVGDocumentLoader.loadSynchronously(oneAxis.url).sourceGeometry
                == .points(CGSize(width: 320, height: 180))
        )
    }

    @Test func rejectsAnotherXMLRootEvenWhenTheExtensionLooksLikeSVG() throws {
        let fixture = try fixture(name: "not-svg.svg", source: "<html><body>text</body></html>")
        defer { fixture.cleanUp() }

        #expect(throws: PresentationPreparationError.self) {
            _ = try SVGDocumentLoader.loadSynchronously(fixture.url)
        }
    }

    private func fixture(name: String, source: String) throws -> SVGFixture {
        try SVGFixture(name: name, source: source)
    }
}

private struct SVGFixture {
    let directory: URL
    let url: URL

    init(name: String, source: String) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-svg-document-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent(name)
        try Data(source.utf8).write(to: url)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}
