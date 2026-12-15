import Foundation
import ImageIO

/// LZW dictionaries and horizontal prediction restart at each strip.
/// Only join whole, contiguous strips with a common sampling phase.
struct TIFFBands {
    private let file: RasterBandFile
    private let plan: RasterBandPlan
    private let directory: TIFFStripDirectory
    private let group: Int

    init(file: RasterBandFile, plan: RasterBandPlan) throws {
        self.file = file
        self.plan = plan
        directory = try TIFFStripDirectory(file: file, plan: plan)
        let strip = directory.rowsPerStrip
        let alignment = 2 * plan.sample
        var group = plan.rowsPerBand / strip
        while group > 0, !(group * strip).isMultiple(of: alignment) {
            group -= 1
        }
        guard group > 0 else { throw RasterBandError.unavailable }
        self.group = group
    }

    var count: Int {
        (directory.offsets.count + group - 1) / group
    }

    func decode(_ index: Int, into bitmap: RasterBandBitmap) throws {
        let first = index * group
        let last = min(first + group, directory.offsets.count) - 1
        let strip = directory.rowsPerStrip
        let rows = (first * strip) ..< min(plan.height, (last + 1) * strip)
        let payload = directory.offsets[first] ..< (directory.offsets[last] + directory.counts[last])
        guard payload.count <= 2 * plan.rowsPerBand * plan.width * plan.pixelBytes
        else { throw RasterBandError.unavailable }
        let header = directory.header(rows: rows.count, strips: first ... last)
        var data = try RasterBandBitmap.allocate(header.count + payload.count)
        try data.withUnsafeMutableBytes { raw in
            guard let start = raw.baseAddress else { throw RasterBandError.unavailable }
            header.copyBytes(to: start.assumingMemoryBound(to: UInt8.self), count: header.count)
            try file.read(payload, into: start.advanced(by: header.count))
        }
        try unpack(data as CFData, rows: rows, into: bitmap)
    }

    private func unpack(_ bytes: CFData, rows: Range<Int>, into sampled: RasterBandBitmap) throws {
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceSubsampleFactor: plan.sample,
        ]
        let rowCount = rows.count / plan.sample
        guard let source = CGImageSourceCreateWithData(bytes, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary),
              image.width == plan.sampledWidth, image.height == rowCount,
              image.bitsPerPixel == plan.pixelBytes * 8, image.bitmapInfo.rawValue == plan.inputBitmap,
              let data = image.dataProvider?.data, let start = CFDataGetBytePtr(data),
              image.bytesPerRow >= sampled.width * plan.pixelBytes,
              CFDataGetLength(data) >= rowCount * image.bytesPerRow,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw RasterBandError.unavailable }
        try withExtendedLifetime(data) {
            try sampled.write(start, stride: image.bytesPerRow, first: rows.lowerBound / plan.sample, count: rowCount)
        }
    }
}

private struct TIFFStripDirectory {
    let offsets: [Int]
    let counts: [Int]
    let rowsPerStrip: Int
    let predictor: Int
    let width: Int
    let channels: Int

    private enum Tag: Int {
        case width = 256, height, bits, compression
        case photometric = 262, fillOrder = 266
        case offsets = 273, orientation, channels = 277, rows, counts
        case planar = 284, predictor = 317, sampleFormat = 339
    }

    init(file: RasterBandFile, plan: RasterBandPlan) throws {
        let tags = try Self.readTags(file, height: plan.height)
        let samples = plan.pixelBytes == 1 ? 1 : 3
        let prediction = tags[.predictor] ?? [1]
        guard tags[.width] == [plan.width], tags[.height] == [plan.height],
              tags[.bits] == Array(repeating: 8, count: samples), tags[.compression] == [5],
              tags[.photometric] == [samples == 1 ? 1 : 2],
              (tags[.fillOrder] ?? [1]) == [1], (tags[.orientation] ?? [1]) == [1],
              (tags[.channels] ?? [1]) == [samples], (tags[.planar] ?? [1]) == [1],
              prediction == [1] || prediction == [2],
              (tags[.sampleFormat] ?? [1]).allSatisfy({ $0 == 1 }),
              let rows = tags[.rows]?.first, rows > 0, rows <= plan.rowsPerBand,
              let offsets = tags[.offsets], let counts = tags[.counts],
              offsets.count == counts.count, offsets.count == (plan.height + rows - 1) / rows
        else { throw RasterBandError.unavailable }
        for index in offsets.indices {
            guard counts[index] > 0, offsets[index] + counts[index] <= file.count,
                  index == 0 || offsets[index] == offsets[index - 1] + counts[index - 1]
            else { throw RasterBandError.unavailable }
        }
        self.offsets = offsets
        self.counts = counts
        rowsPerStrip = rows
        predictor = prediction[0]
        width = plan.width
        channels = samples
    }

