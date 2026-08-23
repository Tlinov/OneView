import AppKit

/// A native renderer whose exact frame arrives on a different compositor clock.
/// The scroll view owns the live viewport transform; the renderer stages the
/// exact replacement and calls `applyGeometry` only after its transition buffer
/// is covering the previous exact frame.
@MainActor
protocol ImageCanvasDeferredDocumentScaling: ImageCanvasDocumentScaling {
    var imageCanvasLayoutMagnification: CGFloat { get }
    var imageCanvasNeedsMagnificationRefinement: Bool { get }

    func imageCanvasRefineMagnification(
        _ magnification: CGFloat,
        applyGeometry: @escaping @MainActor (CGFloat) -> CGPoint?,
        completion: @escaping @MainActor (SVGViewportTransaction.Outcome) -> Void
    )
}

struct ImageCanvasDeferredMagnificationState {
    struct Anchor {
        let source: CGPoint
        let viewport: CGPoint
    }

    var isLiveTransformActive = false
    var layoutMagnification: CGFloat?
    var owner: ObjectIdentifier?
    var anchor: Anchor?
}

extension ImageCanvasScrollView {
    var deferredDocumentScaling: ImageCanvasDeferredDocumentScaling? {
        documentView as? ImageCanvasDeferredDocumentScaling
    }

    func synchronizeDeferredLayoutOwner() {
        let owner = documentView.map(ObjectIdentifier.init)
        guard owner != deferredMagnificationState.owner else { return }
        deferredMagnificationState.owner = owner
        deferredMagnificationState.layoutMagnification =
            deferredDocumentScaling?.imageCanvasLayoutMagnification
        deferredMagnificationState.anchor = nil
        deferredMagnificationState.isLiveTransformActive = false
    }

    @discardableResult
    func beginDeferredDocumentMagnification() -> Bool {
        synchronizeDeferredLayoutOwner()
        guard contentScalingMode == .documentResize,
              let deferredDocumentScaling,
              !deferredMagnificationState.isLiveTransformActive
        else { return false }
        deferredMagnificationState.isLiveTransformActive = true
        deferredMagnificationState.layoutMagnification =
            deferredDocumentScaling.imageCanvasLayoutMagnification
        deferredMagnificationState.anchor = nil
        return true
    }

    func updateDeferredDocumentMagnification(
        to magnification: CGFloat,
        centeredAt point: CGPoint
    ) {
        guard let documentView, let deferredDocumentScaling else {
            return
        }
        let frameSize = documentView.frame.size
        let visible = documentVisibleRect
        let sourceAnchor = CGPoint(
            x: frameSize.width > 0 ? point.x / frameSize.width : 0.5,
            y: frameSize.height > 0 ? point.y / frameSize.height : 0.5
        )
        let viewportAnchor = CGPoint(
            x: visible.width > 0 ? (point.x - visible.minX) / visible.width : 0.5,
            y: visible.height > 0 ? (point.y - visible.minY) / visible.height : 0.5
        )
        deferredMagnificationState.anchor = .init(
            source: sourceAnchor,
            viewport: viewportAnchor
        )
        setDeferredPresentationMagnification(magnification)
        let layoutMagnification = max(
            deferredMagnificationState.layoutMagnification
                ?? deferredDocumentScaling.imageCanvasLayoutMagnification,
            0.001
        )
        let liveMagnification = magnification / layoutMagnification
        minMagnification = min(minMagnification, liveMagnification)
        maxMagnification = max(maxMagnification, liveMagnification)
        setMagnification(liveMagnification, centeredAt: point)
    }

    func endDeferredDocumentMagnification() {
        guard deferredMagnificationState.isLiveTransformActive else { return }
        deferredMagnificationState.isLiveTransformActive = false
        guard let deferredDocumentScaling else { return }
        let target = presentationMagnification
        let layout = deferredMagnificationState.layoutMagnification
            ?? deferredDocumentScaling.imageCanvasLayoutMagnification
        let needsGeometry = abs(target - layout) > deferredMagnificationTolerance(for: target)
        guard needsGeometry || deferredDocumentScaling.imageCanvasNeedsMagnificationRefinement else {
            if abs(magnification - 1) > deferredMagnificationTolerance(for: 1) {
                setMagnification(1, centeredAt: documentVisibleRect.center)
            }
            deferredMagnificationState.anchor = nil
            return
        }

        let anchor = deferredMagnificationState.anchor ?? .init(
            source: CGPoint(x: 0.5, y: 0.5),
            viewport: CGPoint(x: 0.5, y: 0.5)
        )
        deferredDocumentScaling.imageCanvasRefineMagnification(
            target,
            applyGeometry: { [weak self] resolvedMagnification in
                self?.commitDeferredDocumentMagnification(
                    resolvedMagnification,
                    anchor: anchor
                )
            },
            completion: { [weak self] outcome in
                guard let self else { return }
                deferredMagnificationState.layoutMagnification = outcome.magnification
                deferredMagnificationState.anchor = nil
            }
        )
    }

    private func commitDeferredDocumentMagnification(
        _ magnification: CGFloat,
        anchor: ImageCanvasDeferredMagnificationState.Anchor
    ) -> CGPoint? {
        guard let documentView else { return nil }
        setDeferredPresentationMagnification(magnification)
        deferredMagnificationState.layoutMagnification = magnification
        let targetSize = CGSize(
            width: imagePointSize.width * magnification,
            height: imagePointSize.height * magnification
        )
        if documentView.frame.size != targetSize {
            documentView.frame.size = targetSize
            documentView.layoutSubtreeIfNeeded()
        }
        let targetPoint = CGPoint(
            x: targetSize.width * anchor.source.x,
            y: targetSize.height * anchor.source.y
        )
        let liveMagnification = presentationMagnification / max(magnification, 0.001)
        minMagnification = min(minMagnification, liveMagnification)
        maxMagnification = max(maxMagnification, liveMagnification)
        setMagnification(liveMagnification, centeredAt: targetPoint)

        guard !hasActiveWindowTarget else { return targetPoint }
        var bounds = contentView.bounds
        bounds.origin = CGPoint(
            x: targetPoint.x - bounds.width * anchor.viewport.x,
            y: targetPoint.y - bounds.height * anchor.viewport.y
        )
        bounds = contentView.constrainBoundsRect(bounds)
        contentView.scroll(to: bounds.origin)
        reflectScrolledClipView(contentView)
        return targetPoint
    }
}

private extension CGRect {
    var center: CGPoint {
        CGPoint(x: midX, y: midY)
    }
}
