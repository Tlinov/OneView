import OneView
import SwiftUI

struct ViewerScreen: View {
    @ObservedObject var viewer: ViewerModel
    @ObservedObject var controls: ViewerControls
    @Bindable private var preferences: OneViewPreferences
    @State private var isDropTargeted = false
    let presentationGeometry: ViewerPresentationGeometryController?
    let acceptedPresentationDidMount: ((ImageAsset, PreparedPresentation) -> Void)?

    init(
        viewer: ViewerModel,
        controls: ViewerControls,
        presentationGeometry: ViewerPresentationGeometryController? = nil,
        acceptedPresentationDidMount: ((ImageAsset, PreparedPresentation) -> Void)? = nil
    ) {
        self.viewer = viewer
        viewer.requirePresentationMountReceipts()
        self.controls = controls
        _preferences = Bindable(wrappedValue: viewer.preferences)
        self.presentationGeometry = presentationGeometry
        self.acceptedPresentationDidMount = acceptedPresentationDidMount
    }

    var body: some View {
        content.frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                switch viewer.visibleFileState {
                case let .presented(asset, presentation):
                    ViewerChrome(asset: asset, presentation: presentation)
                case let .failed(asset, _):
                    ViewerChrome(asset: asset, presentation: nil)
                case .empty: EmptyView()
                }
            }
            .overlay(alignment: .top) {
                VStack(spacing: 8) {
                    if viewer.showsTopHeader {
                        switch viewer.visibleFileState {
                        case let .presented(asset, presentation):
                            if case .pdf = presentation { EmptyView() } else {
                                fileHeader(for: asset, presentation: presentation)
                                    .transition(.opacity)
                            }
                        case let .failed(asset, _):
                            fileHeader(for: asset, presentation: nil)
                                .transition(.opacity)
                        case .empty: EmptyView()
                        }
                    }
                }
                .animation(.easeOut(duration: 0.18), value: viewer.showsTopHeader)
            }
            .overlay(alignment: .bottom) {
                if viewer.showsOpeningStatus {
                    ViewerOpeningStatus(viewer: viewer).padding(.bottom, transientStatusBottomInset)
                }
            }
            .background { viewerBackground }
            .overlay(alignment: .bottom) {
                if let failure = viewer.replacementFailure {
                    ViewerReplacementFailureNotice(
                        assetName: failure.asset.name,
                        message: failure.message
                    ) {
                        viewer.presentOpenPanel()
                    }
                    .padding(.bottom, transientStatusBottomInset)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .overlay { PDFPasswordPromptView(prompt: viewer.pdfPasswordPrompt) }
            .overlay {
                if isDropTargeted {
                    dropHighlight
                }
            }
            .ignoresSafeArea()
            .dropDestination(for: URL.self) { urls, _ in
                let fileURLs = urls.filter(\.isFileURL)
                guard !fileURLs.isEmpty else { return false }
                viewer.openFromUserInterface(fileURLs)
                return true
            } isTargeted: {
                isDropTargeted = $0
            }
    }

    @ViewBuilder
    private var viewerBackground: some View {
        switch viewer.visibleFileState {
        case .presented(_, .text):
            TextViewerWindowBackground()
        default:
            Color(white: 0.12)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch viewer.state {
        case .empty:
            if let pending = viewer.coldPendingAsset {
                HorizontalMediaNavigationSurface(
                    navigate: navigateHorizontally,
                    isEnabled: preferences.horizontalSwipeNavigation,
                    canNavigate: canNavigateHorizontally
                ) {
                    ViewerLoadingState(assetName: pending.name)
                }
            } else {
                ViewerEmptyState { viewer.presentOpenPanel(inCurrentWindow: true) }
            }
        case let .presented(asset, presentation):
            // Each format owns its session identity. SVG keeps the viewport
            // and transfers the already prepared document on each mount.
            presentedContent(asset: asset, presentation: presentation)
        case let .failed(asset, message):
            HorizontalMediaNavigationSurface(
                navigate: navigateHorizontally,
                isEnabled: preferences.horizontalSwipeNavigation,
                canNavigate: canNavigateHorizontally
            ) {
                ViewerFailureState(assetName: asset.name, message: message) {
                    viewer.presentOpenPanel(inCurrentWindow: true)
                }
                .overlay(alignment: .bottom) {
                    if viewer.strandedDocument != nil {
                        Button(OneViewL10n.string("text.save_copy")) { viewer.saveTextDocument() }
                            .padding()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func presentedContent(
        asset: ImageAsset,
        presentation: PreparedPresentation
    ) -> some View {
        let didMount = {
            if viewer.presentationDidMount(asset: asset, presentation: presentation) {
                acceptedPresentationDidMount?(asset, presentation)
            }
        }
        switch presentation {
        case let .raster(raster):
            rasterContent(
                asset: asset,
                raster: raster,
                pagination: presentation.capabilities.pagination,
                presentationDidMount: didMount
            )
        case let .pdf(pdf):
            pdfContent(asset: asset, presentation: pdf, presentationDidMount: didMount)
        case let .svg(svg):
            svgContent(asset: asset, presentation: svg, presentationDidMount: didMount)
        case let .video(playback):
            videoContent(
                asset: asset,
                presentation: playback,
                presentationDidMount: didMount
            )
        case let .text(presentation):
            TextDocumentCanvas(
                presentation: presentation,
                showsControls: false,
                command: controls.command,
                windowScaler: presentationGeometry?.textWindowScaler ?? .inert,
                horizontalNavigationEnabled: preferences.horizontalSwipeNavigation,
                canNavigateHorizontally: canNavigateHorizontally,
                navigateHorizontally: navigateHorizontally,
                presentationDidMount: didMount
            )
            .background { TextSaveFailureChromeHold(presentation: presentation) }
            .id(asset.presentationSessionID)
        case let .systemPreview(systemPreview):
            systemPreviewContent(
                asset: asset,
                presentation: systemPreview,
                presentationDidMount: didMount
            )
        }
    }

    private func rasterContent(
        asset: ImageAsset,
        raster: RasterPresentation,
        pagination: PresentationPaginationCapability?,
        presentationDidMount: @escaping () -> Void
    ) -> some View {
        let decoded = raster.decode
        let presentationID = MediaPresentationID(asset: asset, raster: raster)
        return AnimationAwareImageCanvas(
            animation: raster.playback,
            baseFrame: decoded,
            presentationID: presentationID,
            command: controls.command,
            windowScaler: presentationGeometry?.windowScaler ?? .inert,
            fitWindow: fitWindow,
            navigateHorizontally: navigateHorizontally,
            canNavigateHorizontally: canNavigateHorizontally,
            navigatePagesVertically: verticalPageNavigation(for: pagination),
            canNavigatePagesVertically: canNavigatePageVertically,
            horizontalNavigationEnabled: preferences.horizontalSwipeNavigation,
            verticalPageNavigationEnabled: preferences.verticalPageSwipeNavigation,
            singleClick: viewer.handlePrimaryMediaClick,
            requestRender: { maxPixelSize in
                viewer.requestRender(maxPixelSize: maxPixelSize, for: presentationID)
            },
            accessibilityName: asset.name,
            presentationDidMount: presentationDidMount
        )
        .id(asset.presentationSessionID)
    }

    private func svgContent(
        asset: ImageAsset,
        presentation: SVGPresentationController,
        presentationDidMount: @escaping () -> Void
    ) -> some View {
        ZoomableSVGCanvas(
            presentation: presentation,
            presentationID: MediaPresentationID(asset: asset),
            command: controls.command,
            windowScaler: presentationGeometry?.windowScaler ?? .inert,
            fitWindow: fitSVGWindow,
            navigateHorizontally: navigateHorizontally,
            canNavigateHorizontally: canNavigateHorizontally,
            horizontalNavigationEnabled: preferences.horizontalSwipeNavigation,
            singleClick: viewer.handlePrimaryMediaClick,
            accessibilityName: asset.name,
            presentationDidMount: presentationDidMount
        )
    }

    private func fileHeader(
        for asset: ImageAsset, presentation: PreparedPresentation?, pdfControls: PDFReaderControls? = nil
    ) -> ViewerFileHeader {
        ViewerFileHeader(
            viewer: viewer, context: viewer.visibleFileContext, asset: asset,
            presentation: presentation, pdfControls: pdfControls
        )
    }

    private func pdfContent(
        asset: ImageAsset,
        presentation: PDFPresentationController,
        presentationDidMount: @escaping () -> Void
    ) -> some View {
        PDFReaderView(
            presentation: presentation,
            canvas: PDFDocumentViewport(
                presentation: presentation,
                presentationID: MediaPresentationID(asset: asset),
                command: controls.command,
                windowScaler: presentationGeometry?.windowScaler ?? .inert,
                fitWindow: fitWindow,
                navigateHorizontally: navigateHorizontally,
                canNavigateHorizontally: canNavigateHorizontally,
                horizontalNavigationEnabled: preferences.horizontalSwipeNavigation,
                accessibilityName: asset.name,
                presentationDidMount: presentationDidMount
            ),
            showsControls: viewer.showsTopHeader,
            chrome: { readerControls in
                fileHeader(for: asset, presentation: .pdf(presentation), pdfControls: readerControls)
            }
        )
        .background { PDFNavigatorChromeHold(presentation: presentation) }
        .id(asset.presentationSessionID)
    }

    private func systemPreviewContent(
        asset: ImageAsset,
        presentation: SystemPreviewController,
        presentationDidMount: @escaping () -> Void
    ) -> some View {
        ZoomableSystemPreviewCanvas(
            presentation: presentation,
            presentationID: MediaPresentationID(asset: asset),
            command: controls.command,
            windowScaler: presentationGeometry?.windowScaler ?? .inert,
            fitWindow: fitWindow,
            navigateHorizontally: navigateHorizontally,
            canNavigateHorizontally: canNavigateHorizontally,
            horizontalNavigationEnabled: preferences.horizontalSwipeNavigation,
            singleClick: viewer.handlePrimaryMediaClick,
            accessibilityName: asset.name,
            presentationDidMount: presentationDidMount
        )
        .id(asset.presentationSessionID)
    }
}

private extension ViewerScreen {
    func navigateHorizontally(_ direction: NavigationDirection) {
        switch direction {
        case .previous: viewer.showPrevious()
        case .next: viewer.showNext()
        }
    }

    func canNavigateHorizontally(_ direction: NavigationDirection) -> Bool {
        switch direction {
        case .previous: viewer.canShowPrevious
        case .next: viewer.canShowNext
        }
    }

    func canNavigatePageVertically(_ direction: NavigationDirection) -> Bool {
        switch direction {
        case .previous: viewer.canShowPreviousFrame
        case .next: viewer.canShowNextFrame
        }
    }

    func navigateDocumentVertically(_ direction: NavigationDirection) {
        switch direction {
        case .previous: viewer.showPreviousFrame()
        case .next: viewer.showNextFrame()
        }
    }

    func verticalPageNavigation(
        for pagination: PresentationPaginationCapability?
    ) -> ((NavigationDirection) -> Void)? {
        guard pagination != nil else { return nil }
        return { direction in
            navigateDocumentVertically(direction)
        }
    }

    var dropHighlight: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .stroke(Color.white.opacity(0.58), style: StrokeStyle(lineWidth: 1.5, dash: [8, 7]))
            .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 22))
            .padding(18)
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    var transientStatusBottomInset: CGFloat {
        if case .text = viewer.committedPresentation { return 80 }
        return viewer.committedPresentation?.capabilities.playback == nil ? 16 : 80
    }

    func fitWindow(
        _ presentationID: MediaPresentationID,
        _ sourceGeometry: ImageSourceGeometry
    ) -> CGSize? {
        presentationGeometry?.fitPresentedImage(
            presentationID,
            sourceGeometry: sourceGeometry,
            browsingSessionID: viewer.browsingSessionID
        )
    }

    /// A native SVG prepares its exact fitted canvas/page-scale pair before the
    /// window is revealed, so file-shape changes never animate an old surface.
    func fitSVGWindow(
        _ presentationID: MediaPresentationID,
        _ sourceGeometry: ImageSourceGeometry
    ) -> CGSize? {
        presentationGeometry?.fitPresentedImage(
            presentationID,
            sourceGeometry: sourceGeometry,
            browsingSessionID: viewer.browsingSessionID,
            animatesWindowTransition: false
        )
    }

    func videoContent(
        asset: ImageAsset,
        presentation: VideoPlaybackController,
        presentationDidMount: @escaping () -> Void
    ) -> some View {
        ZoomableVideoCanvas(
            presentation: presentation,
            presentationID: MediaPresentationID(asset: asset),
            command: controls.command,
            windowScaler: presentationGeometry?.windowScaler ?? .inert,
            fitWindow: fitWindow,
            navigateHorizontally: navigateHorizontally,
            canNavigateHorizontally: canNavigateHorizontally,
            horizontalNavigationEnabled: preferences.horizontalSwipeNavigation,
            singleClick: viewer.handlePrimaryMediaClick,
            accessibilityName: asset.name,
            presentationDidMount: presentationDidMount
        )
        .id(asset.presentationSessionID)
    }
}

/// Кадры анимации приходят из `AnimationPlayback`, поэтому тикает только эта
/// обёртка и канва — остальной экран пере-оценивается лишь на крупных событиях.
private struct AnimationAwareImageCanvas: View {
    @ObservedObject var animation: AnimationPlayback
    let baseFrame: RasterDecode
    let presentationID: MediaPresentationID
    let command: ViewerControls.Event?
    let windowScaler: ViewerWindowScaler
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
    let presentationDidMount: () -> Void

    var body: some View {
        ZoomableImageCanvas(
            image: visibleFrame.image,
            presentationID: presentationID,
            sourceGeometry: baseFrame.sourceGeometry,
            command: command,
            windowScaler: windowScaler,
            fitWindow: fitWindow,
            navigateHorizontally: navigateHorizontally,
            canNavigateHorizontally: canNavigateHorizontally,
            navigatePagesVertically: navigatePagesVertically,
            canNavigatePagesVertically: canNavigatePagesVertically,
            horizontalNavigationEnabled: horizontalNavigationEnabled,
            verticalPageNavigationEnabled: verticalPageNavigationEnabled,
            singleClick: singleClick,
            requestRender: requestRender,
            accessibilityName: accessibilityName,
            presentationDidMount: presentationDidMount
        )
    }

    private var visibleFrame: RasterFrame {
        guard baseFrame.isAnimated, let frame = animation.frame else { return baseFrame.frame }
        return frame
    }
}
