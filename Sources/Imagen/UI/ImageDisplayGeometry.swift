import CoreGraphics

enum ImageDisplayGeometry {
    static func naturalPointSize(pixelSize: CGSize, backingScale: CGFloat) -> CGSize {
        let scale = max(backingScale, 1)
        return CGSize(width: pixelSize.width / scale, height: pixelSize.height / scale)
    }

    static func fittedMagnification(imageSize: CGSize, viewport: CGSize) -> CGFloat {
        guard imageSize.width > 0, imageSize.height > 0 else { return 1 }
        return min(
            viewport.width / imageSize.width,
            viewport.height / imageSize.height
        )
    }
}
