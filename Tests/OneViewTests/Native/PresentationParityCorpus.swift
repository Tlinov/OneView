import CoreGraphics
import Foundation
import ImageIO
@testable import OneView
import Testing
import UniformTypeIdentifiers

struct PresentationParityFixture: Equatable {
    let family: PresentationParityFamily
    let url: URL
}

struct PresentationParityCorpus {
    let directory: URL
    let fixtures: [PresentationParityFixture]

    init() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "oneview-presentation-parity-\(UUID().uuidString)",
            isDirectory: true
        )
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            fixtures = try Self.makeFixtures(in: directory)
            self.directory = directory
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    var contentHash: String {
        get throws { try BenchmarkCorpusIdentity.hash(files: fixtures.map(\.url)) }
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    private static func makeFixtures(in directory: URL) throws -> [PresentationParityFixture] {
        let raster = directory.appendingPathComponent("still-raster.png")
        try Self.writeRaster(to: raster)
        let pdf = directory.appendingPathComponent("selectable-document.pdf")
        try SyntheticBenchmarkCorpus.writePDF(to: pdf, width: 640, height: 480)
        let svg = directory.appendingPathComponent("live-vector.svg")
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="640" height="480" viewBox="0 0 640 480">
              <defs>
                <linearGradient id="g">
                  <stop stop-color="#0A84FF"/>
                  <stop offset="1" stop-color="#BF5AF2"/>
                </linearGradient>
              </defs>
              <rect width="640" height="480" fill="url(#g)"/>
              <text x="320" y="250" text-anchor="middle" font-size="44" fill="white">OneView</text>
            </svg>
            """.utf8
        ).write(to: svg, options: .atomic)
        let video = directory.appendingPathComponent("continuous-video.mov")
        let bundledVideo = try #require(Bundle.module.url(
            forResource: "video-playback",
            withExtension: "mov",
            subdirectory: "Fixtures"
        ))
        try FileManager.default.copyItem(at: bundledVideo, to: video)
        let text = directory.appendingPathComponent("editable-source.md")
        try Data("# Every format. One view.\n\nExact source remains text.\n".utf8)
            .write(to: text, options: .atomic)
        let systemPreview = directory.appendingPathComponent("system-document.rtf")
        let systemPreviewFixture = try #require(Bundle.module.url(
            forResource: "system-preview",
            withExtension: "rtf",
            subdirectory: "Fixtures"
        ))
        try FileManager.default.copyItem(at: systemPreviewFixture, to: systemPreview)

        return [
            PresentationParityFixture(family: .raster, url: raster),
            PresentationParityFixture(family: .pdf, url: pdf),
            PresentationParityFixture(family: .svg, url: svg),
            PresentationParityFixture(family: .video, url: video),
            PresentationParityFixture(family: .text, url: text),
            PresentationParityFixture(family: .systemPreview, url: systemPreview),
        ]
    }

    private static func writeRaster(to url: URL) throws {
        guard let context = CGContext(
            data: nil,
            width: 1024,
            height: 768,
            bitsPerComponent: 8,
            bytesPerRow: 1024 * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw PresentationParityIntegrationError.fixtureCreation(url)
        }
        context.setFillColor(CGColor(red: 0.04, green: 0.52, blue: 0.98, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1024, height: 768))
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL,
                  UTType.png.identifier as CFString,
                  1,
                  nil
              )
        else {
            throw PresentationParityIntegrationError.fixtureCreation(url)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw PresentationParityIntegrationError.fixtureCreation(url)
        }
    }
}
