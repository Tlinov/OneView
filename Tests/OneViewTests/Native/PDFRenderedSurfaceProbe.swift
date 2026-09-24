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
        for tile in tiles(in: root) {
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
            if let image = tile.image.cropping(to: source) { context.draw(image, in: rect) }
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
    enum Landmark { case magenta, cyan, green }
    struct Mark {
        let bounds: CGRect
        let pixels: Int
        var center: CGPoint {
            CGPoint(x: bounds.midX, y: bounds.midY)
        }
    }

    /// The snapshot is RGBA8. Relative channel separation tolerates the display
    /// color profile without moving the edges used by physical-pixel assertions.
    static func landmark(_ kind: Landmark, in image: CGImage) -> Mark? {
        guard image.bitsPerPixel == 32, let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else { return nil }
        var minX = image.width
        var minY = image.height
        var maxX = -1
        var maxY = -1
        var pixels = 0
        for row in 0 ..< image.height {
            for column in 0 ..< image.width {
                let offset = row * image.bytesPerRow + column * 4
                let red = Int(bytes[offset])
                let green = Int(bytes[offset + 1])
                let blue = Int(bytes[offset + 2])
                let matches: Bool = switch kind {
                case .magenta: red - green > 64 && blue - green > 64
                case .cyan: green - red > 64 && blue - red > 64
                case .green: green - red > 64 && green - blue > 64
                }
                if matches {
                    minX = min(minX, column)
                    maxX = max(maxX, column)
                    minY = min(minY, row)
                    maxY = max(maxY, row)
                    pixels += 1
                }
            }
        }
        guard pixels > 0 else { return nil }
        return Mark(
            bounds: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1),
            pixels: pixels
        )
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
