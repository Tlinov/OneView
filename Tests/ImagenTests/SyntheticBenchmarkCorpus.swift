import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum SyntheticBenchmarkCorpus {
    struct Result {
        let media: [URL]
        let folderSelection: URL
        let folderFileCount: Int
    }

    private static let folderFileCount = 5000

    static func create(in root: URL) throws -> Result {
        let mediaDirectory = root.appendingPathComponent("Media", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)

        let tiff = mediaDirectory.appendingPathComponent("huge-12000x8000.tiff")
        let gif = mediaDirectory.appendingPathComponent("animated-1600x900.gif")
        let pdf = mediaDirectory.appendingPathComponent("two-page-6000x4000.pdf")
        let psd = mediaDirectory.appendingPathComponent("huge-10000x7000.psd")
        try writeTIFF(to: tiff)
        try writeGIF(to: gif)
        try writePDF(to: pdf)
        try writePSD(to: psd)

        let navigation = root.appendingPathComponent("NavigationFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: navigation, withIntermediateDirectories: true)
        for index in 0 ..< folderFileCount {
            let url = navigation.appendingPathComponent(String(format: "image-%05d.png", index))
            guard FileManager.default.createFile(atPath: url.path, contents: Data()) else {
                throw BenchmarkCorpusError.creationFailed(url)
            }
        }

        return Result(
            media: [tiff, gif, pdf, psd],
            folderSelection: navigation.appendingPathComponent("image-02500.png"),
            folderFileCount: folderFileCount
        )
    }

    private static func writeTIFF(to url: URL) throws {
        let image = try grayscaleImage(width: 12000, height: 8000, value: 112)
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.tiff.identifier as CFString,
            1,
            nil
        ) else { throw BenchmarkCorpusError.creationFailed(url) }
        let properties: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5],
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw BenchmarkCorpusError.creationFailed(url)
        }
    }

    private static func writeGIF(to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.gif.identifier as CFString,
            2,
            nil
        ) else { throw BenchmarkCorpusError.creationFailed(url) }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)
        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.08],
        ]
        for value: UInt8 in [52, 188] {
            try CGImageDestinationAddImage(
                destination,
                rgbImage(width: 1600, height: 900, value: value),
                frameProperties as CFDictionary
            )
        }
        guard CGImageDestinationFinalize(destination) else {
            throw BenchmarkCorpusError.creationFailed(url)
        }
    }

    private static func writePDF(to url: URL) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 6000, height: 4000)
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw BenchmarkCorpusError.creationFailed(url)
        }
        for color in [CGColor(gray: 0.22, alpha: 1), CGColor(gray: 0.74, alpha: 1)] {
            context.beginPDFPage(nil)
            context.setFillColor(color)
            context.fill(mediaBox)
            context.endPDFPage()
        }
        context.closePDF()
    }

    private static func writePSD(to url: URL) throws {
        let width = 10000
        let height = 7000
        let rows = [UInt8(54), 108, 176].map { packBitsRow(width: width, value: $0) }
        var data = Data("8BPS".utf8)
        data.appendBigEndian(UInt16(1))
        data.append(Data(repeating: 0, count: 6))
        data.appendBigEndian(UInt16(3))
        data.appendBigEndian(UInt32(height))
        data.appendBigEndian(UInt32(width))
        data.appendBigEndian(UInt16(8))
        data.appendBigEndian(UInt16(3))
        data.appendBigEndian(UInt32(0))
        data.appendBigEndian(UInt32(0))
        data.appendBigEndian(UInt32(0))
        data.appendBigEndian(UInt16(1))
        for row in rows {
            for _ in 0 ..< height {
                data.appendBigEndian(UInt16(row.count))
            }
        }
        for row in rows {
            for _ in 0 ..< height {
                data.append(row)
            }
        }
        try data.write(to: url, options: .atomic)
    }

    private static func packBitsRow(width: Int, value: UInt8) -> Data {
        var data = Data()
        var remaining = width
        while remaining > 0 {
            let count = min(remaining, 128)
            data.append(UInt8(bitPattern: Int8(1 - count)))
            data.append(value)
            remaining -= count
        }
        return data
    }

    private static func grayscaleImage(width: Int, height: Int, value: UInt8) throws -> CGImage {
        let pixels = Data(repeating: value, count: width * height)
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 8,
                  bytesPerRow: width,
                  space: CGColorSpaceCreateDeviceGray(),
                  bitmapInfo: CGBitmapInfo(rawValue: 0),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              )
        else { throw BenchmarkCorpusError.imageCreationFailed }
        return image
    }

    private static func rgbImage(width: Int, height: Int, value: UInt8) throws -> CGImage {
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw BenchmarkCorpusError.imageCreationFailed }
        let component = CGFloat(value) / 255
        context.setFillColor(CGColor(red: component, green: component, blue: component, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { throw BenchmarkCorpusError.imageCreationFailed }
        return image
    }
}

private extension Data {
    mutating func appendBigEndian(_ value: some FixedWidthInteger) {
        var value = value.bigEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }
}

enum BenchmarkCorpusError: Error {
    case creationFailed(URL)
    case imageCreationFailed
}
