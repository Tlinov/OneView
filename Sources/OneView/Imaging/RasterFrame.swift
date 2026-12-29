import CoreGraphics
import Foundation

/// The source container owns meaning that is stable across decoded frames.
/// A frame duration is therefore data for an animation frame, never the test
/// that decides whether the whole file is an animation or a paged document.
package struct RasterContainer: Equatable {
    package let sourceGeometry: ImageSourceGeometry
    package let formatName: String
    package let frameCount: Int
    package let temporalModel: RasterTemporalModel
    package let colorMetadata: RasterColorMetadata

    package init(
        sourceGeometry: ImageSourceGeometry,
        formatName: String,
        frameCount: Int,
        temporalModel: RasterTemporalModel,
        colorMetadata: RasterColorMetadata = .unknown
    ) {
        self.sourceGeometry = sourceGeometry
        self.formatName = formatName
        self.frameCount = max(frameCount, 1)
        self.temporalModel = temporalModel
        self.colorMetadata = colorMetadata
    }

    package var isAnimated: Bool {
        if case .animation = temporalModel { return true }
        return false
    }

    package var isPaginated: Bool {
        if case .pages = temporalModel { return true }
        return false
    }

    package func replacingSourceGeometry(_ sourceGeometry: ImageSourceGeometry) -> RasterContainer {
        RasterContainer(
            sourceGeometry: sourceGeometry,
            formatName: formatName,
            frameCount: frameCount,
            temporalModel: temporalModel,
            colorMetadata: colorMetadata
        )
    }
}

package enum RasterTemporalModel: Equatable {
    case still
    case animation(RasterFrameTimeline)
    case pages(count: Int)
}

package struct RasterFrameTimeline: Equatable {
    package let count: Int

    package init(count: Int) {
        self.count = max(count, 1)
    }
}

package struct RasterColorMetadata: Equatable {
    package static let unknown = RasterColorMetadata(
        colorSpaceName: nil,
        bitsPerComponent: nil,
        usesExtendedRange: false
    )

    package let colorSpaceName: String?
    package let bitsPerComponent: Int?
    package let usesExtendedRange: Bool
}

/// One concrete display-tier bitmap. It deliberately does not describe the
/// source container, pagination, or playback by inference.
package struct RasterFrame: @unchecked Sendable {
    package let image: CGImage
    package let index: Int
    package let duration: TimeInterval?
}

/// The decoder's atomic result keeps the independently owned container and
/// frame together while they cross actor and cache boundaries.
package struct RasterDecode {
    package let container: RasterContainer
    package let frame: RasterFrame
    /// Assigned by the pipeline only after checking which source produced the pixels.
    package let sourceIdentity: FileContentFingerprint.Identity?
    package var sourceFingerprint: String? {
        sourceIdentity?.fingerprint
    }

    package let effectiveMaxPixelSize: Int
    /// The decoder guarantees that a larger request would use the same pixel plan.
    package let isAtResolutionLimit: Bool

    package init(
        container: RasterContainer,
        frame: RasterFrame,
        effectiveMaxPixelSize: Int? = nil,
        isAtResolutionLimit: Bool = false,
        sourceIdentity: FileContentFingerprint.Identity? = nil
    ) {
        self.container = container
        self.frame = frame
        self.isAtResolutionLimit = isAtResolutionLimit
        self.sourceIdentity = sourceIdentity
        self.effectiveMaxPixelSize = effectiveMaxPixelSize
            ?? max(frame.image.width, frame.image.height)
    }

    package init(
        image: CGImage,
        sourceGeometry: ImageSourceGeometry,
        formatName: String,
        frameIndex: Int,
        frameCount: Int,
        frameDuration: TimeInterval?,
        temporalModel: RasterTemporalModel,
        effectiveMaxPixelSize: Int? = nil
    ) {
        let container = RasterContainer(
            sourceGeometry: sourceGeometry,
            formatName: formatName,
            frameCount: frameCount,
            temporalModel: temporalModel,
            colorMetadata: RasterColorMetadata(
                colorSpaceName: image.colorSpace?.name as String?,
                bitsPerComponent: image.bitsPerComponent,
                usesExtendedRange: image.contentHeadroom > 1
            )
        )
        self.init(
            container: container,
            frame: RasterFrame(image: image, index: frameIndex, duration: frameDuration),
            effectiveMaxPixelSize: effectiveMaxPixelSize
        )
    }

    package var image: CGImage {
        frame.image
    }

    package var sourceGeometry: ImageSourceGeometry {
        container.sourceGeometry
    }

    package var formatName: String {
        container.formatName
    }

    package var frameIndex: Int {
        frame.index
    }

    package var frameCount: Int {
        container.frameCount
    }

    package var frameDuration: TimeInterval? {
        frame.duration
    }

    package var isAnimated: Bool {
        container.isAnimated
    }

    package var isPaginated: Bool {
        container.isPaginated
    }

    package func replacingSourceGeometry(_ sourceGeometry: ImageSourceGeometry) -> RasterDecode {
        RasterDecode(
            container: container.replacingSourceGeometry(sourceGeometry),
            frame: frame,
            effectiveMaxPixelSize: effectiveMaxPixelSize,
            isAtResolutionLimit: isAtResolutionLimit,
            sourceIdentity: sourceIdentity
        )
    }

    package func rebindingSource(afterMoveTo url: URL) -> RasterDecode? {
        guard let before = sourceIdentity?.metadata?.renameStableIdentity else { return nil }
        let after = FileContentFingerprint.identity(for: url)
        guard before == after.metadata?.renameStableIdentity else { return nil }
        return identifyingSource(after)
    }

    func identifyingSource(_ identity: FileContentFingerprint.Identity) -> RasterDecode {
        RasterDecode(
            container: container,
            frame: frame,
            effectiveMaxPixelSize: effectiveMaxPixelSize,
            isAtResolutionLimit: isAtResolutionLimit,
            sourceIdentity: identity
        )
    }
}
