import CoreGraphics
import CryptoKit
import Foundation
@testable import OneView
import Testing

struct SVGPreparedSourceTests {
    @Test func capturesAuthoredRuntimeCapabilitiesDuringTheSingleSourceParse() throws {
        let active = try fixture(
            name: "active.svg",
            source: """
            <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"
                 width="120" height="80">
              <a xlink:href="#target"><rect tabindex="0" onclick="activate()" width="10" height="10"/></a>
              <foreignObject x="20" width="20" height="20"/>
              <animate attributeName="opacity" values="0;1" dur="1s"/>
              <script>function activate() {}</script>
            </svg>
            """
        )
        let passive = try fixture(
            name: "passive.svg",
            source: #"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"/>"#
        )
        defer {
            active.cleanUp()
            passive.cleanUp()
        }

        let activeSource = try SVGPreparedSourceLoader.loadSynchronously(active.url)
        let passiveSource = try SVGPreparedSourceLoader.loadSynchronously(passive.url)

        #expect(activeSource.hasAuthoredScript)
        #expect(activeSource.hasDeclarativeAnimation)
        #expect(activeSource.hasAuthoredInteraction)
        #expect(!activeSource.canReuseWebView)
        #expect(!passiveSource.hasAuthoredScript)
        #expect(!passiveSource.hasDeclarativeAnimation)
        #expect(!passiveSource.hasAuthoredInteraction)
        #expect(passiveSource.canReuseWebView)
    }

