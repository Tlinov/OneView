import CoreGraphics
import Foundation
import ImageIO
import Synchronization

extension RasterBandPlan {
    func decode(_ request: RasterDecodeRequest, source: CGImageSource) throws -> CGImage {
        // Obtain the profile without requesting full-size pixels. Restrict
        // raw sample transfer to opaque, untransformed byte components.
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let original = CGImageSourceCreateImageAtIndex(source, 0, options),
              original.width == width, original.height == height,
              original.bitsPerComponent == 8, original.bitsPerPixel == pixelBytes * 8,
              original.bitmapInfo.rawValue == inputBitmap, original.decode == nil,
              original.contentHeadroom <= 1, let space = original.colorSpace,
              space.model == (pixelBytes == 1 ? .monochrome : .rgb)
        else { throw RasterBandError.unavailable }

        let file = try RasterBandFile(request)
        let sampled = try RasterBandBitmap(width: sampledWidth, height: sampledHeight, pixelBytes: pixelBytes)
        switch format {
        case .photoshopRGB:
            let bands = try PhotoshopBands(file: file, plan: self)
            try perform(count: bands.count, concurrency: decodeWorkers) { try bands.decode($0, into: sampled) }
        case .tiffRGB, .tiffGray:
            let bands = try TIFFBands(file: file, plan: self)
            try perform(count: bands.count, concurrency: decodeWorkers) { try bands.decode($0, into: sampled) }
        }
        let input = try sampled.image(space: space, bitmap: inputBitmap)
        if inputBitmap == outputBitmap, sampledWidth == outputWidth, sampledHeight == outputHeight {
            return input
        }
        return try render(input, space: space)
    }

    private func render(_ input: CGImage, space: CGColorSpace) throws -> CGImage {
        let output = try RasterBandBitmap(width: outputWidth, height: outputHeight, pixelBytes: pixelBytes)
        try perform(count: renderCount, concurrency: workers) { index in
            let first = index * outputHeight / renderCount
            let end = (index + 1) * outputHeight / renderCount
            // Use one global transform. Include the filter's neighboring
            // rows and discard their output so no cut becomes an image edge.
            let top = min(first, 8)
            let bottom = min(outputHeight - end, 8)
            guard let context = CGContext(
                data: nil, width: outputWidth, height: end - first + top + bottom,
                bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: outputBitmap
            ) else { throw RasterBandError.unavailable }
            context.interpolationQuality = .high
            context.setBlendMode(.copy)
            let frame = CGRect(x: 0, y: end + bottom - outputHeight, width: outputWidth, height: outputHeight)
            context.draw(input, in: frame)
            guard let start = context.data else { throw RasterBandError.unavailable }
            try withExtendedLifetime(context) {
                try output.write(
                    start.advanced(by: top * context.bytesPerRow), stride: context.bytesPerRow,
                    first: first, count: end - first
                )
            }
        }
        return try output.image(space: space, bitmap: outputBitmap)
    }

    /// Keep a bounded number of native buffers alive, even on large machines.
    /// Each batch joins before checking cancellation or exposing its output.
    private func perform(count: Int, concurrency: Int, _ body: @Sendable (Int) throws -> Void) throws {
        let failed = Mutex(false)
        for start in stride(from: 0, to: count, by: concurrency) {
            try Task.checkCancellation()
            DispatchQueue.concurrentPerform(iterations: min(concurrency, count - start)) { index in
                do {
                    try autoreleasepool { try body(start + index) }
                } catch {
                    failed.withLock { $0 = true }
                }
            }
            guard !failed.withLock({ $0 }) else { throw RasterBandError.unavailable }
        }
        try Task.checkCancellation()
    }
}

/// Decoders own their local image data. Only the final row copies share
/// storage, and the provider sees it after every writer has joined.
final class RasterBandBitmap: Sendable {
    let width: Int
    let height: Int
    let pixelBytes: Int
    let rowBytes: Int
    private let storage: Mutex<Data>

    init(width: Int, height: Int, pixelBytes: Int) throws {
        self.width = width
        self.height = height
        self.pixelBytes = pixelBytes
        rowBytes = (width * pixelBytes + 15) / 16 * 16
        storage = try Mutex(Self.allocate(rowBytes * height))
    }

    /// Return large buffers to the VM at the end of their actual lifetime.
    /// malloc can retain hundreds of MiB of empty regions across openings.
    static func allocate(_ count: Int) throws -> Data {
        guard let memory = mmap(nil, count, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0),
              memory != MAP_FAILED else { throw RasterBandError.unavailable }
        return Data(bytesNoCopy: memory, count: count, deallocator: .unmap)
    }

    func write(_ source: UnsafeRawPointer, stride: Int, first: Int, count: Int) throws {
        guard first >= 0, count > 0, first <= height - count, stride >= width * pixelBytes
        else { throw RasterBandError.unavailable }
        try storage.withLock { data in
            try data.withUnsafeMutableBytes { bytes in
                guard let start = bytes.baseAddress else { throw RasterBandError.unavailable }
                let target = start.advanced(by: first * rowBytes)
                if stride == rowBytes {
                    target.copyMemory(from: source, byteCount: count * rowBytes)
                } else {
                    for row in 0 ..< count {
                        target.advanced(by: row * rowBytes).copyMemory(
                            from: source.advanced(by: row * stride), byteCount: width * pixelBytes
                        )
                    }
                }
            }
        }
    }

    func image(space: CGColorSpace, bitmap: UInt32) throws -> CGImage {
        try storage.withLock { data in
            guard let provider = CGDataProvider(data: data as CFData),
                  let image = CGImage(
                      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: pixelBytes * 8,
                      bytesPerRow: rowBytes, space: space, bitmapInfo: CGBitmapInfo(rawValue: bitmap),
                      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
                  )
            else { throw RasterBandError.unavailable }
            return image
        }
    }
}
