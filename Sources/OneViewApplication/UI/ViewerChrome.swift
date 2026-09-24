import OneView
import SwiftUI

struct ViewerChrome: View {
    @EnvironmentObject private var viewer: ViewerModel
    let asset: ImageAsset
    let presentation: PreparedPresentation?

    var body: some View {
        Group {
            if viewer.showsChrome {
                ZStack {
                    switch (presentation, playbackChromePlacement) {
                    case let (.text(textPresentation)?, _):
                        TextDocumentViewerChrome(
                            presentation: textPresentation,
                            asset: asset
                        )
                    case let (.raster(raster)?, .playbackOverlay):
                        AnimatedRasterViewerChrome(
                            asset: asset,
                            presentation: raster,
                            select: { viewer.showFrame(at: $0) },
                            togglePlayback: viewer.togglePlayback
                        )
                    case let (.svg(svg)?, _):
                        SVGViewerChrome(
                            asset: asset,
                            presentation: svg,
                            togglePlayback: viewer.togglePlayback
                        )
                    case let (.video(video)?, .playbackOverlay):
                        ContinuousVideoViewerChrome(
                            asset: asset,
                            presentation: video
                        )
                    default:
                        EmptyView()
                    }

                    documentPageRail
                }
                .allowsHitTesting(true)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: viewer.showsChrome)
    }

    @ViewBuilder
    private var documentPageRail: some View {
        if let pagination = paginationContext {
            GeometryReader { geometry in
                if let layout = DocumentPageRailLayout(
                    containerSize: geometry.size,
                    pageCount: pagination.count
                ) {
                    HStack(alignment: .top) {
                        DocumentPageRail(
                            asset: asset,
                            selection: viewer.pageTargetIndex,
                            count: pagination.count,
                            previews: viewer.documentPagePreviews,
                            layout: layout
                        )
                        Spacer()
                    }
                    .padding(.leading, 12)
                    .padding(.top, DocumentPageRailLayout.topClearance)
                    .frame(
                        width: geometry.size.width,
                        height: geometry.size.height,
                        alignment: .topLeading
                    )
                }
            }
            .transition(.move(edge: .leading).combined(with: .opacity))
        }
    }

    private var paginationContext: PresentationPaginationCapability? {
        guard case .raster = presentation else { return nil }
        return presentation?.capabilities.pagination
    }

    private var playbackChromePlacement: ViewerPlaybackChromePlacement {
        ViewerPlaybackChromePolicy.placement(for: presentation?.capabilities.playback)
    }
}

private struct SVGViewerChrome: View {
    @ObservedObject var presentation: SVGPresentationController
    let asset: ImageAsset
    let togglePlayback: () -> Void

    init(
        asset: ImageAsset,
        presentation: SVGPresentationController,
        togglePlayback: @escaping () -> Void
    ) {
        self.asset = asset
        self.presentation = presentation
        self.togglePlayback = togglePlayback
    }

    var body: some View {
        let preparedPresentation = PreparedPresentation.svg(presentation)
        switch ViewerPlaybackChromePolicy.placement(
            for: preparedPresentation.capabilities.playback
        ) {
        case .playbackOverlay:
            AuthoredSVGViewerChrome(
                asset: asset,
                presentation: presentation,
                togglePlayback: togglePlayback
            )
        case .none:
            EmptyView()
        }
    }
}

enum ViewerPlaybackChromePlacement: Equatable {
    case none
    case playbackOverlay
}

enum ViewerPlaybackChromePolicy {
    static func placement(
        for playback: PresentationPlaybackCapability?
    ) -> ViewerPlaybackChromePlacement {
        switch playback {
        case .discreteFrames?, .authored?, .continuous?: .playbackOverlay
        case nil: .none
        }
    }
}
