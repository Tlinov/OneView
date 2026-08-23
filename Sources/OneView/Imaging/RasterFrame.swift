import CoreGraphics
import Foundation

/// The source container owns meaning that is stable across decoded frames.
/// A frame duration is therefore data for an animation frame, never the test
/// that decides whether the whole file is an animation or a paged document.
struct RasterContainer: Equatable {
    let sourceGeometry: ImageSourceGeometry
    let formatName: String
    let frameCount: Int
    let temporalModel: RasterTemporalModel
    let colorMetadata: RasterColorMetadata

    init(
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

    var isAnimated: Bool {
        if case .animation = temporalModel { return true }
        return false
    }

    var isPaginated: Bool {
        if case .pages = temporalModel { return true }
        return false
    }

    func replacingSourceGeometry(_ sourceGeometry: ImageSourceGeometry) -> RasterContainer {
        RasterContainer(
            sourceGeometry: sourceGeometry,
            formatName: formatName,
            frameCount: frameCount,
            temporalModel: temporalModel,
            colorMetadata: colorMetadata
        )
    }
}

enum RasterTemporalModel: Equatable {
    case still
    case animation(RasterFrameTimeline)
    case pages(count: Int)
}

struct RasterFrameTimeline: Equatable {
    let count: Int

    init(count: Int) {
        self.count = max(count, 1)
    }
}

struct RasterColorMetadata: Equatable {
    static let unknown = RasterColorMetadata(
        colorSpaceName: nil,
        bitsPerComponent: nil,
        usesExtendedRange: false
    )

    let colorSpaceName: String?
    let bitsPerComponent: Int?
    let usesExtendedRange: Bool
}

/// One concrete display-tier bitmap. It deliberately does not describe the
/// source container, pagination, or playback by inference.
struct RasterFrame: @unchecked Sendable {
    let image: CGImage
    let index: Int
    let duration: TimeInterval?
}

/// The decoder's atomic result keeps the independently owned container and
/// frame together while they cross actor and cache boundaries.
struct RasterDecode: @unchecked Sendable {
    let container: RasterContainer
    let frame: RasterFrame
    let effectiveMaxPixelSize: Int

    init(
        container: RasterContainer,
        frame: RasterFrame,
        effectiveMaxPixelSize: Int? = nil
    ) {
        self.container = container
        self.frame = frame
        self.effectiveMaxPixelSize = effectiveMaxPixelSize
            ?? max(frame.image.width, frame.image.height)
    }

    init(
        image: CGImage,
        sourceGeometry: ImageSourceGeometry,
        formatName: String,
        frameIndex: Int,
        frameCount: Int,
        frameDuration: TimeInterval?,
        temporalModel: RasterTemporalModel,
        effectiveMaxPixelSize: Int? = nil
    ) {
        container = RasterContainer(
            sourceGeometry: sourceGeometry,
            formatName: formatName,
            frameCount: frameCount,
            temporalModel: temporalModel,
            colorMetadata: RasterColorMetadata(
                colorSpaceName: image.colorSpace?.name as String?,
                bitsPerComponent: image.bitsPerComponent,
                usesExtendedRange: image.bitsPerComponent > 8
            )
        )
        frame = RasterFrame(image: image, index: frameIndex, duration: frameDuration)
        self.effectiveMaxPixelSize = effectiveMaxPixelSize ?? max(image.width, image.height)
    }

    var image: CGImage {
        frame.image
    }

    var sourceGeometry: ImageSourceGeometry {
        container.sourceGeometry
    }

    var formatName: String {
        container.formatName
    }

    var frameIndex: Int {
        frame.index
    }

    var frameCount: Int {
        container.frameCount
    }

    var frameDuration: TimeInterval? {
        frame.duration
    }

    var isAnimated: Bool {
        container.isAnimated
    }

    var isPaginated: Bool {
        container.isPaginated
    }

    func replacingSourceGeometry(_ sourceGeometry: ImageSourceGeometry) -> RasterDecode {
        RasterDecode(
            container: container.replacingSourceGeometry(sourceGeometry),
            frame: frame,
            effectiveMaxPixelSize: effectiveMaxPixelSize
        )
    }
}
