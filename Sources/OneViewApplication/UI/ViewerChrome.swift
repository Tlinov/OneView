import OneView
import SwiftUI

struct ViewerChrome: View {
    @EnvironmentObject private var viewer: ViewerModel
    let asset: ImageAsset
    let presentation: PreparedPresentation?

    var body: some View {
        ZStack {
            if case let .text(textPresentation)? = presentation {
                TextDocumentViewerChrome(
                    presentation: textPresentation,
                    asset: asset
                )
            }

            Group {
                if viewer.showsBottomChrome {
                    bottomPlaybackChrome
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.18), value: viewer.showsBottomChrome)

            leadingPageChrome
        }
        .allowsHitTesting(true)
    }

    @ViewBuilder
    private var bottomPlaybackChrome: some View {
        switch (presentation, playbackChromePlacement) {
        case let (.raster(raster)?, .playbackOverlay):
            AnimatedRasterViewerChrome(
                asset: asset,
                presentation: raster,
                select: { viewer.showFrame(at: $0) },
                togglePlayback: viewer.togglePlayback,
                onScrubbingChanged: { viewer.setPlaybackScrubbing($0) }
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
                presentation: video,
                onScrubbingChanged: { viewer.setPlaybackScrubbing($0) }
            )
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var leadingPageChrome: some View {
        switch presentation {
        case let .pdf(pdf)? where pdf.pageCount > 1:
            PDFLeadingPageChrome(presentation: pdf)
        case let .raster(raster)? where raster.container.isPaginated && raster.container.frameCount > 1:
            DocumentPageChromeOverlay(
                source: .raster(
                    asset: asset,
                    count: raster.container.frameCount,
                    previews: viewer.documentPagePreviews
                ),
                selection: viewer.pageTargetIndex,
                onSelectPage: { viewer.showFrame(at: $0) }
            )
        default:
            EmptyView()
        }
    }

    private var playbackChromePlacement: ViewerPlaybackChromePlacement {
        ViewerPlaybackChromePolicy.placement(for: presentation?.capabilities.playback)
    }
}

private struct PDFLeadingPageChrome: View {
    @ObservedObject var presentation: PDFPresentationController

    var body: some View {
        DocumentPageChromeOverlay(
            source: .pdf(presentation),
            selection: presentation.pageIndex,
            onSelectPage: { index in
                presentation.selectPage(at: index)
                presentation.restoreKeyboardFocus()
            }
        )
    }
}

private struct DocumentPageChromeOverlay: View {
    @EnvironmentObject private var viewer: ViewerModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let source: DocumentPageRailSource
    let selection: Int
    let onSelectPage: (Int) -> Void

    var body: some View {
        GeometryReader { geometry in
            let indicatorLayout = DocumentPageIndicatorLayout(
                containerSize: geometry.size,
                pageCount: source.count,
                currentPage: selection
            )
            let railLayout = DocumentPageRailLayout(
                containerSize: geometry.size,
                pageCount: source.count
            )
            let isIndicatorVisible = viewer.showsLeadingPageIndicator
            let isRailVisible = viewer.showsLeadingChrome
            ZStack(alignment: .leading) {
                if let indicatorLayout {
                    DocumentPageIndicator(
                        isLightDocumentSurface: source.isLightDocumentSurface,
                        layout: indicatorLayout
                    )
                    .padding(.leading, 8)
                    .opacity(isIndicatorVisible ? 1 : 0)
                    .offset(x: (!isIndicatorVisible && !reduceMotion) ? 8 : 0)
                    .scaleEffect((!isIndicatorVisible && !reduceMotion) ? 0.92 : 1, anchor: .leading)
                    .animation(leadingAnimation(showing: isIndicatorVisible), value: isIndicatorVisible)
                }

                if let railLayout {
                    DocumentPageRail(
                        source: source,
                        selection: selection,
                        layout: railLayout,
                        isVisible: isRailVisible,
                        onSelectPage: onSelectPage
                    )
                    .padding(.leading, 10)
                    .padding(.top, DocumentPageRailLayout.topClearance)
                    .padding(.bottom, DocumentPageRailLayout.bottomClearance)
                    .opacity(isRailVisible ? 1 : 0)
                    .offset(x: (!isRailVisible && !reduceMotion) ? -20 : 0)
                    .scaleEffect((!isRailVisible && !reduceMotion) ? 0.965 : 1, anchor: .leading)
                    .allowsHitTesting(isRailVisible)
                    .accessibilityHidden(!isRailVisible)
                    .animation(leadingAnimation(showing: isRailVisible), value: isRailVisible)
                }
            }
            .frame(
                width: geometry.size.width,
                height: geometry.size.height,
                alignment: .leading
            )
        }
    }

    private func leadingAnimation(showing: Bool) -> Animation {
        if reduceMotion {
            return .easeOut(duration: 0.12)
        }
        return showing
            ? .spring(duration: 0.28, bounce: 0)
            : .spring(duration: 0.21, bounce: 0)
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