    @Test func resolvesIntrinsicGeometryFromCSSUnitsAndViewBox() throws {
        let physical = try fixture(
            name: "physical.svg",
            source: """
            <svg xmlns="http://www.w3.org/2000/svg" width="2in" height="25.4mm"/>
            """
        )
        defer { physical.cleanUp() }
        #expect(
            try SVGPreparedSourceLoader.loadSynchronously(physical.url).sourceGeometry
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
            try SVGPreparedSourceLoader.loadSynchronously(viewBoxOnly.url).sourceGeometry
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
            try SVGPreparedSourceLoader.loadSynchronously(oneAxis.url).sourceGeometry
                == .points(CGSize(width: 320, height: 180))
        )
    }

    @Test func onlyStaticSelfContainedFilterDrawingsUseAnOpeningImage() throws {
        let filter = #"<defs><filter id="noise"><feTurbulence baseFrequency=".3"/></filter></defs>"#
        let shape = #"<path filter="url(#noise)" style="mix-blend-mode:soft-light" d="M0 0h10v10Z"/>"#
        func eligible(_ contents: String, width: Int = 900) throws -> Bool {
            let document = try fixture(
                name: "drawing.svg",
                source: #"<svg xmlns="http://www.w3.org/2000/svg" width="\#(width)" height="600">\#(contents)</svg>"#
            )
            defer { document.cleanUp() }
            return try SVGPreparedSourceLoader.loadSynchronously(document.url).usesOpeningImage
        }
        #expect(try eligible(filter + shape))
        #expect(try !eligible(filter + shape, width: 100))
        #expect(try !eligible(shape))
        for addition in [
            #"<use href="sibling.svg#shape"/>"#, #"<rect fill="url(sibling.svg#paint)"/>"#,
            #"<rect onload="void 0"/>"#, "<script>void 0</script>",
            #"<animate attributeName="x" to="5" dur="2s"/>"#,
            "<style>rect:hover { opacity: .5 }</style>", #"<g systemLanguage="en"/>"#,
            #"<text font-size="12">label</text>"#,
        ] {
            #expect(try !eligible(filter + addition))
        }
    }

    @Test func onlySelfContainedDrawingsCanReuseADocumentView() throws {
        let contents = ##"""
        <defs>
          <linearGradient id="paint"><stop stop-color="#64d2ff"/></linearGradient>
          <filter id="soft"><feGaussianBlur stdDeviation="3"/></filter>
        </defs>
        <circle fill="url(#paint)" filter="url(#soft)" r="6"/>
        <text font-family="-apple-system" font-size="48" text-anchor="middle"><tspan>Пример</tspan></text>
        """##
        func eligible(_ addition: String, prologue: String = "") throws -> Bool {
            let document = try fixture(
                name: "drawing.svg",
                source: prologue + #"<svg xmlns="http://www.w3.org/2000/svg">\#(contents)\#(addition)</svg>"#
            )
            defer { document.cleanUp() }
            return try SVGPreparedSourceLoader.loadSynchronously(document.url).canReuseWebView
        }
        #expect(try eligible(""))
        #expect(try eligible("", prologue: #"<?xml version="1.0" encoding="UTF-8"?>"#))
        for extra in [
            #"<use href="other.svg#shape"/>"#, #"<rect fill="url(../palette.svg#paint)"/>"#,
            #"<image href="photo.png"/>"#, #"<rect style="fill:red"/>"#, "<script>void 0</script>",
            #"<text onmouseover="run()"/>"#, #"<animate attributeName="r" to="8" dur="1s"/>"#,
            "<foreignObject/>", "<style>text { fill:red }</style>", "<filter><feTurbulence/></filter>",
            #"<g xmlns="urn:other"/>"#, #"<x:rect xmlns:x="urn:other"/>"#,
            #"<g xmlns:xlink="urn:other"/>"#, #"<g xml:base="other.svg"/>"#,
        ] {
            #expect(try !eligible(extra))
        }
        for prologue in [
            "<!DOCTYPE svg>", #"<?xml-stylesheet href="other.css" type="text/css"?>"#,
            #"<?xml version="1.0" encoding="ISO-8859-1"?>"#,
        ] {
            #expect(try !eligible("", prologue: prologue))
        }
    }

    @Test func largeOrWideEncodedDocumentsKeepTheSchemeLoader() throws {
        let source = #"<svg xmlns="http://www.w3.org/2000/svg"/>"#
        let padding = String(repeating: " ", count: 256 * 1024 - source.utf8.count)
        let document = try fixture(name: "boundary.svg", source: source + padding)
        defer { document.cleanUp() }
        #expect(try SVGPreparedSourceLoader.loadSynchronously(document.url).canReuseWebView)
        try Data((source + padding + " ").utf8).write(to: document.url, options: .atomic)
        #expect(try !SVGPreparedSourceLoader.loadSynchronously(document.url).canReuseWebView)
        let wide = try #require(source.data(using: .utf16))
        try wide.write(to: document.url, options: .atomic)
        #expect(try !SVGPreparedSourceLoader.loadSynchronously(document.url).canReuseWebView)
    }

    @Test func rejectsAnotherXMLRootEvenWhenTheExtensionLooksLikeSVG() throws {
        let fixture = try fixture(name: "not-svg.svg", source: "<html><body>text</body></html>")
        defer { fixture.cleanUp() }

        #expect(throws: PresentationPreparationError.self) {
            _ = try SVGPreparedSourceLoader.loadSynchronously(fixture.url)
        }
    }

    @Test func capturesExactBytesAndTheirStableFilesystemIdentityTogether() async throws {
        let source = """
        <svg xmlns="http://www.w3.org/2000/svg" width="120" height="80">
          <rect id="original" width="120" height="80"/>
        </svg>
        """
        let fixture = try fixture(name: "identity.svg", source: source)
        defer { fixture.cleanUp() }

        let document = try SVGPreparedSourceLoader.loadSynchronously(fixture.url)
        let capturedFingerprint = document.sourceFingerprint
        let expectedHash = SHA256.hash(data: Data(source.utf8))
            .map { String(format: "%02x", $0) }
            .joined()

        try await Task.sleep(for: .milliseconds(10))
        try Data(source.replacingOccurrences(of: "original", with: "replaced").utf8)
            .write(to: fixture.url, options: .atomic)

        #expect(document.sourceData == Data(source.utf8))
        #expect(document.contentHash == expectedHash)
        #expect(document.contentHash.count == 64)
        #expect(document.sourceFingerprint == capturedFingerprint)
        #expect(FileContentFingerprint.make(for: fixture.url) != capturedFingerprint)
    }

    @Test func asyncLoadReAdmitsBothGrowthAndShrinkBeforeItsSecondAttempt() async throws {
        try await assertRetry(
            initial: #"<svg xmlns="http://www.w3.org/2000/svg" width="8"/>"#,
            replacement: #"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"/>"#
        )
        try await assertRetry(
            initial: #"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"/>"#,
            replacement: #"<svg xmlns="http://www.w3.org/2000/svg" width="8"/>"#
        )
    }

    @Test func aSecondSVGIdentityChangeHasAnExplicitOutcome() async throws {
        let initial = #"<svg xmlns="http://www.w3.org/2000/svg" width="8"/>"#
        let fixture = try fixture(name: "unstable.svg", source: initial)
        defer { fixture.cleanUp() }
        let reader = AlwaysChangingSVGSourceReader()
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024,
            maximumTransientBytes: 1024
        )

        await #expect(throws: PresentationPreparationError.sourceChangedDuringPreparation) {
            _ = try await SVGPreparedSourceLoader.load(
                fixture.url,
                admissionPolicy: .init(maximumSVGBytes: 1024, maximumTextBytes: 1024),
                memoryBudget: budget,
                readSource: { url, expectedBytes, maximumBytes in
                    await reader.read(
                        url,
                        expectedBytes: expectedBytes,
                        maximumBytes: maximumBytes
                    )
                }
            )
        }

        #expect(await reader.attempts == 2)
        #expect(await budget.snapshot().reservedBytes == 0)
    }

    private func assertRetry(initial: String, replacement: String) async throws {
        let fixture = try fixture(name: "resized.svg", source: initial)
        defer { fixture.cleanUp() }
        let reader = ResizingSVGSourceReader(replacement: Data(replacement.utf8))
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024,
            maximumTransientBytes: 1024
        )

        let source = try await SVGPreparedSourceLoader.load(
            fixture.url,
            admissionPolicy: .init(maximumSVGBytes: 1024, maximumTextBytes: 1024),
            memoryBudget: budget,
            readSource: { url, expectedBytes, maximumBytes in
                try await reader.read(
                    url,
                    expectedBytes: expectedBytes,
                    maximumBytes: maximumBytes
                )
            }
        )

        #expect(source.sourceData == Data(replacement.utf8))
        #expect(await reader.expectedSizes == [initial.utf8.count, replacement.utf8.count])
        #expect(await budget.snapshot().reservedBytes == 0)
    }

    private func fixture(name: String, source: String) throws -> SVGFixture {
        try SVGFixture(name: name, source: source)
    }
}

private actor AlwaysChangingSVGSourceReader {
    private(set) var attempts = 0

    func read(
        _: URL,
        expectedBytes _: Int,
        maximumBytes _: Int
    ) -> StableFileContentRead {
        attempts += 1
        return .changed
    }
}

private actor ResizingSVGSourceReader {
    private let replacement: Data
    private var attempt = 0
    private(set) var expectedSizes: [Int] = []

    init(replacement: Data) {
        self.replacement = replacement
    }

    func read(
        _ url: URL,
        expectedBytes: Int,
        maximumBytes: Int
    ) throws -> StableFileContentRead {
        expectedSizes.append(expectedBytes)
        attempt += 1
        if attempt == 1 {
            try replacement.write(to: url, options: .atomic)
            return .changed
        }
        return try StableFileContentReader.readAttempt(
            url,
            expectedBytes: expectedBytes,
            maximumBytes: maximumBytes
        )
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
