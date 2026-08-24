import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum SyntheticBenchmarkCorpus {
    struct Result {
        let rasterMedia: [URL]
        let folderSelection: URL
        let folderFileCount: Int
    }

    static func create(
        in root: URL,
        folderFileCount: Int,
        detailPixelDimension: Int
    ) throws -> Result {
        let mediaDirectory = root.appendingPathComponent("Media", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)

        let detailHeight = max(detailPixelDimension * 2 / 3, 1)
        let tiff = mediaDirectory.appendingPathComponent(
            "huge-\(detailPixelDimension)x\(detailHeight).tiff"
        )
        let gif = mediaDirectory.appendingPathComponent("animated-1600x900.gif")
        let psd = mediaDirectory.appendingPathComponent("huge-10000x7000.psd")
        try writeTIFF(to: tiff, width: detailPixelDimension, height: detailHeight)
        try writeGIF(to: gif)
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
            rasterMedia: [tiff, gif, psd],
            folderSelection: navigation.appendingPathComponent(
                String(format: "image-%05d.png", folderFileCount / 2)
            ),
            folderFileCount: folderFileCount
        )
    }

    static func writeTIFF(to url: URL, width: Int, height: Int) throws {
        let image = try grayscaleImage(width: width, height: height, seed: 0x1A6E_5EED_0001)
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

    static func writeGIF(to url: URL, width: Int = 1600, height: Int = 900) throws {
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
        for seed: UInt64 in [0x1A6E_5EED_0002, 0x1A6E_5EED_0003] {
            try CGImageDestinationAddImage(
                destination,
                rgbImage(width: width, height: height, seed: seed),
                frameProperties as CFDictionary
            )
        }
        guard CGImageDestinationFinalize(destination) else {
            throw BenchmarkCorpusError.creationFailed(url)
        }
    }

    static func writePDF(to url: URL, width: Int = 6000, height: Int = 4000) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw BenchmarkCorpusError.creationFailed(url)
        }
        for (pageIndex, background) in [CGColor(gray: 0.94, alpha: 1), CGColor(gray: 0.88, alpha: 1)].enumerated() {
            context.beginPDFPage(nil)
            context.setFillColor(background)
            context.fill(mediaBox)
            drawVectorContent(in: context, box: mediaBox, seed: 0x1A6E_5EED_0010 &+ UInt64(pageIndex))
            context.endPDFPage()
        }
        context.closePDF()
    }

    static func writeWebLocation(
        to url: URL,
        destination: String = "https://example.com/oneview-benchmark"
    ) throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["URL": destination],
            format: .xml,
            options: 0
        )
        try data.write(to: url, options: .atomic)
    }

    static func writePSD(to url: URL, width: Int = 10000, height: Int = 7000) throws {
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

        var rows: [Data] = []
        rows.reserveCapacity(3 * height)
        for channel in 0 ..< 3 {
            var noise = DeterministicNoise(seed: 0x1A6E_5EED_0020 &+ UInt64(channel))
            for rowIndex in 0 ..< height {
                rows.append(packBitsLiteralRow(
                    patternRow(
                        rowIndex: rowIndex, width: width, height: height,
                        channelShift: channel * 24, noise: &noise
                    )
                ))
            }
        }
        for row in rows {
            data.appendBigEndian(UInt16(row.count))
        }
        for row in rows {
            data.append(row)
        }
        try data.write(to: url, options: .atomic)
    }

    private static func drawVectorContent(in context: CGContext, box: CGRect, seed: UInt64) {
        var noise = DeterministicNoise(seed: seed)
        context.setLineWidth(box.width / 2400)
        for _ in 0 ..< 400 {
            let gray = 0.15 + 0.6 * noise.nextUnit()
            context.setStrokeColor(CGColor(gray: gray, alpha: 1))
            context.move(to: CGPoint(
                x: box.width * noise.nextUnit(),
                y: box.height * noise.nextUnit()
            ))
            context.addCurve(
                to: CGPoint(x: box.width * noise.nextUnit(), y: box.height * noise.nextUnit()),
                control1: CGPoint(x: box.width * noise.nextUnit(), y: box.height * noise.nextUnit()),
                control2: CGPoint(x: box.width * noise.nextUnit(), y: box.height * noise.nextUnit())
            )
            context.strokePath()
        }

        let font = CTFontCreateWithName("Helvetica" as CFString, box.height / 90, nil)
        for line in 0 ..< 48 {
            let text = String(
                format: "OneView benchmark page object %03d — %016llx",
                line,
                noise.nextRaw()
            )
            let attributed = NSAttributedString(string: text, attributes: [
                kCTFontAttributeName as NSAttributedString.Key: font,
                kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(gray: 0.1, alpha: 1),
            ])
            context.textPosition = CGPoint(
                x: box.width * 0.04,
                y: box.height * (0.96 - 0.019 * CGFloat(line))
            )
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        }
    }

    private static func packBitsLiteralRow(_ bytes: [UInt8]) -> Data {
        var data = Data(capacity: bytes.count + bytes.count / 128 + 2)
        var start = 0
        while start < bytes.count {
            let count = min(bytes.count - start, 128)
            data.append(UInt8(count - 1))
            data.append(contentsOf: bytes[start ..< start + count])
            start += count
        }
        return data
    }

    private static func patternRow(
        rowIndex: Int,
        width: Int,
        height: Int,
        channelShift: Int,
        noise: inout DeterministicNoise
    ) -> [UInt8] {
        let verticalFraction = Double(rowIndex) / Double(max(height - 1, 1))
        var row = [UInt8](repeating: 0, count: width)
        for columnIndex in 0 ..< width {
            let horizontalFraction = Double(columnIndex) / Double(max(width - 1, 1))
            let base = 58.0
                + 118.0 * horizontalFraction
                + 34.0 * sin(verticalFraction * 21.0 + horizontalFraction * 6.0)
                + 18.0 * sin(horizontalFraction * 131.0 + verticalFraction * 47.0)
                + Double(channelShift)
            let grain = Double(noise.nextByte() % 41) - 20.0
            row[columnIndex] = UInt8(min(max(base + grain, 0), 255))
        }
        return row
    }

    static func grayscaleImage(width: Int, height: Int, seed: UInt64) throws -> CGImage {
        var noise = DeterministicNoise(seed: seed)
        var pixels = Data(capacity: width * height)
        for rowIndex in 0 ..< height {
            pixels.append(contentsOf: patternRow(
                rowIndex: rowIndex,
                width: width,
                height: height,
                channelShift: 0,
                noise: &noise
            ))
        }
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

    static func rgbImage(width: Int, height: Int, seed: UInt64) throws -> CGImage {
        var noise = DeterministicNoise(seed: seed)
        var pixels = Data(capacity: width * height * 4)
        for rowIndex in 0 ..< height {
            let red = patternRow(
                rowIndex: rowIndex, width: width, height: height,
                channelShift: 0, noise: &noise
            )
            for columnIndex in 0 ..< width {
                let value = red[columnIndex]
                pixels.append(value)
                pixels.append(value &+ (value / 5))
                pixels.append(255 &- value / 2)
                pixels.append(255)
            }
        }
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              )
        else { throw BenchmarkCorpusError.imageCreationFailed }
        return image
    }
}

/// Детерминированный источник псевдослучайности корпуса: xorshift64*,
/// один и тот же seed всегда порождает одни и те же байты.
struct DeterministicNoise {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func nextRaw() -> UInt64 {
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        return state &* 2_685_821_657_736_338_717
    }

    mutating func nextByte() -> UInt8 {
        UInt8(truncatingIfNeeded: nextRaw() >> 56)
    }

    mutating func nextUnit() -> CGFloat {
        CGFloat(nextRaw() >> 11) / CGFloat(1 << 53)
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
