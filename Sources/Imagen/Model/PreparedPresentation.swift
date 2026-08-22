import Foundation

@MainActor
struct RasterPresentation {
    let frame: DecodedImage
    let playback: AnimationPlayback
}

@MainActor
enum PreparedPresentation {
    case raster(RasterPresentation)
    case svg(SVGPresentationController)
    case video(VideoPlaybackController)
    case text(EditableTextDocument)

    var capabilities: PresentationCapabilities {
        switch self {
        case let .raster(presentation):
            let frame = presentation.frame
            let pagination = frame.isPaginated
                ? PresentationPaginationCapability(
                    count: frame.frameCount
                )
                : nil
            let playback = frame.isAnimated
                ? PresentationPlaybackCapability.discreteFrames(
                    count: frame.frameCount
                )
                : nil
            return PresentationCapabilities(
                geometry: frame.sourceGeometry,
                zoom: .pixel,
                pagination: pagination,
                playback: playback,
                editing: nil,
                interaction: .media,
                copyRepresentations: [.bitmap, .file]
            )
        case let .svg(presentation):
            return PresentationCapabilities(
                geometry: presentation.document.sourceGeometry,
                zoom: .vector,
                pagination: nil,
                playback: presentation.hasAnimation
                    ? .authored
                    : nil,
                editing: nil,
                interaction: .media,
                copyRepresentations: [.svgSource, .file]
            )
        case let .video(playback):
            return PresentationCapabilities(
                geometry: .pixels(playback.pixelSize),
                zoom: .none,
                pagination: nil,
                playback: .continuous,
                editing: nil,
                interaction: .media,
                copyRepresentations: [.file]
            )
        case .text:
            return PresentationCapabilities(
                geometry: nil,
                zoom: .document,
                pagination: nil,
                playback: nil,
                editing: .source,
                interaction: .editableDocument,
                copyRepresentations: [.text, .file]
            )
        }
    }

    func invalidate() {
        switch self {
        case .raster:
            break
        case let .svg(presentation):
            presentation.invalidate()
        case let .video(playback):
            playback.invalidate()
        case .text:
            break
        }
    }

    func isIdentical(to other: PreparedPresentation) -> Bool {
        switch (self, other) {
        case let (.raster(lhs), .raster(rhs)):
            lhs.playback === rhs.playback
                && lhs.frame.image === rhs.frame.image
                && lhs.frame.frameIndex == rhs.frame.frameIndex
        case let (.svg(lhs), .svg(rhs)):
            lhs === rhs
        case let (.video(lhs), .video(rhs)):
            lhs === rhs
        case let (.text(lhs), .text(rhs)):
            lhs === rhs
        default:
            false
        }
    }
}

struct PresentationCapabilities: Equatable {
    let geometry: ImageSourceGeometry?
    let zoom: PresentationZoomCapability
    let pagination: PresentationPaginationCapability?
    let playback: PresentationPlaybackCapability?
    let editing: PresentationEditingCapability?
    let interaction: PresentationInteractionCapability
    let copyRepresentations: PresentationCopyRepresentations
}

enum PresentationZoomCapability: Equatable {
    case none
    case pixel
    case vector
    case document
}

struct PresentationPaginationCapability: Equatable {
    let count: Int
}

enum PresentationPlaybackCapability: Equatable {
    case discreteFrames(count: Int)
    case authored
    case continuous
}

enum PresentationEditingCapability: Equatable {
    case source
}

enum PresentationInteractionCapability: Equatable {
    case media
    case editableDocument
}

struct PresentationCopyRepresentations: OptionSet, Equatable {
    let rawValue: Int

    static let bitmap = Self(rawValue: 1 << 0)
    static let svgSource = Self(rawValue: 1 << 1)
    static let text = Self(rawValue: 1 << 2)
    static let file = Self(rawValue: 1 << 3)
}
