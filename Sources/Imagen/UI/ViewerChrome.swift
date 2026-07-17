import SwiftUI

enum ViewerChromeContent {
    case image(DecodedImage)
    case video(VideoPlaybackController)
}

struct ViewerChrome: View {
    @EnvironmentObject private var viewer: ViewerModel
    let asset: ImageAsset
    let content: ViewerChromeContent

    var body: some View {
        Group {
            if viewer.showsChrome {
                VStack {
                    fileTitle
                    Spacer()
                    ViewerBottomBar(asset: asset, content: content)
                }
                .padding(.horizontal, 18)
                .padding(.top, 11)
                .padding(.bottom, 14)
                .allowsHitTesting(true)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: viewer.showsChrome)
    }

    private var fileTitle: some View {
        HStack {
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
                .padding(.leading, 70)
            Spacer()
        }
    }
}
