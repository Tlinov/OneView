import SwiftUI

struct ViewerScreen: View {
    @EnvironmentObject private var viewer: ViewerModel
    @EnvironmentObject private var controls: ViewerControls
    @State private var isDropTargeted = false
    let resizeWindow: (CGFloat) -> Bool

    var body: some View {
        ZStack {
            Color(white: 0.12)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if case let .ready(asset, decoded) = viewer.state {
                ViewerChrome(asset: asset, decoded: decoded)
                    .transition(.opacity)
            }

            if isDropTargeted {
                dropHighlight
            }
        }
        .ignoresSafeArea()
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: \.isFileURL) else { return false }
            viewer.open(url)
            return true
        } isTargeted: {
            isDropTargeted = $0
        }
    }

    @ViewBuilder
    private var content: some View {
        switch viewer.state {
        case .empty:
            ViewerEmptyState { viewer.presentOpenPanel() }
        case .loading:
            ProgressView()
                .controlSize(.small)
                .tint(.white.opacity(0.72))
        case let .ready(asset, decoded):
            ZoomableImageCanvas(
                image: decoded.image,
                sourcePixelSize: decoded.sourcePixelSize,
                command: controls.command,
                resizeWindow: resizeWindow,
                navigateHorizontally: { direction in
                    switch direction {
                    case .previous: viewer.showPrevious()
                    case .next: viewer.showNext()
                    }
                },
                requestRender: viewer.requestRender,
                accessibilityName: asset.name
            )
            .id(asset.id)
            .contentShape(Rectangle())
            .onTapGesture {
                viewer.toggleChrome()
            }
        case let .failed(asset, message):
            ViewerFailureState(assetName: asset.name, message: message) {
                viewer.presentOpenPanel()
            }
        }
    }

    private var dropHighlight: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .stroke(Color.white.opacity(0.58), style: StrokeStyle(lineWidth: 1.5, dash: [8, 7]))
            .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 22))
            .padding(18)
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}
