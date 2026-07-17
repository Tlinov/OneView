import CoreGraphics

enum CanvasGeometry {
    static func naturalPointSize(pixelSize: CGSize, backingScale: CGFloat) -> CGSize {
        let scale = max(backingScale, 1)
        return CGSize(width: pixelSize.width / scale, height: pixelSize.height / scale)
    }

    static func fittedMagnification(sourcePixelSize: CGSize, viewport: CGSize) -> CGFloat {
        guard sourcePixelSize.width > 0, sourcePixelSize.height > 0 else { return 1 }
        return min(
            viewport.width / sourcePixelSize.width,
            viewport.height / sourcePixelSize.height
        )
    }
}
