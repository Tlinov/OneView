import Foundation

@MainActor
package struct RasterPresentation {
    package let container: RasterContainer
    package let frame: RasterFrame
    package let playbackSession: RasterPlaybackSession

    package init(decode: RasterDecode, playbackSession: RasterPlaybackSession) {
        container = decode.container
        frame = decode.frame
        self.playbackSession = playbackSession
    }

    package var decode: RasterDecode {
        RasterDecode(container: container, frame: frame)
    }

    package var playback: AnimationPlayback {
        playbackSession.playback
    }
}

@MainActor
package enum PreparedPresentation {
    case raster(RasterPresentation)
    case pdf(PDFPresentationController)
    case svg(SVGPresentationController)
    case video(VideoPlaybackController)
    case text(TextPresentationController)
    case systemPreview(SystemPreviewController)

    package var capabilities: PresentationCapabilities {
        switch self {
        case let .raster(presentation):
            let container = presentation.container
            let pagination = container.isPaginated
                ? PresentationPaginationCapability(
                    count: container.frameCount
                )
                : nil
            let playback = container.isAnimated
                ? PresentationPlaybackCapability.discreteFrames(
                    count: container.frameCount
                )
                : nil
            return PresentationCapabilities(
                geometry: container.sourceGeometry,
                zoom: .pixel,
                pagination: pagination,
                playback: playback,
                editing: nil,
                interaction: .media,
                copyRepresentations: [.bitmap, .file]
            )
        case let .pdf(presentation):
            return PresentationCapabilities(
                geometry: presentation.sourceGeometry,
                zoom: .vector,
                pagination: PresentationPaginationCapability(count: presentation.pageCount),
                playback: nil,
                editing: nil,
                interaction: .selectableDocument,
                copyRepresentations: [.text, .file]
            )
        case let .svg(presentation):
            return PresentationCapabilities(
                geometry: presentation.source.sourceGeometry,
                zoom: .vector,
                pagination: nil,
                playback: presentation.hasAnimation
                    ? .authored
                    : nil,
                editing: nil,
                interaction: presentation.hasInteractiveDocument
                    ? .interactiveDocument
                    : .media,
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
        case let .systemPreview(presentation):
            return PresentationCapabilities(
                geometry: presentation.sourceGeometry,
                zoom: .system,
                pagination: nil,
                playback: nil,
                editing: nil,
                interaction: .systemDocument,
                copyRepresentations: [.file]
            )
        }
    }

    package func invalidate() {
        switch self {
        case let .raster(presentation):
            presentation.playbackSession.invalidate()
        case let .pdf(presentation):
            presentation.invalidate()
        case let .svg(presentation):
            presentation.invalidate()
        case let .video(playback):
            playback.invalidate()
        case let .text(presentation):
            presentation.invalidate()
        case let .systemPreview(presentation):
            presentation.invalidate()
        }
    }

    package func sharesLifecycleOwner(with other: PreparedPresentation) -> Bool {
        switch (self, other) {
        case let (.raster(lhs), .raster(rhs)):
            lhs.playbackSession === rhs.playbackSession
        case let (.pdf(lhs), .pdf(rhs)):
            lhs === rhs
        case let (.svg(lhs), .svg(rhs)):
            lhs === rhs
        case let (.video(lhs), .video(rhs)):
            lhs === rhs
        case let (.text(lhs), .text(rhs)):
            lhs === rhs
        case let (.systemPreview(lhs), .systemPreview(rhs)):
            lhs === rhs
        default:
            false
        }
    }
}

package struct PresentationCapabilities: Equatable {
    package let geometry: ImageSourceGeometry?
    package let zoom: PresentationZoomCapability
    package let pagination: PresentationPaginationCapability?
    package let playback: PresentationPlaybackCapability?
    package let editing: PresentationEditingCapability?
    package let interaction: PresentationInteractionCapability
    package let copyRepresentations: PresentationCopyRepresentations
}

package enum PresentationZoomCapability: Equatable {
    case none
    case pixel
    case vector
    case document
    case system
}

package struct PresentationPaginationCapability: Equatable {
    package let count: Int
}

package enum PresentationPlaybackCapability: Equatable {
    case discreteFrames(count: Int)
    case authored
    case continuous
}

package enum PresentationEditingCapability: Equatable {
    case source
}

package enum PresentationInteractionCapability: Equatable {
    case media
    case interactiveDocument
    case selectableDocument
    case editableDocument
    case systemDocument
}

package struct PresentationCopyRepresentations: OptionSet, Equatable {
    package let rawValue: Int

    package init(rawValue: Int) {
        self.rawValue = rawValue
    }

    package static let bitmap = Self(rawValue: 1 << 0)
    package static let svgSource = Self(rawValue: 1 << 1)
    package static let text = Self(rawValue: 1 << 2)
    package static let file = Self(rawValue: 1 << 3)
}
