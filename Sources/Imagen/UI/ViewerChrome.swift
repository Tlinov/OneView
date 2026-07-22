import SwiftUI

enum ViewerChromeContent {
    case image(DecodedImage)
    case video(VideoPlaybackController)
    case text(EditableTextDocument)
}

struct ViewerChrome: View {
    @EnvironmentObject private var viewer: ViewerModel
    let asset: ImageAsset
    let content: ViewerChromeContent?

    var body: some View {
        Group {
            if viewer.showsChrome {
                ZStack {
                    VStack {
                        Spacer()
                        ViewerBottomBar(asset: asset, content: content)
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 14)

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
        if case let .image(decoded) = content, decoded.isPaginated {
            GeometryReader { geometry in
                if let layout = DocumentPageRailLayout(
                    containerSize: geometry.size,
                    pageCount: decoded.frameCount
                ) {
                    HStack(alignment: .top) {
                        DocumentPageRail(
                            asset: asset,
                            selection: viewer.pageTargetIndex,
                            count: decoded.frameCount,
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
}
