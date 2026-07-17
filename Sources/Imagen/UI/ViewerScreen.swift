import SwiftUI

struct ViewerScreen: View {
    let viewer: ViewerModel
    @ObservedObject var controls: ViewerControls
    @State private var isDropTargeted = false
    @State private var presentedState: ViewerModel.State
    let resizeWindow: (CGFloat) -> Bool
    let didAppear: () -> Void

    init(
        viewer: ViewerModel,
        controls: ViewerControls,
        resizeWindow: @escaping (CGFloat) -> Bool,
        didAppear: @escaping () -> Void
    ) {
        self.viewer = viewer
        self.controls = controls
        self.resizeWindow = resizeWindow
        self.didAppear = didAppear
        _presentedState = State(initialValue: viewer.state)
    }

    var body: some View {
        ZStack {
            Color(white: 0.12)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            switch presentedState {
            case let .ready(asset, decoded):
                ViewerChrome(asset: asset, content: .image(decoded))
                    .transition(.opacity)
            case let .video(asset, playback):
                ViewerChrome(asset: asset, content: .video(playback))
                    .transition(.opacity)
            default:
                EmptyView()
            }

            if isDropTargeted {
                dropHighlight
            }
        }
        .ignoresSafeArea()
        .onAppear(perform: didAppear)
        .onReceive(viewer.$state) { presentedState = $0 }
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
        switch presentedState {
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
                navigateHorizontally: navigateHorizontally,
                requestRender: viewer.requestRender,
                accessibilityName: asset.name
            )
            .id(asset.id)
            .contentShape(Rectangle())
            .onTapGesture {
                viewer.toggleChrome()
            }
        case let .video(asset, playback):
            VideoCanvas(
                player: playback.player,
                navigateHorizontally: navigateHorizontally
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

    private func navigateHorizontally(_ direction: HorizontalNavigationDirection) {
        switch direction {
        case .previous: viewer.showPrevious()
        case .next: viewer.showNext()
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
