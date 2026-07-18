import CoreGraphics

enum ImageDisplayGeometry {
    static func fittedMagnification(imageSize: CGSize, viewport: CGSize) -> CGFloat {
        guard imageSize.width > 0, imageSize.height > 0 else { return 1 }
        return min(
            viewport.width / imageSize.width,
            viewport.height / imageSize.height
        )
    }

    static func coveringMagnification(imageSize: CGSize, viewport: CGSize) -> CGFloat {
        guard imageSize.width > 0, imageSize.height > 0 else { return 1 }
        return max(
            viewport.width / imageSize.width,
            viewport.height / imageSize.height
        )
    }

    static func pixelAlignedFittedMagnification(
        imageSize: CGSize,
        viewport: CGSize,
        backingScale: CGFloat
    ) -> CGFloat {
        let fitted = fittedMagnification(imageSize: imageSize, viewport: viewport)
        let covering = coveringMagnification(imageSize: imageSize, viewport: viewport)
        let physicalOverflow = max(
            imageSize.width * covering - viewport.width,
            imageSize.height * covering - viewport.height,
            0
        ) * max(backingScale, 1)
        return physicalOverflow <= 1 ? covering : fitted
    }
}
