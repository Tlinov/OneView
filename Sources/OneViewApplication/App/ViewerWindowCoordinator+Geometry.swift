import AppKit
import Combine
import OneView

extension ViewerWindowCoordinator {
    func updateDisplay(for window: NSWindow) {
        fitScheduler.cancel()
        guard let display = ViewerDisplayContext(window: window) else { return }
        let availableContentSize = window.contentRect(forFrameRect: display.visibleFrame).size
        viewer.updateRenderViewport(
            size: availableContentSize,
            backingScale: display.backingScale
        )
        if case let .presented(asset, presentation) = viewer.state {
            if let sourceGeometry = presentation.capabilities.geometry {
                presentationGeometry.fit(
                    window: window,
                    assetID: asset.id,
                    presentationSessionID: asset.presentationSessionID,
                    browsingSessionID: viewer.browsingSessionID,
                    sourceGeometry: sourceGeometry,
                    display: display
                )
                return
            }
        }
        fit(window: window, state: viewer.state, display: display)
    }

    func fit(
        window: NSWindow,
        state: ViewerModel.State,
        display: ViewerDisplayContext? = nil,
        force: Bool = false
    ) {
        switch state {
        case .empty:
            presentationGeometry.fitEmpty(window: window, display: display, force: force)
        case let .presented(asset, presentation):
            switch presentation {
            case let .text(text):
                presentationGeometry.fitTextDocument(
                    window: window,
                    assetID: asset.id,
                    presentationSessionID: asset.presentationSessionID,
                    browsingSessionID: viewer.browsingSessionID,
                    viewMode: text.viewMode,
                    display: display,
                    force: force
                )
            case .raster, .pdf, .svg, .video, .systemPreview:
                guard force, let geometry = presentation.capabilities.geometry else { break }
                presentationGeometry.fit(
                    window: window,
                    assetID: asset.id,
                    presentationSessionID: asset.presentationSessionID,
                    browsingSessionID: viewer.browsingSessionID,
                    sourceGeometry: geometry,
                    display: display,
                    force: true
                )
            }
        case let .failed(asset, _):
            presentationGeometry.fitFailure(
                window: window,
                assetID: asset.id,
                presentationSessionID: asset.presentationSessionID,
                browsingSessionID: viewer.browsingSessionID,
                display: display,
                force: force
            )
        }
    }

    func observeWindowGeometry(
        window: NSWindow,
        state: ViewerModel.State
    ) {
        textModeObservation = nil
        switch state {
        case let .presented(asset, .text(text)):
            textModeObservation = text.$viewMode.removeDuplicates().dropFirst()
                .sink { [weak self, weak text] _ in
                    guard let text else { return }
                    self?.scheduleFitAfterMount(asset: asset, presentation: .text(text))
                }
        case .presented:
            break
        case .empty, .failed:
            fitScheduler.schedule { [weak self, weak window] in
                guard let self, let window else { return }
                fit(window: window, state: viewer.state)
            }
        }
    }

    func scheduleFitAfterMount(
        asset: ImageAsset,
        presentation: PreparedPresentation
    ) {
        fitScheduler.schedule { [weak self, weak window] in
            guard let self, let window,
                  case let .presented(visibleAsset, visiblePresentation) = viewer.state,
                  visibleAsset.presentationSessionID == asset.presentationSessionID,
                  visiblePresentation.sharesLifecycleOwner(with: presentation)
            else { return }
            fit(window: window, state: viewer.state)
        }
    }
}
