import CryptoKit
import Foundation
@testable import OneView
import Testing

struct SyntheticBenchmarkCorpusTests {
    @Test func generatorsAreDeterministicAcrossRuns() throws {
        let first = try generatedDigests()
        let second = try generatedDigests()
        #expect(first == second)
        #expect(first.count == 4)
    }

    @Test func generatedContentCarriesRealEntropy() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let tiff = directory.appendingPathComponent("entropy.tiff")
        try SyntheticBenchmarkCorpus.writeTIFF(to: tiff, width: 256, height: 160)
        let rawBytes = 256 * 160
        let compressedBytes = try #require(
            try tiff.resourceValues(forKeys: [.fileSizeKey]).fileSize
        )
        #expect(compressedBytes > rawBytes / 4)
    }

    @Test func literalPackBitsPSDRemainsDecodable() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let psd = directory.appendingPathComponent("pattern.psd")
        try SyntheticBenchmarkCorpus.writePSD(to: psd, width: 300, height: 200)
        let decoded = try await ImageIORasterDecoder().decode(psd, frameIndex: 0, maxPixelSize: 300)

        #expect(decoded.sourceGeometry == .pixels(CGSize(width: 300, height: 200)))
        #expect(decoded.image.width == 300)
        #expect(decoded.image.height == 200)
    }

    @Test func animatedGIFKeepsBothPatternedFrames() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let gif = directory.appendingPathComponent("pattern.gif")
        try SyntheticBenchmarkCorpus.writeGIF(to: gif, width: 200, height: 120)
        let decoded = try await ImageIORasterDecoder().decode(gif, frameIndex: 1, maxPixelSize: 200)

        #expect(decoded.frameCount == 2)
        #expect(decoded.isAnimated)
    }

    @Test func sharedQuickLookFixtureResolvesToTheSystemPresentation() async throws {
        let fixture = try #require(Bundle.module.url(
            forResource: "system-preview",
            withExtension: "rtf",
            subdirectory: "Fixtures"
        ))

        #expect(try await PresentationResolver().resolve(fixture) == .systemPreview)
        #expect(try Data(contentsOf: fixture).starts(with: Data(#"{\rtf1"#.utf8)))
    }

    private func generatedDigests() throws -> [String] {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let tiff = directory.appendingPathComponent("sample.tiff")
        let gif = directory.appendingPathComponent("sample.gif")
        let psd = directory.appendingPathComponent("sample.psd")
        let webLocation = directory.appendingPathComponent("sample.webloc")
        try SyntheticBenchmarkCorpus.writeTIFF(to: tiff, width: 320, height: 200)
        try SyntheticBenchmarkCorpus.writeGIF(to: gif, width: 200, height: 120)
        try SyntheticBenchmarkCorpus.writePSD(to: psd, width: 240, height: 160)
        try SyntheticBenchmarkCorpus.writeWebLocation(to: webLocation)
        return try [tiff, gif, psd, webLocation].map { url in
            let digest = try SHA256.hash(data: Data(contentsOf: url))
            return digest.map { String(format: "%02x", $0) }.joined()
        }
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-corpus-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
