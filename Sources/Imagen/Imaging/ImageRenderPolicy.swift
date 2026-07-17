import CoreGraphics

enum ImageRenderPolicy {
    static let defaultPreviewMaxPixelSize = 6144
    static let prefetchMaxPixelSize = 2048

    static func constrainedSize(source: CGSize, maxPixelSize: Int) -> CGSize {
        guard source.width > 0, source.height > 0 else { return .zero }
        let longest = max(source.width, source.height)
        guard longest > CGFloat(maxPixelSize) else { return source }
        let scale = CGFloat(maxPixelSize) / longest
        return CGSize(width: source.width * scale, height: source.height * scale)
    }
}
