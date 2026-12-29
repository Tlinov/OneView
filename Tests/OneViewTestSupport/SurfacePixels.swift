import CoreGraphics
import CoreVideo
import IOSurface

/// Snapshot only for pixel checks. The production layer uses the IOSurface directly.
package func surfacePixels(_ surface: IOSurface) -> CGImage? {
    guard surface.pixelFormat == kCVPixelFormatType_32BGRA,
          let properties = IOSurfaceCopyValue(surface, kIOSurfaceColorSpace),
          let space = CGColorSpace(propertyListPlist: properties),
          space.name == CGColorSpace.sRGB,
          surface.lock(options: .readOnly, seed: nil) == 0 else { return nil }
    defer { surface.unlock(options: .readOnly, seed: nil) }
    guard let input = CGContext(
        data: surface.baseAddress, width: surface.width, height: surface.height, bitsPerComponent: 8,
        bytesPerRow: surface.bytesPerRow, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    )?.makeImage(), let result = CGContext(
        data: nil, width: surface.width, height: surface.height, bitsPerComponent: 8,
        bytesPerRow: surface.width * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ) else { return nil }
    result.setBlendMode(.copy)
    result.draw(input, in: CGRect(x: 0, y: 0, width: surface.width, height: surface.height))
    return result.makeImage()
}
