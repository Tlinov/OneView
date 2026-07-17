import CoreGraphics

enum ImageDisplayGeometry {
    static func fittedMagnification(imageSize: CGSize, viewport: CGSize) -> CGFloat {
        guard imageSize.width > 0, imageSize.height > 0 else { return 1 }
        return min(
            viewport.width / imageSize.width,
            viewport.height / imageSize.height
        )
    }
}
