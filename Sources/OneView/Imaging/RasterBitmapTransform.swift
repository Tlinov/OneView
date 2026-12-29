import CoreGraphics
import CoreImage

/// Pixel copies are needed for a pasteboard or a bounded thumbnail only.
/// Preserve the source profile, component depth and HDR metadata when drawing.
enum RasterBitmapTransform {
    static func thumbnail(_ image: CGImage, maxPixelSize: Int) -> CGImage? {
        guard maxPixelSize > 0 else { return nil }
        guard max(image.width, image.height) > maxPixelSize else { return image }
        let size = ImageRenderPolicy.constrainedSize(
            source: CGSize(width: image.width, height: image.height),
            maxPixelSize: maxPixelSize
        )
        let width = min(maxPixelSize, max(1, Int(size.width.rounded())))
        let height = min(maxPixelSize, max(1, Int(size.height.rounded())))
        if let packed = packedRGB(image, width: width, height: height) { return packed }
        guard let context = context(for: image, width: width, height: height) else { return nil }
        context.interpolationQuality = .high
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return result(from: context, source: image)
    }

    /// ImageIO decodes PQ HEIC into a packed 10-bit surface. Quartz cannot
    /// create that bitmap context. Core Image can write the same layout
    /// directly, keeping both the transfer function and component precision.
    private static func packedRGB(
        _ source: CGImage, width: Int, height: Int, quarterTurns: Int = 0
    ) -> CGImage? {
        guard source.bitsPerComponent == 10, source.bitsPerPixel == 32,
              source.alphaInfo == .noneSkipFirst || source.alphaInfo == .noneSkipLast,
              let space = source.colorSpace, space.model == .rgb else { return nil }
        let input = CIImage(cgImage: source)
        let output = switch quarterTurns {
        case 1: input.oriented(.right)
        case 2: input.oriented(.down)
        case 3: input.oriented(.left)
        default: input.transformed(by: CGAffineTransform(
                scaleX: CGFloat(width) / CGFloat(source.width),
                y: CGFloat(height) / CGFloat(source.height)
            ), highQualityDownsample: true)
        }
        let context = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: true])
        guard let image = context.createCGImage(
            output, from: CGRect(x: 0, y: 0, width: width, height: height), format: .RGB10, colorSpace: space
        ) else { return nil }
        return preservingHeadroom(image, from: source)
    }

    private static func context(for image: CGImage, width: Int, height: Int) -> CGContext? {
        if let space = image.colorSpace {
            let native = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: image.bitsPerComponent,
                bytesPerRow: 0, space: space, bitmapInfo: image.bitmapInfo.rawValue
            )
            if let native { return native }
        }
        // Some packed or indexed formats have no writable Quartz equivalent.
        let extended = image.contentHeadroom > 1 || image.bitsPerComponent > 8
        let space = extended ? CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            : image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)
        guard let space else { return nil }
        let layout = CGImageAlphaInfo.premultipliedLast.rawValue
        let floatLayout = CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        return CGContext(
            data: nil, width: width, height: height, bitsPerComponent: extended ? 16 : 8,
            bytesPerRow: 0, space: space, bitmapInfo: extended ? layout | floatLayout : layout
        )
    }

    private static func result(from context: CGContext, source: CGImage) -> CGImage? {
        guard let image = context.makeImage() else { return nil }
        return preservingHeadroom(image, from: source)
    }

    private static func preservingHeadroom(_ image: CGImage, from source: CGImage) -> CGImage {
        guard image.contentHeadroom != source.contentHeadroom else { return image }
        guard source.contentHeadroom > 1 else { return image }
        return CGImageCreateCopyWithContentHeadroom(source.contentHeadroom, image) ?? image
    }

    static func rotated(_ image: CGImage, quarterTurns: Int) -> CGImage? {
        let turns = ((quarterTurns % 4) + 4) % 4
        guard turns != 0 else { return image }
        let srcWidth = image.width
        let srcHeight = image.height
        guard srcWidth > 0, srcHeight > 0 else { return nil }
        let dstWidth = turns % 2 == 1 ? srcHeight : srcWidth
        let dstHeight = turns % 2 == 1 ? srcWidth : srcHeight
        if let packed = packedRGB(image, width: dstWidth, height: dstHeight, quarterTurns: turns) { return packed }

        guard let context = context(for: image, width: dstWidth, height: dstHeight) else { return nil }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)

        switch turns {
        case 1:
            context.translateBy(x: 0, y: CGFloat(srcWidth))
            context.rotate(by: -.pi / 2)
        case 2:
            context.translateBy(x: CGFloat(srcWidth), y: CGFloat(srcHeight))
            context.rotate(by: .pi)
        case 3:
            context.translateBy(x: CGFloat(srcHeight), y: 0)
            context.rotate(by: .pi / 2)
        default:
            break
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: srcWidth, height: srcHeight))
        return result(from: context, source: image)
    }
}
