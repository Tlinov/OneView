import CoreGraphics

package enum ImageRenderPolicy {
    package static let prefetchMaxPixelSize = 2048
    /// A visible decode may grow past legacy fixed dimensions, but never past
    /// this decoded-pixel budget. The longest edge is derived from aspect ratio.
    static let maximumVisibleRasterBytes = 256 * 1024 * 1024
    /// Neighbor prefetch deliberately stays at the preview tier so one warm
    /// frame remains a modest participant in the process retained-byte budget.
    package static let maximumCacheablePrefetchPixelSize = prefetchMaxPixelSize

    private static let decodeSteps = [1024, 1536, 2048, 3072, 4096, 6144, 8192]
    private static let decodedBytesPerPixel = 4

    package static func decodeBudget(viewport: CGSize, backingScale: CGFloat) -> Int {
        let required = Int(ceil(max(viewport.width, viewport.height) * max(backingScale, 1)))
        let maximum = maximumLongEdge(
            for: viewport,
            byteBudget: maximumVisibleRasterBytes
        )
        return steppedBudget(required, maximum: maximum)
    }

    package static func decodeBudget(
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
        let memoryMaximum = maximumLongEdge(
            for: sourceSize,
            byteBudget: maximumVisibleRasterBytes
        )
        let maximum = sourceGeometry.isResolutionIndependent
            ? memoryMaximum
            : min(sourceMaximum, memoryMaximum)
        let budget = steppedBudget(required, maximum: maximum)
        return sourceGeometry.isResolutionIndependent ? budget : min(sourceMaximum, budget)
    }

    static func constrainedSize(source: CGSize, maxPixelSize: Int) -> CGSize {
        guard source.width > 0, source.height > 0 else { return .zero }
        let longest = max(source.width, source.height)
        guard longest > CGFloat(maxPixelSize) else { return source }
        let scale = CGFloat(maxPixelSize) / longest
        return CGSize(width: source.width * scale, height: source.height * scale)
    }

    private static func steppedBudget(_ required: Int, maximum: Int) -> Int {
        let safeMaximum = max(maximum, 1)
        let safeRequired = min(max(required, decodeSteps[0]), safeMaximum)
        if let step = decodeSteps.first(where: { $0 >= safeRequired }) {
            return min(step, safeMaximum)
        }

        var step = decodeSteps.last ?? safeRequired
        while step < safeRequired {
            let grown = Int(ceil(CGFloat(step) * 1.5 / 512)) * 512
            guard grown > step else { return safeMaximum }
            step = min(grown, safeMaximum)
        }
        return step
    }

    private static func maximumLongEdge(for size: CGSize, byteBudget: Int) -> Int {
        let longest = max(size.width, size.height)
        let shortest = min(size.width, size.height)
        guard longest.isFinite, shortest.isFinite, longest > 0, shortest > 0 else {
            return prefetchMaxPixelSize
        }
        let aspect = shortest / longest
        let pixels = CGFloat(max(byteBudget, 1) / decodedBytesPerPixel)
        let edge = sqrt(pixels / aspect)
        return max(Int(edge.rounded(.down)), 1)
    }
}
