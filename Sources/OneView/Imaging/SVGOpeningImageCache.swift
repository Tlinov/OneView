import Foundation
import ImageIO

/// Keeps the first painted frame of self-contained drawings across viewer launches.
/// The digest names the exact SVG bytes. Original vectors always own refinement.
actor SVGOpeningImageCache {
    static let shared = SVGOpeningImageCache(
        directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.oneview.viewer/SVGOpeningImages-v1", isDirectory: true)
    )
    static let maximumDimension = 2048
    private static let maximumFileBytes = 20 * 1024 * 1024
    private let directory: URL
    private let capacity: Int

    init(directory: URL, capacity: Int = 96 * 1024 * 1024) {
        self.directory = directory
        self.capacity = capacity
    }

    func image(for key: String) -> CGImage? {
        let file = directory.appendingPathComponent(key).appendingPathExtension("png")
        guard let values = try? file.resourceValues(forKeys: [.fileSizeKey]),
              let bytes = values.fileSize, bytes > 0, bytes <= Self.maximumFileBytes,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1 ... Self.maximumDimension).contains(width), (1 ... Self.maximumDimension).contains(height),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary)
        else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return image
    }

    @discardableResult
    func store(_ encodedPNG: String, for key: String) -> CGImage? {
        let prefix = "data:image/png;base64,"
        guard encodedPNG.hasPrefix(prefix), encodedPNG.utf8.count <= Self.maximumFileBytes * 4 / 3 + prefix.count,
              let data = Data(base64Encoded: String(encodedPNG.dropFirst(prefix.count))),
              data.count <= Self.maximumFileBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        if data.count <= capacity { try? persist(data, for: key) }
        return image
    }

    private func persist(_ data: Data, for key: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent(key).appendingPathExtension("png"), options: .atomic)
        try trim()
    }

    private struct Entry {
        let url: URL
        let size: Int
        let lastUse: Date
    }

    private func trim() throws {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        ).compactMap { url -> Entry? in
            guard url.pathExtension == "png", let values = try? url.resourceValues(forKeys: keys),
                  let size = values.fileSize, let date = values.contentModificationDate else { return nil }
            return Entry(url: url, size: size, lastUse: date)
        }
        var bytes = files.reduce(0) { $0 + $1.size }
        guard bytes > capacity else { return }
        for entry in files.sorted(by: { $0.lastUse < $1.lastUse }) {
            try FileManager.default.removeItem(at: entry.url)
            bytes -= entry.size
            if bytes <= capacity { break }
        }
    }
}
