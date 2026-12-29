import CoreGraphics
import CoreVideo
import Darwin
import IOSurface

extension SVGVectorSource {
    /// Match IOSurface's row and allocation alignment in the transient ledger.
    static func surfaceCost(width: Int, height: Int) -> Int {
        let row = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, width * 4)
        let size = IOSurfaceAlignProperty(kIOSurfaceAllocSize, row * height)
        let page = Int(getpagesize())
        return (size + page - 1) / page * page
    }

    /// The layer can outlive the camera and its document. Give each accepted
    /// frame its own surface. No buffer is modified after it reaches AppKit.
    static func makeSurface(width: Int, height: Int) -> IOSurface? {
        guard let colorSpace = sRGB.copyPropertyList(),
              let surface = IOSurface(properties: [
                  .width: width, .height: height, .bytesPerElement: 4,
                  .pixelFormat: kCVPixelFormatType_32BGRA,
              ]) else { return nil }
        IOSurfaceSetValue(surface, kIOSurfaceColorSpace, colorSpace)
        return surface
    }

    static func destination(_ surface: IOSurface) -> CGContext? {
        CGContext(
            data: surface.baseAddress, width: surface.width, height: surface.height,
            bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow, space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
    }
}
