import CoreGraphics

enum ImageRenderPolicy {
    static let prefetchMaxPixelSize = 2048
    static let maximumDecodePixelSize = 8192

    private static let decodeSteps = [1024, 1536, 2048, 3072, 4096, 6144, maximumDecodePixelSize]

    static func decodeBudget(viewport: CGSize, backingScale: CGFloat) -> Int {
        let required = Int(ceil(max(viewport.width, viewport.height) * max(backingScale, 1)))
        return steppedBudget(required)
    }

    static func decodeBudget(
        sourceGeometry: ImageSourceGeometry,
        magnification: CGFloat,
        backingScale: CGFloat = 1
    ) -> Int {
        let sourceSize = sourceGeometry.size
        let sourceMaximum = Int(ceil(max(sourceSize.width, sourceSize.height)))
        guard sourceMaximum > 0, magnification.isFinite, magnification > 0 else {
            return prefetchMaxPixelSize
        }
        let pixelScale = sourceGeometry.isResolutionIndependent ? max(backingScale, 1) : 1
        let required = Int(ceil(CGFloat(sourceMaximum) * magnification * pixelScale))
        let budget = steppedBudget(required)
        return sourceGeometry.isResolutionIndependent ? budget : min(sourceMaximum, budget)
    }

    static func constrainedSize(source: CGSize, maxPixelSize: Int) -> CGSize {
        guard source.width > 0, source.height > 0 else { return .zero }
        let longest = max(source.width, source.height)
        guard longest > CGFloat(maxPixelSize) else { return source }
        let scale = CGFloat(maxPixelSize) / longest
        return CGSize(width: source.width * scale, height: source.height * scale)
    }

    private static func steppedBudget(_ required: Int) -> Int {
        let safeRequired = max(required, decodeSteps[0])
        return decodeSteps.first(where: { $0 >= safeRequired }) ?? maximumDecodePixelSize
    }
}
