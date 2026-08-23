import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Синтезированный HDR-образец: HEIC с PQ-рампой до пиковой яркости,
/// который любой macOS ImageIO декодирует с headroom выше SDR.
enum HDRSampleImage {
    static func makeTemporaryPQHEIC(width: Int = 96, height: Int = 64) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-hdr-\(UUID().uuidString).heic")
        var pixels = [UInt16]()
        pixels.reserveCapacity(width * height * 3)
        for rowIndex in 0 ..< height {
            for columnIndex in 0 ..< width {
                let value = UInt16((Double(columnIndex + rowIndex) / Double(width + height)) * 65535)
                pixels.append(value)
                pixels.append(value)
                pixels.append(value)
            }
        }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let space = CGColorSpace(name: CGColorSpace.itur_2100_PQ),
              let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 16,
                  bitsPerPixel: 48,
                  bytesPerRow: width * 6,
                  space: space,
                  bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder16Little.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ),
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL,
                  UTType.heic.identifier as CFString,
                  1,
                  nil
              )
        else { throw HDRSampleImageError.creationFailed }

        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw HDRSampleImageError.creationFailed
        }
        return url
    }
}

enum HDRSampleImageError: Error {
    case creationFailed
}
