import SwiftUI

struct ViewerScreen: View {
    @ObservedObject var viewer: ViewerModel
    @ObservedObject var controls: ViewerControls
    @Bindable private var preferences: ImagenPreferences
    @State private var isDropTargeted = false
    let presentationGeometry: ViewerPresentationGeometryController?

    init(
        viewer: ViewerModel,
        controls: ViewerControls,
        presentationGeometry: ViewerPresentationGeometryController? = nil
    ) {
        self.viewer = viewer
        self.controls = controls
        _preferences = Bindable(wrappedValue: viewer.preferences)
        self.presentationGeometry = presentationGeometry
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
                HorizontalMediaNavigationSurface(
                    navigate: navigateHorizontally,
                    isEnabled: preferences.horizontalSwipeNavigation,
                    canNavigate: canNavigateHorizontally
                ) {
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
                resizeWindow: { presentationGeometry?.zoom(by: $0)?.contentSize },
                fitWindow: { presentationID, sourceGeometry in
                    presentationGeometry?.fitPresentedImage(
                        presentationID,
                        sourceGeometry: sourceGeometry,
                        browsingSessionID: viewer.browsingSessionID
                    )
                },
                navigateHorizontally: navigateHorizontally,
                canNavigateHorizontally: canNavigateHorizontally,
                navigatePagesVertically: verticalPageNavigation(for: decoded),
                canNavigatePagesVertically: canNavigatePageVertically,
                horizontalNavigationEnabled: preferences.horizontalSwipeNavigation,
                verticalPageNavigationEnabled: preferences.verticalPageSwipeNavigation,
                singleClick: viewer.handlePrimaryMediaClick,
                requestRender: { maxPixelSize in
                    viewer.requestRender(maxPixelSize: maxPixelSize, for: presentationID)
                },
                accessibilityName: asset.name
            )
            .id(asset.presentationSessionID)
        case let .video(asset, playback):
            HorizontalMediaNavigationSurface(
                navigate: navigateHorizontally,
                isEnabled: preferences.horizontalSwipeNavigation,
                canNavigate: canNavigateHorizontally
            ) {
                VideoCanvas(
                    player: playback.player,
                    singleClick: viewer.handlePrimaryMediaClick
                )
            }
            .id(asset.presentationSessionID)
        case let .text(_, document):
            TextDocumentCanvas(
                document: document,
                viewportMemory: viewer.textDocumentViewportMemory,
                command: controls.command,
                windowScaler: presentationGeometry?.textWindowScaler ?? .inert,
                horizontalNavigationEnabled: preferences.horizontalSwipeNavigation,
                canNavigateHorizontally: canNavigateHorizontally,
                navigateHorizontally: navigateHorizontally
            )
        case let .failed(asset, message):
            HorizontalMediaNavigationSurface(
                navigate: navigateHorizontally,
                isEnabled: preferences.horizontalSwipeNavigation,
                canNavigate: canNavigateHorizontally
            ) {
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

    private func canNavigateHorizontally(_ direction: NavigationDirection) -> Bool {
        switch direction {
        case .previous: viewer.canShowPrevious
        case .next: viewer.canShowNext
        }
    }

    private func canNavigatePageVertically(_ direction: NavigationDirection) -> Bool {
        switch direction {
        case .previous: viewer.canShowPreviousFrame
        case .next: viewer.canShowNextFrame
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
    let canNavigateHorizontally: (NavigationDirection) -> Bool
    let navigatePagesVertically: ((NavigationDirection) -> Void)?
    let canNavigatePagesVertically: (NavigationDirection) -> Bool
    let horizontalNavigationEnabled: Bool
    let verticalPageNavigationEnabled: Bool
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
            canNavigateHorizontally: canNavigateHorizontally,
            navigatePagesVertically: navigatePagesVertically,
            canNavigatePagesVertically: canNavigatePagesVertically,
            horizontalNavigationEnabled: horizontalNavigationEnabled,
            verticalPageNavigationEnabled: verticalPageNavigationEnabled,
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
