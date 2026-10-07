import AppKit
@testable import OneView
import Testing

struct SVGRenderedLandmarks {
    let red: CGPoint
    let green: CGPoint
    let pixelSize: CGSize
}

@MainActor
func svgRenderedScreenLandmarks(in harness: SVGZoomHarness) async throws -> SVGRenderedLandmarks {
    let canvas = harness.presentation.canvasView
    let webView = canvas.renderingView
    // Capture the integer native drawable. A fractional snapshot crop is rounded
    // by WebKit, so its bitmap origin cannot represent a physical screen point.
    let drawable = canvas.convert(webView.bounds, from: webView)
    let measured = try await svgRenderedLandmarks(harness.visibleSnapshot(rectangle: drawable))
    let backing = harness.window.backingScaleFactor
    #expect(measured.pixelSize == CGSize(
        width: webView.bounds.width * backing,
        height: webView.bounds.height * backing
    ))
    func physicalScreenPoint(_ pixel: CGPoint) -> CGPoint {
        let local = CGPoint(
            x: webView.bounds.minX + pixel.x / backing,
            y: webView.isFlipped
                ? webView.bounds.minY + pixel.y / backing
                : webView.bounds.maxY - pixel.y / backing
        )
        let screen = harness.window.convertPoint(toScreen: webView.convert(local, to: nil))
        return CGPoint(x: screen.x * backing, y: screen.y * backing)
    }
    return SVGRenderedLandmarks(
        red: physicalScreenPoint(measured.red),
        green: physicalScreenPoint(measured.green),
        pixelSize: measured.pixelSize
    )
}

func svgRenderedLandmarks(_ image: NSImage) throws -> SVGRenderedLandmarks {
    var rectangle = CGRect(origin: .zero, size: image.size)
    let source = try #require(image.cgImage(forProposedRect: &rectangle, context: nil, hints: nil))
    let context = try #require(CGContext(
        data: nil, width: source.width, height: source.height, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ))
    context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
    let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    var red = SVGPixelCentroid()
    var green = SVGPixelCentroid()
    for pixelY in 0 ..< source.height {
        for pixelX in 0 ..< source.width {
            let offset = pixelY * context.bytesPerRow + pixelX * 4
            let redValue = Int(bytes[offset])
            let greenValue = Int(bytes[offset + 1])
            let blueValue = Int(bytes[offset + 2])
            red.add(pixelX: pixelX, pixelY: pixelY, weight: max(redValue - max(greenValue, blueValue), 0))
            green.add(pixelX: pixelX, pixelY: pixelY, weight: max(greenValue - max(redValue, blueValue), 0))
        }
    }
    return try SVGRenderedLandmarks(
        red: #require(red.point), green: #require(green.point),
        pixelSize: CGSize(width: source.width, height: source.height)
    )
}

private struct SVGPixelCentroid {
    var total = CGFloat.zero
    var xSum = CGFloat.zero
    var ySum = CGFloat.zero

    mutating func add(pixelX: Int, pixelY: Int, weight: Int) {
        guard weight > 0 else { return }
        let weight = CGFloat(weight)
        total += weight
        xSum += (CGFloat(pixelX) + 0.5) * weight
        ySum += (CGFloat(pixelY) + 0.5) * weight
    }

    var point: CGPoint? {
        total > 0 ? CGPoint(x: xSum / total, y: ySum / total) : nil
    }
}

func svgSnapshotHasWhitePerimeter(_ image: NSImage) throws -> Bool {
    var rectangle = CGRect(origin: .zero, size: image.size)
    let source = try #require(image.cgImage(forProposedRect: &rectangle, context: nil, hints: nil))
    let bitmap = NSBitmapImageRep(cgImage: source)
    let horizontal = (0 ..< bitmap.pixelsWide).flatMap { pixelX in
        [CGPoint(x: pixelX, y: 0), CGPoint(x: pixelX, y: bitmap.pixelsHigh - 1)]
    }
    let vertical = (0 ..< bitmap.pixelsHigh).flatMap { pixelY in
        [CGPoint(x: 0, y: pixelY), CGPoint(x: bitmap.pixelsWide - 1, y: pixelY)]
    }
    return try (horizontal + vertical).allSatisfy { point in
        let color = try #require(bitmap.colorAt(x: Int(point.x), y: Int(point.y))?.usingColorSpace(.deviceRGB))
        return min(color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent) > 0.99
    }
}

func svgSnapshotDifference(_ lhs: NSImage, _ rhs: NSImage) throws -> (mean: Double, max: Int) {
    var lhsRect = CGRect(origin: .zero, size: lhs.size)
    var rhsRect = CGRect(origin: .zero, size: rhs.size)
    let lhsImage = try #require(lhs.cgImage(forProposedRect: &lhsRect, context: nil, hints: nil))
    let rhsImage = try #require(rhs.cgImage(forProposedRect: &rhsRect, context: nil, hints: nil))
    #expect(lhsImage.width == rhsImage.width)
    #expect(lhsImage.height == rhsImage.height)
    #expect(lhsImage.bytesPerRow == rhsImage.bytesPerRow)
    let lhsData = try #require(lhsImage.dataProvider?.data as Data?)
    let rhsData = try #require(rhsImage.dataProvider?.data as Data?)
    #expect(lhsData.count == rhsData.count)
    guard lhsData.count == rhsData.count, !lhsData.isEmpty else { return (.infinity, 255) }
    var total = 0
    var maximum = 0
    for (left, right) in zip(lhsData, rhsData) {
        let delta = abs(Int(left) - Int(right))
        total += delta
        maximum = max(maximum, delta)
    }
    return (Double(total) / Double(lhsData.count), maximum)
}

func svgEdgeTransitionWidth(_ image: NSImage) throws -> Double {
    var imageRect = CGRect(origin: .zero, size: image.size)
    let cgImage = try #require(image.cgImage(forProposedRect: &imageRect, context: nil, hints: nil))
    let bitmap = NSBitmapImageRep(cgImage: cgImage)
    let centerX = bitmap.pixelsWide / 2
    let centerY = bitmap.pixelsHigh / 2
    let xRange = max(centerX - 12, 0) ... min(centerX + 12, bitmap.pixelsWide - 1)
    let yRange = max(centerY - 2, 0) ... min(centerY + 2, bitmap.pixelsHigh - 1)
    var transition = 0.0
    var rows = 0
    for pixelY in yRange {
        rows += 1
        for pixelX in xRange {
            guard let color = bitmap.colorAt(x: pixelX, y: pixelY)?.usingColorSpace(.deviceRGB) else {
                continue
            }
            let luminance = 0.2126 * color.redComponent
                + 0.7152 * color.greenComponent
                + 0.0722 * color.blueComponent
            let coverage = 1 - luminance
            transition += 4 * coverage * (1 - coverage)
        }
    }
    return transition / Double(max(rows, 1))
}
