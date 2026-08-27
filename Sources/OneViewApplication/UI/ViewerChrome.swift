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
                    switch presentation {
                    case let .text(textPresentation)?:
                        TextDocumentViewerChrome(
                            presentation: textPresentation,
                            asset: asset
                        )
                    case let .raster(raster)? where raster.container.isAnimated:
                        AnimatedRasterViewerChrome(
                            asset: asset,
                            presentation: raster,
                            select: { viewer.showFrame(at: $0) },
                            togglePlayback: viewer.togglePlayback
                        )
                    case .video?:
                        VStack(spacing: 0) {
                            ViewerCenteredFileTitle(
                                asset: asset,
                                presentation: presentation
                            )
                            Spacer(minLength: 0)
                        }
                    default:
                        VStack {
                            Spacer()
                            ViewerBottomBar(asset: asset, presentation: presentation)
                        }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 14)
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
        presentation?.capabilities.pagination
    }
}
