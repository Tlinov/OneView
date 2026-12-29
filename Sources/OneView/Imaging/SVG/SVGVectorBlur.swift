import Accelerate
import CoreGraphics

extension SVGVectorSource {
    /// SVG filters operate on premultiplied components in linear RGB by default.
    /// Use the three box passes from the SVG blur approximation. The odd kernel
    /// keeps each sample centred, as in WebKit's Accelerate implementation.
    static func planBlur(
        _ filter: Element, shape: (CGPath, CGColor), opacity: CGFloat,
        target: (scale: CGFloat, pixels: Int), remaining: inout Int
    ) -> BlurPlan? {
        let (path, color) = shape
        let (scale, pixels) = target
        guard filter.children.count == 1, let operation = filter.children.first,
              let sigma = number(operation.attributes["stdDeviation"]), sigma > 0 else { return nil }
        let factor = Float(0.75) * sqrt(2 * Float.pi)
        let diameter = max(2, Int(Float(sigma * scale) * factor + 0.5)) | 1
        guard diameter <= 127 else { return nil }
        let bounds = path.boundingBoxOfPath
        let attributes = filter.attributes
        guard let posX = fraction(attributes["x"], default: -0.1), let posY = fraction(attributes["y"], default: -0.1),
              let width = fraction(attributes["width"], default: 1.2),
              let height = fraction(attributes["height"], default: 1.2),
              posX <= 0, posY <= 0, posX + width >= 1, posY + height >= 1 else { return nil }
        let clip = CGRect(
            x: bounds.minX + posX * bounds.width, y: bounds.minY + posY * bounds.height,
            width: width * bounds.width, height: height * bounds.height
        )
        let padding = CGFloat(3 * (diameter / 2) + 1)
        // The clipped filter boundary and the transparent exterior are
        // interchangeable only when the complete kernel fits inside the clip.
        guard clip.contains(bounds.insetBy(dx: -padding / scale, dy: -padding / scale)) else { return nil }
        let rect = bounds.applying(CGAffineTransform(scaleX: scale, y: scale))
            .insetBy(dx: -padding, dy: -padding).integral
        let pixelWidth = Int(rect.width)
        let pixelHeight = Int(rect.height)
        guard pixelWidth <= 8192, pixelHeight <= 8192, pixelWidth * pixelHeight <= pixels,
              pixelWidth * pixelHeight <= remaining else { return nil }
        remaining -= pixelWidth * pixelHeight
        return BlurPlan(
            path: path, color: color, opacity: opacity, rect: rect, clip: clip, scale: scale, diameter: UInt32(diameter)
        )
    }

    struct BlurPlan {
        let path: CGPath
        let color: CGColor
        let opacity: CGFloat
        let rect: CGRect
        let clip: CGRect
        let scale: CGFloat
        let diameter: UInt32

        func render() -> CGImage? {
            guard !Task.isCancelled else { return nil }
            let pixelWidth = Int(rect.width)
            let pixelHeight = Int(rect.height)
            // At 0 and 1 the two transfer curves are identical. A single solid
            // fill only varies in coverage, so its premultiplied samples and
            // blur can stay in the display space without a color conversion.
            let endpoints = color.components?.allSatisfy { $0 == 0 || $0 == 1 } == true
            let workingSpace = endpoints ? CGColorSpace.sRGB : CGColorSpace.linearSRGB
            guard let space = CGColorSpace(name: workingSpace),
                  let source = bitmap(pixelWidth, pixelHeight, space: space),
                  let output = bitmap(pixelWidth, pixelHeight, space: space)
            else { return nil }
            source.translateBy(x: -rect.minX, y: rect.maxY)
            source.scaleBy(x: scale, y: -scale)
            source.setFillColor(color)
            source.addPath(path)
            source.fillPath()
            guard convolve(source, output, kernel: diameter), let image = output.makeImage() else { return nil }
            return image
        }

        func composite(_ image: CGImage, in context: CGContext) {
            context.setAlpha(opacity)
            context.clip(to: clip)
            context.translateBy(x: rect.minX / scale, y: rect.maxY / scale)
            context.scaleBy(x: 1 / scale, y: -1 / scale)
            context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        }
    }

    private static func convolve(_ source: CGContext, _ output: CGContext, kernel: UInt32) -> Bool {
        func buffer(_ context: CGContext) -> vImage_Buffer {
            vImage_Buffer(
                data: context.data, height: UInt(context.height), width: UInt(context.width),
                rowBytes: context.bytesPerRow
            )
        }
        var input = buffer(source)
        var result = buffer(output)
        let bytes = vImageBoxConvolve_ARGB8888(
            &input, &result, nil, 0, 0, kernel, kernel, nil, vImage_Flags(kvImageEdgeExtend | kvImageGetTempBufferSize)
        )
        guard bytes >= 0, let scratch = malloc(max(bytes, 1)) else { return false }
        defer { free(scratch) }
        for _ in 0 ..< 3 {
            guard !Task.isCancelled, vImageBoxConvolve_ARGB8888(
                &input, &result, scratch, 0, 0, kernel, kernel, nil, vImage_Flags(kvImageEdgeExtend)
            ) == kvImageNoError else { return false }
            swap(&input, &result)
        }
        return true
    }
}
