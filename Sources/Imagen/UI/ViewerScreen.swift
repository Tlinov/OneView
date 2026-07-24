import SwiftUI

struct ViewerScreen: View {
    @ObservedObject var viewer: ViewerModel
    @ObservedObject var controls: ViewerControls
    @State private var isDropTargeted = false
    let resizeMediaWindow: ViewerWindowZoomHandler
    let scaleTextWindow: TextDocumentWindowScaleHandler
    let fitPresentedImage: (MediaPresentationID, ImageSourceGeometry) -> CGSize?

    init(
        viewer: ViewerModel,
        controls: ViewerControls,
        resizeMediaWindow: @escaping ViewerWindowZoomHandler,
        scaleTextWindow: @escaping TextDocumentWindowScaleHandler = { _ in nil },
        fitPresentedImage: @escaping (MediaPresentationID, ImageSourceGeometry) -> CGSize? = { _, _ in nil }
    ) {
        self.viewer = viewer
        self.controls = controls
        self.resizeMediaWindow = resizeMediaWindow
        self.scaleTextWindow = scaleTextWindow
        self.fitPresentedImage = fitPresentedImage
    }

    var body: some View {
        ZStack {
            Color(white: 0.12)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            switch viewer.state {
            case let .ready(asset, decoded):
                ViewerChrome(asset: asset, content: .image(decoded))
                    .transition(.opacity)
            case let .video(asset, playback):
                ViewerChrome(asset: asset, content: .video(playback))
                    .transition(.opacity)
            case let .text(asset, document):
                ViewerChrome(asset: asset, content: .text(document))
                    .transition(.opacity)
            case let .failed(asset, _):
                ViewerChrome(asset: asset, content: nil)
                    .transition(.opacity)
            case .empty:
                EmptyView()
            }

            if isDropTargeted {
                dropHighlight
            }
        }
        .ignoresSafeArea()
        .dropDestination(for: URL.self) { urls, _ in
            let fileURLs = urls.filter(\.isFileURL)
            guard !fileURLs.isEmpty else { return false }
            viewer.open(fileURLs)
            return true
        } isTargeted: {
            isDropTargeted = $0
        }
    }

    @ViewBuilder
    private var content: some View {
        switch viewer.state {
        case .empty:
            if viewer.pendingAsset == nil {
                ViewerEmptyState { viewer.presentOpenPanel() }
            } else {
                HorizontalMediaNavigationSurface(navigate: navigateHorizontally) {
                    ViewerEmptyState { viewer.presentOpenPanel() }
                }
            }
        case let .ready(asset, decoded):
            let presentationID = MediaPresentationID(asset: asset, decoded: decoded)
            AnimationAwareImageCanvas(
                animation: viewer.animation,
                baseFrame: decoded,
                presentationID: presentationID,
                command: controls.command,
                resizeWindow: { resizeMediaWindow($0)?.contentSize },
                fitWindow: fitPresentedImage,
                navigateHorizontally: navigateHorizontally,
                navigatePagesVertically: verticalPageNavigation(for: decoded),
                singleClick: viewer.toggleChrome,
                requestRender: { maxPixelSize in
                    viewer.requestRender(maxPixelSize: maxPixelSize, for: presentationID)
                },
                accessibilityName: asset.name
            )
            .id(asset.presentationSessionID)
        case let .video(asset, playback):
            HorizontalMediaNavigationSurface(navigate: navigateHorizontally) {
                VideoCanvas(
                    player: playback.player,
                    singleClick: viewer.toggleChrome
                )
            }
            .id(asset.presentationSessionID)
        case let .text(_, document):
            TextDocumentCanvas(
                document: document,
                markdownViewportMemory: viewer.markdownViewportMemory,
                command: controls.command,
                scaleWindow: scaleTextWindow,
                navigateHorizontally: navigateHorizontally
            )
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

/// Кадры анимации приходят из `AnimationPlayback`, поэтому тикает только эта
/// обёртка и канва — остальной экран пере-оценивается лишь на крупных событиях.
private struct AnimationAwareImageCanvas: View {
    @ObservedObject var animation: AnimationPlayback
    let baseFrame: DecodedImage
    let presentationID: MediaPresentationID
    let command: ViewerControls.Event?
    let resizeWindow: (CGFloat) -> CGSize?
    let fitWindow: (MediaPresentationID, ImageSourceGeometry) -> CGSize?
    let navigateHorizontally: (NavigationDirection) -> Void
    let navigatePagesVertically: ((NavigationDirection) -> Void)?
    let singleClick: () -> Void
    let requestRender: (Int) -> Void
    let accessibilityName: String

    var body: some View {
        ZoomableImageCanvas(
            image: visibleFrame.image,
            presentationID: presentationID,
            sourceGeometry: baseFrame.sourceGeometry,
            command: command,
            resizeWindow: resizeWindow,
            fitWindow: fitWindow,
            navigateHorizontally: navigateHorizontally,
            navigatePagesVertically: navigatePagesVertically,
            singleClick: singleClick,
            requestRender: requestRender,
            accessibilityName: accessibilityName
        )
    }

    private var visibleFrame: DecodedImage {
        guard baseFrame.isAnimated, let frame = animation.frame else { return baseFrame }
        return frame
    }
}
