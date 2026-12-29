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
        // Media canvases fit as part of the mount. Only text needs an
        // additional fit when the document switches its layout mode.
        guard case .text = presentation else {
            fitScheduler.cancel()
            return
        }
        fitScheduler.schedule { [weak self, weak window] in
            guard let self, let window,
                  case let .presented(visibleAsset, visiblePresentation) = viewer.state,
                  visibleAsset.presentationSessionID == asset.presentationSessionID,
                  visiblePresentation.sharesLifecycleOwner(with: presentation)
            else { return }
            fit(window: window, state: viewer.state)
        }
    }

    var canAcceptOpenInPlace: Bool {
        let isIdle = viewer.pendingAsset == nil && pendingPresentationAssetID == nil
        guard let window else { return isIdle }
        if !window.isVisible, !window.isMiniaturized {
            return isIdle
        }
        if case .empty = viewer.state {
            return isIdle
        }
        return false
    }

    func matchesOpenFile(_ url: URL) -> Bool {
        let normalized = url.standardizedFileURL
        if pendingPresentationAssetID == normalized || viewer.pendingAsset?.id == normalized {
            return true
        }
        return committedAssetID(in: viewer.state) == normalized
    }

    func cascadeWindow(from referenceWindow: NSWindow?) {
        guard let referenceWindow else { return }
        let targetWindow = viewerWindow(prepareToOpen: true)
        let offset = CGPoint(x: 24, y: -24)
        var frame = targetWindow.frame
        frame.origin = CGPoint(
            x: referenceWindow.frame.midX + offset.x - frame.width * 0.5,
            y: referenceWindow.frame.midY + offset.y - frame.height * 0.5
        )
        if let visibleFrame = (referenceWindow.screen ?? targetWindow.screen ?? NSScreen.main)?.visibleFrame {
            frame.origin.x = min(
                max(frame.origin.x, visibleFrame.minX),
                max(visibleFrame.minX, visibleFrame.maxX - frame.width)
            )
            frame.origin.y = min(
                max(frame.origin.y, visibleFrame.minY),
                max(visibleFrame.minY, visibleFrame.maxY - frame.height)
            )
        }
        targetWindow.setFrame(frame, display: false)
    }

    func handleWindowClosed() {
        viewer.cancelOpening()
        viewer.cancelCatalogDiscovery()
        viewer.documentPagePrefetch.cancel()
        viewer.neighborPrefetch.prefetch(catalog: [], selectedIndex: nil)
        fitScheduler.cancel()
        presentationTask?.cancel()
        presentationTask = nil
        pendingPresentationAssetID = nil
        preparationHostView?.mount(nil)
        windowDidClose?(self)
    }

    func committedAssetID(in state: ViewerModel.State) -> URL? {
        switch state {
        case let .presented(asset, _), let .failed(asset, _):
            asset.id
        case .empty:
            nil
        }
    }

    func mountPending(_ candidate: PresentationCandidate?) {
        let presentation = candidate?.mountsPendingSurface == true
            ? candidate?.presentation
            : nil
        guard let presentation else {
            preparationHostView?.unmount(preserving: viewer.committedPresentation)
            return
        }
        if case let .pdf(pdf) = presentation, let window {
            let viewport = presentationGeometry.preparationContentSize(
                window: window,
                sourceGeometry: pdf.sourceGeometry,
                browsingSessionID: viewer.browsingSessionID
            )
            preparationHostView?.mount(presentation, viewport: viewport)
            return
        }
        if case let .svg(svg) = presentation, let window {
            let viewport = presentationGeometry.preparationContentSize(
                window: window,
                sourceGeometry: svg.source.sourceGeometry,
                browsingSessionID: viewer.browsingSessionID
            )
            if let viewport {
                let canvasSize = svg.stageInitialViewport(
                    viewport,
                    backingScale: window.backingScaleFactor
                )
                preparationHostView?.mount(
                    presentation,
                    viewport: canvasSize
                )
                return
            }
        }
        if case let .text(text) = presentation, let window {
            let viewport = presentationGeometry.preparationTextContentSize(
                window: window,
                viewMode: text.viewMode,
                browsingSessionID: viewer.browsingSessionID
            )
            preparationHostView?.mount(presentation, viewport: viewport)
            return
        }
        preparationHostView?.mount(presentation)
    }
}
