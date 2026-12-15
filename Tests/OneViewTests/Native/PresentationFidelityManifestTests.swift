import CryptoKit
import Foundation
import Testing

struct PresentationFidelityManifestTests {
    @Test func versionedManifestOwnsEveryRequiredAxisAndExactFixture() throws {
        let corpus = try PresentationFidelityCorpus.load()

        #expect(corpus.schemaVersion == 1)
        #expect(corpus.corpusVersion == "1.0.1")
        #expect(corpus.runnerVersion == 1)
        #expect(corpus.families.map(\.id) == ["raster", "pdf", "svg", "video", "text"])
        #expect(corpus.axisKeys.count == 48)
        #expect(corpus.evidenceSelectors.count == 24)
    }

    @Test func missingAxisAndUnknownFieldAreRejected() throws {
        let source = try Data(contentsOf: PresentationFidelityCorpus.defaultURL)
        var root = try #require(JSONSerialization.jsonObject(with: source) as? [String: Any])
        var families = try #require(root["families"] as? [[String: Any]])
        var raster = families[0]
        var axes = try #require(raster["axes"] as? [[String: Any]])
        axes.removeFirst()
        raster["axes"] = axes
        families[0] = raster
        root["families"] = families
        let missing = try temporaryManifest(root)
        defer { try? FileManager.default.removeItem(at: missing) }

        #expect(throws: PresentationFidelityCorpusError.axisSet("raster")) {
            _ = try PresentationFidelityCorpus.load(from: missing)
        }

        root["retiredChecklist"] = true
        let unknown = try temporaryManifest(root)
        defer { try? FileManager.default.removeItem(at: unknown) }
        #expect(throws: PresentationFidelityCorpusError.shape) {
            _ = try PresentationFidelityCorpus.load(from: unknown)
        }
    }

    @Test func changedBundleFixtureIsRejectedByItsPinnedHash() throws {
        let source = try Data(contentsOf: PresentationFidelityCorpus.defaultURL)
        var root = try #require(JSONSerialization.jsonObject(with: source) as? [String: Any])
        var families = try #require(root["families"] as? [[String: Any]])
        var video = families[3]
        var axes = try #require(video["axes"] as? [[String: Any]])
        axes[0]["fixture"] = "bundle:video-fidelity-sdr-vfr-rotated-captioned.mov#" +
            String(repeating: "0", count: 64)
        video["axes"] = axes
        families[3] = video
        root["families"] = families
        let changed = try temporaryManifest(root)
        defer { try? FileManager.default.removeItem(at: changed) }

        #expect(throws: PresentationFidelityCorpusError.fixtureHash("video.sdr")) {
            _ = try PresentationFidelityCorpus.load(from: changed)
        }
    }

    @Test func binaryFixtureRequiresItsGeneratorSourceAndLicenseReceipt() throws {
        let source = try Data(contentsOf: PresentationFidelityCorpus.defaultURL)
        var root = try #require(JSONSerialization.jsonObject(with: source) as? [String: Any])
        var fixtures = try #require(root["binaryFixtures"] as? [[String: Any]])
        fixtures[0]["license"] = "unknown"
        root["binaryFixtures"] = fixtures
        let changed = try temporaryManifest(root)
        defer { try? FileManager.default.removeItem(at: changed) }

        #expect(throws: PresentationFidelityCorpusError.binaryFixture(
            "raster-fidelity-animated.webp"
        )) {
            _ = try PresentationFidelityCorpus.load(from: changed)
        }
    }

    @Test func licenseReceiptResolvesFromTheManifestRepositoryInsteadOfProcessCWD() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-fidelity-root-\(UUID().uuidString)", isDirectory: true)
        let benchmarks = root.appendingPathComponent("Benchmarks", isDirectory: true)
        try FileManager.default.createDirectory(at: benchmarks, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let license = Data("Temporary repository-owned CC0 receipt.\n".utf8)
        try license.write(to: benchmarks.appendingPathComponent(
            "PresentationFidelityFixtures.LICENSE"
        ))
        let source = try Data(contentsOf: PresentationFidelityCorpus.defaultURL)
        var manifest = try #require(JSONSerialization.jsonObject(with: source) as? [String: Any])
        var fixtures = try #require(manifest["binaryFixtures"] as? [[String: Any]])
        let licenseHash = SHA256.hash(data: license).map { String(format: "%02x", $0) }.joined()
        for index in fixtures.indices {
            fixtures[index]["licenseReceiptSHA256"] = licenseHash
        }
        manifest["binaryFixtures"] = fixtures
        let manifestURL = benchmarks.appendingPathComponent("PresentationFidelityCorpus.json")
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
            .write(to: manifestURL)

        let corpus = try PresentationFidelityCorpus.load(from: manifestURL)

        #expect(corpus.sourceURL == manifestURL.standardizedFileURL)
    }

    private func temporaryManifest(_ object: [String: Any]) throws -> URL {
        let url = PresentationFidelityCorpus.defaultURL.deletingLastPathComponent()
            .appendingPathComponent("oneview-fidelity-manifest-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            .write(to: url, options: .atomic)
        return url
    }
}