    private static func readTags(_ file: RasterBandFile, height: Int) throws -> [Tag: [Int]] {
        let header = try file.bytes(0, 8)
        let little = header.rasterWord(0) == 0x4949
        guard little || header.rasterWord(0) == 0x4D4D,
              header.rasterWord(2, littleEndian: little) == 42 else { throw RasterBandError.unavailable }
        let offset = header.rasterWord(4, wide: true, littleEndian: little)
        let entries = try file.bytes(offset, 2).rasterWord(0, littleEndian: little)
        guard (1 ... 256).contains(entries) else { throw RasterBandError.unavailable }
        let directory = try file.bytes(offset + 2, entries * 12)
        var tags: [Tag: [Int]] = [:]
        for index in stride(from: 0, to: directory.count, by: 12) {
            guard let tag = Tag(rawValue: directory.rasterWord(index, littleEndian: little)) else { continue }
            let type = directory.rasterWord(index + 2, littleEndian: little)
            let count = directory.rasterWord(index + 4, wide: true, littleEndian: little)
            let maxCount = switch tag {
            case .offsets, .counts: height
            case .bits, .sampleFormat: 3
            default: 1
            }
            guard type == 3 || type == 4, count > 0, count <= maxCount, tags[tag] == nil
            else { throw RasterBandError.unavailable }
            let size = type == 3 ? 2 : 4
            let values: Data
            if count * size <= 4 {
                values = directory.subdata(in: index + 8 ..< index + 12)
            } else {
                let position = directory.rasterWord(index + 8, wide: true, littleEndian: little)
                values = try file.bytes(position, count * size)
            }
            tags[tag] = (0 ..< count).map {
                values.rasterWord($0 * size, wide: type == 4, littleEndian: little)
            }
        }
        return tags
    }

    /// Relocate only the fields needed to unpack this window. All samples
    /// are bytes, so their order is independent of the directory byte order.
    /// The original source supplies the ICC profile for the assembled frame.
    func header(rows: Int, strips: ClosedRange<Int>) -> Data {
        var data = Data([0x4D, 0x4D, 0, 42, 0, 0, 0, 8])
        let tagCount = 10
        let extra = data.count + 2 + 12 * tagCount + 4
        let table = extra + (channels == 1 ? 0 : 6)
        let count = strips.count
        let content = table + (count > 1 ? 8 * count : 0)
        data.appendRasterWord(tagCount)
        func tag(_ key: Tag, _ value: Int, count: Int = 1, wide: Bool = false) {
            data.appendRasterWord(key.rawValue)
            data.appendRasterWord(wide ? 4 : 3)
            data.appendRasterWord(count, wide: true)
            if wide || count > 2 {
                data.appendRasterWord(value, wide: true)
            } else {
                data.appendRasterWord(value)
                data.appendRasterWord(0)
            }
        }
        tag(.width, width, wide: true)
        tag(.height, rows, wide: true)
        tag(.bits, channels == 1 ? 8 : extra, count: channels)
        tag(.compression, 5)
        tag(.photometric, channels == 1 ? 1 : 2)
        tag(.offsets, count > 1 ? table : content, count: count, wide: true)
        tag(.channels, channels)
        tag(.rows, rowsPerStrip, wide: true)
        tag(.counts, count > 1 ? table + 4 * count : counts[strips.lowerBound], count: count, wide: true)
        tag(.predictor, predictor)
        data.appendRasterWord(0, wide: true)
        if channels == 3 {
            for _ in 0 ..< channels {
                data.appendRasterWord(8)
            }
        }
        if count > 1 {
            let start = offsets[strips.lowerBound]
            for offset in offsets[strips] {
                data.appendRasterWord(content + offset - start, wide: true)
            }
            for size in counts[strips] {
                data.appendRasterWord(size, wide: true)
            }
        }
        return data
    }
}
