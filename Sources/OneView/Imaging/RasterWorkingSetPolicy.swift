import CoreGraphics
import Foundation
import UniformTypeIdentifiers

struct RasterDecodePlan: Equatable {
    let effectiveMaxPixelSize: Int
    let expectedRasterBytes: Int
    let reservedWorkingBytes: Int
}

/// Converts a requested raster tier into the highest tier whose decoded image
/// and format-specific ImageIO working set fit the process memory contract.
struct RasterWorkingSetPolicy {
    static let standard = RasterWorkingSetPolicy(
        maximumWorkingBytes: min(
            768 * 1024 * 1024,
            PresentationMemoryBudget.Limits.current.maximumTransientBytes
        )
    )

    let maximumWorkingBytes: Int

    init(maximumWorkingBytes: Int) {
        self.maximumWorkingBytes = max(maximumWorkingBytes, 4096)
    }

    func plan(
        sourcePixelSize: CGSize,
        requestedMaxPixelSize: Int,
        typeIdentifier: String?,
        filenameExtension: String,
        sourceBitsPerComponent: Int = 8,
        hasExtendedRangeAuxiliaryData: Bool = false
    ) -> RasterDecodePlan {
        let profile = memoryProfile(
            typeIdentifier: typeIdentifier,
            filenameExtension: filenameExtension,
            sourceBitsPerComponent: sourceBitsPerComponent,
            hasExtendedRangeAuxiliaryData: hasExtendedRangeAuxiliaryData
        )
        let maximumPixels = min(
            ImageRenderPolicy.maximumVisibleRasterBytes / profile.decodedBytesPerPixel,
            maximumWorkingBytes / profile.workingBytesPerPixel
        )
        let memoryEdge = maximumLongEdge(
            sourcePixelSize: sourcePixelSize,
            maximumPixels: maximumPixels
        )
        let sourceEdge = Int(ceil(max(sourcePixelSize.width, sourcePixelSize.height)))
        let effectiveEdge = max(
            min(
                max(requestedMaxPixelSize, 1),
                sourceEdge > 0 ? sourceEdge : Int.max,
                memoryEdge
            ),
            1
        )
        let rasterBytes = expectedRasterBytes(
            sourcePixelSize: sourcePixelSize,
            maximumEdge: effectiveEdge,
            decodedBytesPerPixel: profile.decodedBytesPerPixel
        )
        let pixelCount = max(rasterBytes / profile.decodedBytesPerPixel, 1)
        return RasterDecodePlan(
            effectiveMaxPixelSize: effectiveEdge,
            expectedRasterBytes: rasterBytes,
            reservedWorkingBytes: min(
                multipliedWithoutOverflow(pixelCount, profile.workingBytesPerPixel),
                maximumWorkingBytes
            )
        )
    }

    private func memoryProfile(
        typeIdentifier: String?,
        filenameExtension: String,
        sourceBitsPerComponent: Int,
        hasExtendedRangeAuxiliaryData: Bool
    ) -> RasterMemoryProfile {
        let ext = filenameExtension.lowercased()
        if ["psb", "psd"].contains(ext) {
            return RasterMemoryProfile(decodedBytesPerPixel: 16, workingBytesPerPixel: 96)
        }
        let rawType = UTType(importedAs: "public.camera-raw-image")
        if typeIdentifier.flatMap(UTType.init)?.conforms(to: rawType) == true {
            return RasterMemoryProfile(decodedBytesPerPixel: 16, workingBytesPerPixel: 64)
        }
        if sourceBitsPerComponent > 8 || hasExtendedRangeAuxiliaryData {
            return RasterMemoryProfile(decodedBytesPerPixel: 16, workingBytesPerPixel: 32)
        }
        return RasterMemoryProfile(decodedBytesPerPixel: 4, workingBytesPerPixel: 8)
    }

    private func maximumLongEdge(
        sourcePixelSize: CGSize,
        maximumPixels: Int
    ) -> Int {
        let longest = max(sourcePixelSize.width, sourcePixelSize.height)
        let shortest = min(sourcePixelSize.width, sourcePixelSize.height)
        guard longest.isFinite, shortest.isFinite, longest > 0, shortest > 0 else {
            return max(Int(sqrt(Double(max(maximumPixels, 1)))), 1)
        }
        let aspect = Double(shortest / longest)
        let pixels = Double(max(maximumPixels, 1))
        return max(Int(sqrt(pixels / aspect).rounded(.down)), 1)
    }

    private func expectedRasterBytes(
        sourcePixelSize: CGSize,
        maximumEdge: Int,
        decodedBytesPerPixel: Int
    ) -> Int {
        let constrained = ImageRenderPolicy.constrainedSize(
            source: sourcePixelSize,
            maxPixelSize: maximumEdge
        )
        let width = max(Int(ceil(constrained.width)), 1)
        let height = max(Int(ceil(constrained.height)), 1)
        return multipliedWithoutOverflow(
            multipliedWithoutOverflow(width, height),
            decodedBytesPerPixel
        )
    }

    private func multipliedWithoutOverflow(_ lhs: Int, _ rhs: Int) -> Int {
        let (value, overflow) = lhs.multipliedReportingOverflow(by: rhs)
        return overflow ? Int.max : max(value, 1)
    }
}

private struct RasterMemoryProfile {
    let decodedBytesPerPixel: Int
    let workingBytesPerPixel: Int
}
