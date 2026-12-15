import Accelerate
import Foundation

/// Photoshop stores the merged image after resources and layers. Its
/// PackBits row table indexes three independent planes in RGB order.
struct PhotoshopBands {
    private let file: RasterBandFile
    private let plan: RasterBandPlan
    private let starts: [Int]

    init(file: RasterBandFile, plan: RasterBandPlan) throws {
        self.file = file
        self.plan = plan
        let header = try file.bytes(0, 26)
        guard header.prefix(4) == Data("8BPS".utf8),
              header.rasterWord(4) == 1, header.rasterWord(12) == 3,
              header.rasterWord(14, wide: true) == plan.height,
              header.rasterWord(18, wide: true) == plan.width,
              header.rasterWord(22) == 8, header.rasterWord(24) == 3
        else { throw RasterBandError.unavailable }

        var offset = header.count
        for _ in 0 ..< 3 {
            offset += try 4 + file.bytes(offset, 4).rasterWord(0, wide: true)
        }
        guard try file.bytes(offset, 2).rasterWord(0) == 1 else { throw RasterBandError.unavailable }
        let table = try file.bytes(offset + 2, plan.height * 6)
        var starts = [offset + 2 + table.count]
        starts.reserveCapacity(3 * plan.height + 1)
        for row in 0 ..< (3 * plan.height) {
            let length = table.rasterWord(row * 2)
            guard length > 0, length <= 2 * plan.width else { throw RasterBandError.unavailable }
            starts.append(starts[row] + length)
        }
        guard starts[3 * plan.height] <= file.count else { throw RasterBandError.unavailable }
        self.starts = starts
    }

    var count: Int {
        (plan.height + plan.rowsPerBand - 1) / plan.rowsPerBand
    }

    func decode(_ index: Int, into bitmap: RasterBandBitmap) throws {
        let first = index * plan.rowsPerBand
        let rows = min(plan.height - first, plan.rowsPerBand)
        let fullBytes = plan.width * rows * 4
        let reducedRows = rows / plan.sample
        let extra = plan.sample > 1 ? plan.sampledWidth * reducedRows * 4 : 0
        var storage = try RasterBandBitmap.allocate(fullBytes + extra)
        try storage.withUnsafeMutableBytes { raw in
            guard let start = raw.baseAddress else { throw RasterBandError.unavailable }
            var pixels = vImage_Buffer(
                data: start, height: UInt(rows), width: UInt(plan.width), rowBytes: plan.width * 4
            )
            try interleave(first: first, rows: rows, into: pixels)
            guard plan.sample > 1 else {
                try bitmap.write(start, stride: pixels.rowBytes, first: first, count: rows)
                return
            }
            var reduced = vImage_Buffer(
                data: start.advanced(by: fullBytes), height: UInt(reducedRows),
                width: UInt(plan.sampledWidth), rowBytes: plan.sampledWidth * 4
            )
            let flags = vImage_Flags(kvImageDoNotTile | kvImageHighQualityResampling)
            guard vImageScale_ARGB8888(&pixels, &reduced, nil, flags) == kvImageNoError
            else { throw RasterBandError.unavailable }
            try bitmap.write(reduced.data, stride: reduced.rowBytes, first: first / plan.sample, count: reducedRows)
        }
    }

    /// Interleave in short runs to avoid keeping three full planes or the
    /// entire compressed image alive. The fourth byte is opaque padding.
    private func interleave(first: Int, rows: Int, into pixels: vImage_Buffer) throws {
        let width = plan.width
        let batch = min(rows, max(1, 128 * 1024 / width))
        let capacity = batch * width
        let planes = UnsafeMutableRawBufferPointer.allocate(byteCount: capacity * 4, alignment: 64)
        defer { planes.deallocate() }
        guard let base = planes.baseAddress else { throw RasterBandError.unavailable }
        memset(base.advanced(by: capacity * 3), 255, capacity)
        for line in stride(from: 0, to: rows, by: batch) {
            let length = min(batch, rows - line)
            for channel in 0 ..< 3 {
                let start = channel * plan.height + first + line
                let offset = channel * capacity
                let plane = UnsafeMutableRawBufferPointer(rebasing: planes[offset ..< offset + length * width])
                try readRows(start ..< start + length, into: plane)
            }
            func plane(_ index: Int) -> vImage_Buffer {
                vImage_Buffer(
                    data: base.advanced(by: index * capacity), height: UInt(length), width: UInt(width), rowBytes: width
                )
            }
            var red = plane(0), green = plane(1), blue = plane(2), padding = plane(3)
            var target = vImage_Buffer(
                data: pixels.data.advanced(by: line * pixels.rowBytes), height: UInt(length),
                width: UInt(width), rowBytes: pixels.rowBytes
            )
            let result = vImageConvert_Planar8toARGB8888(
                &red, &green, &blue, &padding, &target, vImage_Flags(kvImageDoNotTile)
            )
            guard result == kvImageNoError else { throw RasterBandError.unavailable }
        }
    }

    private func readRows(_ rows: Range<Int>, into plane: UnsafeMutableRawBufferPointer) throws {
        let offset = starts[rows.lowerBound]
        let compressed = try file.bytes(offset, starts[rows.upperBound] - offset)
        try compressed.withUnsafeBytes { bytes in
            for row in rows {
                let source = (starts[row] - offset) ..< (starts[row + 1] - offset)
                let target = (row - rows.lowerBound) * plan.width
                try Self.expandRow(
                    UnsafeRawBufferPointer(rebasing: bytes[source]),
                    into: UnsafeMutableRawBufferPointer(rebasing: plane[target ..< target + plan.width])
                )
            }
        }
    }

    /// A packet cannot borrow bytes from the next row. 128 is a no-op.
    static func expandRow(_ input: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer) throws {
        guard let source = input.baseAddress, let target = output.baseAddress else { throw RasterBandError.unavailable }
        var read = 0, written = 0
        while read < input.count {
            let code = Int(input[read])
            read += 1
            if code == 128 { continue }
            let count = code < 128 ? code + 1 : 257 - code
            let size = code < 128 ? count : 1
            guard read + size <= input.count, written + count <= output.count
            else { throw RasterBandError.unavailable }
            let destination = target.advanced(by: written)
            if code < 128 {
                destination.copyMemory(from: source.advanced(by: read), byteCount: count)
            } else {
                memset(destination, Int32(input[read]), count)
            }
            read += size
            written += count
        }
        guard written == output.count else { throw RasterBandError.unavailable }
    }
}
