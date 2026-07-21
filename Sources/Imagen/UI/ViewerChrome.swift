import SwiftUI

enum ViewerChromeContent {
    case image(DecodedImage)
    case video(VideoPlaybackController)
    case text(EditableTextDocument)
}

struct ViewerChrome: View {
    @EnvironmentObject private var viewer: ViewerModel
    @State private var showsDetails = false
    let asset: ImageAsset
    let content: ViewerChromeContent

    var body: some View {
        Group {
            if viewer.showsChrome {
                ZStack {
                    VStack {
                        fileTitle
                        Spacer()
                        ViewerBottomBar(asset: asset, content: content)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 11)
                    .padding(.bottom, 14)

                    documentPageRail
                }
                .allowsHitTesting(true)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: viewer.showsChrome)
    }

    private var fileTitle: some View {
        HStack(spacing: 8) {
            fileName
                .padding(.leading, 70)
            detailsButton
            Spacer()
        }
    }

    private var fileName: some View {
        Text(asset.name)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .contentShape(Capsule())
            .onTapGesture {
                viewer.revealInFinder(asset)
            }
            .gesture(WindowDragGesture())
            .allowsWindowActivationEvents()
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                viewer.revealInFinder(asset)
            }
            .glassEffect(.regular.interactive(), in: Capsule())
            .help("Показать в Finder")
    }

    private var detailsButton: some View {
        MediaDetailsButton {
            showsDetails.toggle()
        }
        .popover(isPresented: $showsDetails, arrowEdge: .bottom) {
            MediaDetailsPanel(asset: asset, content: content)
        }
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
                            selection: decoded.frameIndex,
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

struct MediaDetailsButton: View {
    let action: () -> Void

    var body: some View {
        Button {
            action()
        } label: {
            Image(systemName: "info")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .allowsWindowActivationEvents()
        .accessibilityLabel("Сведения о файле")
        .help("Сведения о файле")
    }
}
