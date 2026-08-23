import CryptoKit
import Foundation
@testable import OneView

struct BenchmarkCorpus {
    let media: [BenchmarkMedia]
    let folderSelection: URL
    let folderFileCount: Int

    init(
        workDirectory: URL,
        externalDirectory: URL?,
        rasterBudget: RasterReleasePerformanceBudget,
        folderBudget: FolderReleasePerformanceBudget
    ) async throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: workDirectory.path) {
            try fileManager.removeItem(at: workDirectory)
        }
        try fileManager.createDirectory(at: workDirectory, withIntermediateDirectories: true)

        let synthetic = try SyntheticBenchmarkCorpus.create(
            in: workDirectory,
            folderFileCount: folderBudget.fileCount,
            detailPixelDimension: rasterBudget.detailPixelDimension
        )
        var media = try synthetic.rasterMedia.map {
            try BenchmarkMedia(url: $0, origin: "synthetic")
        }
        if let externalDirectory {
            let externalURLs = try fileManager.contentsOfDirectory(
                at: externalDirectory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
            let resolver = PresentationResolver()
            var externalMedia: [BenchmarkMedia] = []
            for url in externalURLs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard try await resolver.resolve(url) == .raster else { continue }
                try externalMedia.append(BenchmarkMedia(url: url, origin: "external"))
            }
            media.append(contentsOf: externalMedia)
        }

        self.media = media
        folderSelection = synthetic.folderSelection
        folderFileCount = synthetic.folderFileCount
    }
}

struct BenchmarkMedia {
    let url: URL
    let manifest: BenchmarkFileManifest

    init(url: URL, origin: String) throws {
        self.url = url
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        manifest = try BenchmarkFileManifest(
            name: url.lastPathComponent,
            origin: origin,
            bytes: Int64(values.fileSize ?? 0),
            sha256: Self.sha256(url)
        )
    }

    private static func sha256(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
