import AppKit

enum SVGRecoveryImage {
    /// Keep exact pixels and bound the retained BGRA surface to 16 MiB.
    private static let maximumPixelDimension = 2048

    static func bounded(_ image: NSImage) -> NSImage {
        var proposedRect = CGRect(origin: .zero, size: image.size)
        guard let source = image.cgImage(
            forProposedRect: &proposedRect,
            context: nil,
            hints: nil
        ) else { return image }
        let cropWidth = min(source.width, maximumPixelDimension)
        let cropHeight = min(source.height, maximumPixelDimension)
        guard cropWidth < source.width || cropHeight < source.height else { return image }
        let cropRect = CGRect(
            x: CGFloat(source.width - cropWidth) / 2,
            y: CGFloat(source.height - cropHeight) / 2,
            width: CGFloat(cropWidth),
            height: CGFloat(cropHeight)
        )
        guard let crop = source.cropping(to: cropRect) else { return image }
        let cropSize = CGSize(
            width: image.size.width * CGFloat(cropWidth) / CGFloat(source.width),
            height: image.size.height * CGFloat(cropHeight) / CGFloat(source.height)
        )
        return NSImage(cgImage: crop, size: cropSize)
    }
}
