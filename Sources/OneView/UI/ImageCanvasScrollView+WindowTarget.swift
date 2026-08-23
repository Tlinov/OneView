import AppKit

extension ImageCanvasScrollView {
    func reconcileWindowTargetViewport() {
        guard let windowTarget else { return }
        let displayChanged = windowTarget.visibleFrame != nil
            && window?.screen?.visibleFrame != windowTarget.visibleFrame
        if displayChanged {
            setWindowTargetViewport(nil)
            return
        }
        if viewportMatchesContentSize(windowTarget.viewport) {
            setWindowTargetViewport(nil)
        }
    }

    func setWindowTargetViewport(
        _ viewport: CGSize?,
        kind: ImageCanvasWindowTargetKind = .animatedSurfaceDeformation
    ) {
        let wasDeformingSurface = windowTarget?.kind.deformsNativeSurface == true
        windowTarget = viewport.map {
            ImageCanvasWindowTarget(
                viewport: $0,
                visibleFrame: window?.screen?.visibleFrame,
                kind: kind
            )
        }
        let deformsSurface = windowTarget?.kind.deformsNativeSurface == true
        if wasDeformingSurface != deformsSurface {
            (documentView as? ImageCanvasWindowTargetResponding)?
                .imageCanvasWindowTargetDidChange(isActive: deformsSurface)
        }
    }

    func updateDocumentFrameForWindowTransition() {
        guard let documentView, imagePointSize.width > 0, imagePointSize.height > 0 else { return }
        synchronizeDeferredLayoutOwner()
        let frameSize: CGSize
        if contentScalingMode == .documentResize {
            let followsWindowTarget = windowTarget != nil
                && !deferredMagnificationState.isLiveTransformActive
                && contentSize.width > 0
                && contentSize.height > 0
            if followsWindowTarget {
                frameSize = switch windowTarget?.kind {
                case .preparedWindowResize:
                    windowTarget?.viewport ?? contentSize
                case .animatedSurfaceDeformation, nil:
                    contentSize
                }
            } else {
                let layoutMagnification = deferredDocumentScaling == nil
                    ? presentationMagnification
                    : deferredMagnificationState.layoutMagnification
                    ?? deferredDocumentScaling?.imageCanvasLayoutMagnification
                    ?? presentationMagnification
                frameSize = CGSize(
                    width: imagePointSize.width * layoutMagnification,
                    height: imagePointSize.height * layoutMagnification
                )
            }
        } else if windowTarget != nil, contentSize.width > 0, contentSize.height > 0 {
            let scale = max(magnification, 0.001)
            frameSize = CGSize(
                width: contentSize.width / scale,
                height: contentSize.height / scale
            )
        } else {
            frameSize = imagePointSize
        }
        if documentView.frame.size != frameSize {
            documentView.frame.size = frameSize
        }
    }
}
