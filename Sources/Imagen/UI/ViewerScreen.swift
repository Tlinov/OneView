import SwiftUI

struct ViewerScreen: View {
    let viewer: ViewerModel
    @ObservedObject var controls: ViewerControls
    @State private var isDropTargeted = false
    @State private var presentedState: ViewerModel.State
    let resizeWindow: (CGFloat) -> CGSize?
    let didAppear: () -> Void

    init(
        viewer: ViewerModel,
        controls: ViewerControls,
        resizeWindow: @escaping (CGFloat) -> CGSize?,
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
            case let .text(asset, document):
                ViewerChrome(asset: asset, content: .text(document))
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
            HorizontalMediaNavigationSurface(navigate: navigateHorizontally) {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white.opacity(0.72))
            }
        case let .ready(asset, decoded):
            let presentationID = MediaPresentationID(asset: asset, decoded: decoded)
            ZoomableImageCanvas(
                image: decoded.image,
                presentationID: presentationID,
                sourceGeometry: decoded.sourceGeometry,
                command: controls.command,
                resizeWindow: resizeWindow,
                navigateHorizontally: navigateHorizontally,
                navigatePagesVertically: verticalPageNavigation(for: decoded),
                singleClick: viewer.toggleChrome,
                requestRender: { maxPixelSize in
                    viewer.requestRender(maxPixelSize: maxPixelSize, for: presentationID)
                },
                accessibilityName: asset.name
            )
            .id(asset.id)
        case let .video(asset, playback):
            VideoCanvas(
                player: playback.player,
                navigateHorizontally: navigateHorizontally,
                singleClick: viewer.toggleChrome
            )
            .id(asset.id)
        case let .text(_, document):
            TextDocumentCanvas(document: document, navigateHorizontally: navigateHorizontally)
        case let .failed(asset, message):
            HorizontalMediaNavigationSurface(navigate: navigateHorizontally) {
                ViewerFailureState(assetName: asset.name, message: message) {
                    viewer.presentOpenPanel()
                }
            }
        }
    }

    private func navigateHorizontally(_ direction: NavigationDirection) {
        switch direction {
        case .previous: viewer.showPrevious()
        case .next: viewer.showNext()
        }
    }

    private func navigateDocumentVertically(_ direction: NavigationDirection) {
        switch direction {
        case .previous: viewer.showPreviousFrame()
        case .next: viewer.showNextFrame()
        }
    }

    private func verticalPageNavigation(
        for decoded: DecodedImage
    ) -> ((NavigationDirection) -> Void)? {
        guard decoded.isPaginated else { return nil }
        return { direction in
            navigateDocumentVertically(direction)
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
