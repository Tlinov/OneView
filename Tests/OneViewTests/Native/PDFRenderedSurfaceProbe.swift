import AppKit
import IOSurface
@testable import OneView
import PDFKit

/// Reads PDFKit's already-rendered native tiles through public CALayer/IOSurface
/// APIs. NSView.cacheDisplay cannot capture these compositor-backed pixels.
/// This never renders a PDF page itself or adds a bitmap to the viewer.
@MainActor
enum PDFRenderedSurfaceProbe {
    struct Tile {
        let layer: CALayer
        let image: CGImage
    }

    static func tiles(in view: PDFView) -> [Tile] {
        guard let root = view.documentView?.layer else { return [] }
        return tiles(in: root)
    }

    private static func tiles(in layer: CALayer) -> [Tile] {
        guard !layer.isHidden, layer.opacity > 0 else { return [] }
        var result: [Tile] = []
        if let surface = layer.contents as? IOSurface, let image = image(surface) {
            result.append(Tile(layer: layer, image: image))
        }
        for child in layer.sublayers ?? [] {
            result += tiles(in: child)
        }
        return result
    }

    static func snapshot(_ view: PDFView, page: PDFPage, presented: Bool = false) -> CGImage? {
        guard let root = presented ? view.layer?.presentation() : view.layer else { return nil }
        let visibleTiles = tiles(in: root)
        guard !visibleTiles.isEmpty else { return nil }
        let scale = view.window?.backingScaleFactor ?? 1
        let size = view.bounds.size
        guard let context = CGContext(
            data: nil,
            width: Int(size.width * scale),
            height: Int(size.height * scale),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.clip(to: view.convert(page.bounds(for: .cropBox), from: page))
        for tile in visibleTiles {
            context.saveGState()
            var ancestor: CALayer? = tile.layer
            while let layer = ancestor, layer !== root {
                if layer.masksToBounds {
                    context.clip(to: root.convert(layer.bounds, from: layer))
                }
                ancestor = layer.superlayer
            }
            let rect = root.convert(tile.layer.bounds, from: tile.layer)
            let contents = tile.layer.contentsRect
            let source = CGRect(
                x: contents.minX * CGFloat(tile.image.width),
                y: contents.minY * CGFloat(tile.image.height),
                width: contents.width * CGFloat(tile.image.width),
                height: contents.height * CGFloat(tile.image.height)
            )
            // CALayer samples its normalized contentsRect without integralizing
            // its origin. CGImage.cropping rounds that rectangle to whole pixels,
            // shifting a fractional tile before the physical-pixel measurement.
            if source.width > 0, source.height > 0 {
                let fullImageRect = CGRect(
                    x: rect.minX - source.minX * rect.width / source.width,
                    y: rect.minY - (CGFloat(tile.image.height) - source.maxY) * rect.height / source.height,
                    width: CGFloat(tile.image.width) * rect.width / source.width,
                    height: CGFloat(tile.image.height) * rect.height / source.height
                )
                context.clip(to: rect)
                context.draw(tile.image, in: fullImageRect)
            }
            context.restoreGState()
        }
        return context.makeImage()
    }

    private static func image(_ surface: IOSurface) -> CGImage? {
        guard surface.lock(options: .readOnly, seed: nil) == kIOReturnSuccess else { return nil }
        defer { surface.unlock(options: .readOnly, seed: nil) }
        guard surface.pixelFormat == 0x4247_5241 else { return nil } // BGRA
        let data = Data(bytes: surface.baseAddress, count: surface.bytesPerRow * surface.height)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: surface.width,
            height: surface.height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: surface.bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
                .union(.byteOrder32Little),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}

extension PDFRenderedSurfaceProbe {
    struct LandmarkCounts {
        var magenta = 0
        var cyan = 0
        var green = 0
    }

    /// The crop assertion needs all three colors in the same frame. Count them
    /// in one pass over the immutable RGBA snapshot, away from PDFKit's run loop.
    @concurrent
    nonisolated static func landmarkCounts(in image: CGImage) async -> LandmarkCounts? {
        guard image.bitsPerPixel == 32, let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else { return nil }
        var counts = LandmarkCounts()
        for row in 0 ..< image.height {
            var pixel = bytes + row * image.bytesPerRow
            for _ in 0 ..< image.width {
                let red = Int(pixel[0])
                let green = Int(pixel[1])
                let blue = Int(pixel[2])
                pixel += 4
                if red > green + 64, blue > green + 64 { counts.magenta += 1 }
                if green > red + 64, blue > red + 64 { counts.cyan += 1 }
                if green > red + 64, green > blue + 64 { counts.green += 1 }
            }
        }
        return counts
    }

    struct Mark {
        let bounds: CGRect
        let center: CGPoint
    }

    /// The snapshot is RGBA8. Relative channel separation tolerates the display
    /// color profile without moving the edges used by physical-pixel assertions.
    static func magentaMark(in image: CGImage) -> Mark? {
        guard image.bitsPerPixel == 32, let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else { return nil }
        var minX = image.width
        var minY = image.height
        var maxX = -1
        var maxY = -1
        var coverage = CGFloat.zero
        var xSum = CGFloat.zero
        var ySum = CGFloat.zero
        for row in 0 ..< image.height {
            for column in 0 ..< image.width {
                let offset = row * image.bytesPerRow + column * 4
                let red = Int(bytes[offset])
                let green = Int(bytes[offset + 1])
                let blue = Int(bytes[offset + 2])
                let contrast = min(red - green, blue - green)
                let weight = max(contrast, 0)
                // Integrate rendered antialias coverage instead of deriving the
                // paint center from thresholded first/last pixels. Bounds retain
                // the existing edge threshold for the rendered-scale checks.
                if weight > 0 {
                    coverage += CGFloat(weight)
                    xSum += (CGFloat(column) + 0.5) * CGFloat(weight)
                    ySum += (CGFloat(row) + 0.5) * CGFloat(weight)
                }
                if weight > 64 {
                    minX = min(minX, column)
                    maxX = max(maxX, column)
                    minY = min(minY, row)
                    maxY = max(maxY, row)
                }
            }
        }
        guard maxX >= minX else { return nil }
        return Mark(
            bounds: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1),
            center: CGPoint(x: xSum / coverage, y: ySum / coverage)
        )
    }
}

extension PDFRenderedSurfaceProbe {
    static func geometryDescription(_ view: PDFView, page: PDFPage, point: CGPoint) -> String {
        let backing = view.window?.backingScaleFactor ?? 1
        let nativePoint = view.convert(point, from: page)
        let physicalPoint = CGPoint(
            x: (nativePoint.x - view.bounds.minX) * backing,
            y: (view.bounds.maxY - nativePoint.y) * backing
        )
        let tileGeometry = tiles(in: view).map { tile in
            let rectangle = view.layer?.convert(tile.layer.bounds, from: tile.layer) ?? .zero
            return "rect=\(rectangle), contents=\(tile.layer.contentsRect), "
                + "pixels=\(tile.image.width)x\(tile.image.height), gravity=\(tile.layer.contentsGravity)"
        }.joined(separator: "; ")
        let clip = view.documentView?.enclosingScrollView?.contentView
        var positioning = "none"
        if let clip {
            let actual = clip.convert(nativePoint, from: view)
            let desired = clip.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), from: view)
            var proposed = clip.bounds
            proposed.origin.x += actual.x - desired.x
            proposed.origin.y += actual.y - desired.y
            positioning = "class=\(type(of: clip)), frame=\(clip.frame), "
                + "achieved=\(clip.bounds), proposed=\(proposed), "
                + "constrained=\(clip.constrainBoundsRect(proposed)), document=\(clip.documentRect)"
        }
        return "backing=\(backing), scale=\(view.scaleFactor), view=\(view.bounds), "
            + "native=\(nativePoint), physical=\(physicalPoint), "
            + "crop=\(page.bounds(for: .cropBox)), pageRect=\(view.convert(page.bounds(for: .cropBox), from: page)), "
            + "clip=[\(positioning)], tiles=[\(tileGeometry)]"
    }
}

/// A display-link receipt, not a timer or an assumed 60 Hz delay. The timestamp
/// belongs to a displayed frame after the input, not the next frame's deadline.
@MainActor
final class PDFDisplayFrameClock: NSObject {
    private var link: CADisplayLink?
    private var pending: CheckedContinuation<CFTimeInterval, Never>?
    private var requestedAfter: CFTimeInterval = 0

    init(view: NSView) {
        super.init()
        link = view.displayLink(target: self, selector: #selector(displayed(_:)))
        link?.add(to: .main, forMode: .common)
    }

    func frame(after timestamp: CFTimeInterval) async -> CFTimeInterval {
        requestedAfter = timestamp
        return await withCheckedContinuation { pending = $0 }
    }

    func stop() {
        link?.invalidate()
        link = nil
        pending?.resume(returning: CACurrentMediaTime())
        pending = nil
    }

    @objc private func displayed(_ link: CADisplayLink) {
        guard link.timestamp >= requestedAfter, let pending else { return }
        self.pending = nil
        pending.resume(returning: link.timestamp)
    }
}
