import AppKit

extension ImageCanvasScrollView {
    func fitImage(viewport: CGSize? = nil) {
        if let viewport, viewportMatchesContentSize(viewport) {
            setWindowTargetViewport(nil)
        } else {
            setWindowTargetViewport(viewport)
        }
        reconcileWindowTargetViewport()
        magnificationMode = .fitted
        applyFittedMagnification(viewport: windowTargetViewport)
        updateDocumentFrameForWindowTransition()
    }

    func showActualSize(centeredAt point: CGPoint? = nil) {
        setCustomMagnification(1, centeredAt: resolvedAnchorPoint(point))
    }

    func toggleActualSize(centeredAt point: CGPoint? = nil) {
        let anchor = resolvedAnchorPoint(point)
        if abs(fittedMagnification - 1) < 0.01 {
            if abs(presentationMagnification - fittedMagnification) <= max(magnificationTolerance, 0.01) {
                setCustomMagnification(2, centeredAt: anchor)
            } else {
                fitImage()
            }
        } else if abs(presentationMagnification - 1) < 0.01 {
            fitImage()
        } else {
            showActualSize(centeredAt: anchor)
        }
    }

    func rotateLeft() {
        setQuarterTurns((quarterTurns + 3) % 4)
    }

    func rotateRight() {
        setQuarterTurns((quarterTurns + 1) % 4)
    }

    func perform(_ command: ViewerControls.Command) {
        switch command {
        case .fit: fitImage()
        case .actualSize: showActualSize()
        case .zoomIn, .zoomOut:
            if let factor = command.zoomFactor {
                zoom(by: factor)
            }
        case .rotateLeft: rotateLeft()
        case .rotateRight: rotateRight()
        }
    }

    func resetRotation() {
        rotationGesture.reset()
        guard quarterTurns != 0 else { return }
        quarterTurns = 0
        (documentView as? ImageCanvasRotatable)?.imageCanvasSetQuarterTurns(0)
        if baseImagePointSize != .zero {
            applyInternalImagePointSize(baseImagePointSize)
        }
    }

    func setQuarterTurns(_ turns: Int) {
        let normalized = ((turns % 4) + 4) % 4
        guard normalized != quarterTurns else { return }
        cancelDeferredWindowZoom()
        quarterTurns = normalized
        (documentView as? ImageCanvasRotatable)?.imageCanvasSetQuarterTurns(normalized)
        let baseSize = baseImagePointSize == .zero ? imagePointSize : baseImagePointSize
        if baseSize != .zero {
            let rotated = ImageSourceGeometry.rotatedSize(baseSize, quarterTurns: normalized)
            applyInternalImagePointSize(rotated)
        }
        if let rotationChanged {
            rotationChanged(normalized)
        } else {
            fitImage()
        }
    }

    func zoom(by factor: CGFloat, centeredAt point: CGPoint? = nil) {
        guard factor.isFinite, factor > 0, factor != 1 else { return }
        let center = point ?? CGPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY)
        let screenAnchor = point.flatMap(screenPoint(forDocumentPoint:))

        if deferredWindowZoomState != nil {
            _ = stageDeferredWindowZoom(by: factor, centeredAt: center, windowAnchor: screenAnchor)
            return
        }

        let coupledMagnification = ImageDisplayGeometry.coveringMagnification(
            imageSize: imagePointSize,
            viewport: windowTargetViewport ?? contentSize
        )
        let coupledTolerance = magnificationTolerance(for: coupledMagnification)

        if factor > 1, presentationMagnification < coupledMagnification - coupledTolerance {
            setCustomMagnification(
                min(presentationMagnification * factor, coupledMagnification),
                centeredAt: center
            )
            return
        }
        if factor < 1, presentationMagnification > coupledMagnification + coupledTolerance {
            setCustomMagnification(
                max(presentationMagnification * factor, coupledMagnification),
                centeredAt: center
            )
            return
        }

        if let plan = windowScaler.plan(
            factor,
            screenAnchor
        ) {
            if deferredWindowZoomParticipant != nil {
                _ = stageDeferredWindowZoom(by: factor, centeredAt: center, windowAnchor: screenAnchor)
                return
            }
            prepareWindowResize(viewport: plan.contentSize, centeredAt: center)
            layoutSubtreeIfNeeded()
            guard let transition = windowScaler.commit(plan) else {
                restoreCurrentWindowViewport(centeredAt: center)
                return
            }
            prepareWindowResize(viewport: transition.contentSize, centeredAt: center)
            reconcileWindowTargetViewport()
            updateDocumentFrameForWindowTransition()
        } else if factor > 1 {
            changeMagnification(by: factor, centeredAt: center)
        }
    }

    /// Stages the canvas before native window growth can reveal it. A prepared
    /// target is geometry evidence only: it never authorizes a renderer layer
    /// deformation, and responsive SVG continues to use its exact live frame.
    func prepareWindowResize(viewport: CGSize, centeredAt point: CGPoint) {
        guard viewport.width > 0, viewport.height > 0 else { return }
        setWindowTargetViewport(viewport, kind: .preparedWindowResize)
        updateFittedMagnification(viewport: viewport)
        let targetMagnification = ImageDisplayGeometry.coveringMagnification(
            imageSize: imagePointSize,
            viewport: viewport
        )
        magnificationMode = abs(targetMagnification - fittedMagnification)
            <= magnificationTolerance(for: fittedMagnification) ? .fitted : .custom
        setCanvasMagnification(
            constrainedMagnification(targetMagnification),
            centeredAt: point
        )
        updateDocumentFrameForWindowTransition()
        documentView?.layoutSubtreeIfNeeded()
    }

    func restoreCurrentWindowViewport(centeredAt point: CGPoint) {
        let viewport = contentSize
        if viewport.width > 0, viewport.height > 0 {
            prepareWindowResize(viewport: viewport, centeredAt: point)
        }
        setWindowTargetViewport(nil)
        updateDocumentFrameForWindowTransition()
    }

    func changeMagnification(by factor: CGFloat, centeredAt point: CGPoint? = nil) {
        let center = point ?? CGPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY)
        let next = constrainedMagnification(presentationMagnification * factor)
        setCustomMagnification(next, centeredAt: center)
    }

    func updateImagePointSize(_ size: CGSize) {
        let safeSize = CGSize(width: max(size.width, 1), height: max(size.height, 1))
        baseImagePointSize = safeSize
        let orientedSize = ImageSourceGeometry.rotatedSize(safeSize, quarterTurns: quarterTurns)
        guard imagePointSize != orientedSize else { return }
        applyInternalImagePointSize(orientedSize)
        if magnificationMode == .fitted {
            applyFittedMagnification(viewport: windowTargetViewport)
        } else {
            setCanvasMagnification(presentationMagnification, centeredAt: imageCenter)
        }
        updateDocumentFrameForWindowTransition()
    }

    func applyInternalImagePointSize(_ size: CGSize) {
        isApplyingInternalPointSize = true
        imagePointSize = size
        isApplyingInternalPointSize = false
    }

    func resolvedAnchorPoint(_ point: CGPoint?) -> CGPoint {
        guard let point,
              point.x.isFinite,
              point.y.isFinite
        else { return imageCenter }
        return point
    }

    @discardableResult
    func updateFittedMagnification(viewport: CGSize? = nil) -> Bool {
        guard imagePointSize.width > 0, imagePointSize.height > 0 else { return false }
        let viewport = viewport ?? contentSize
        guard viewport.width > 0, viewport.height > 0 else { return false }

        let containedScale = ImageDisplayGeometry.fittedMagnification(
            imageSize: imagePointSize,
            viewport: viewport
        )
        let scale = ImageDisplayGeometry.pixelAlignedFittedMagnification(
            imageSize: imagePointSize,
            viewport: viewport,
            backingScale: window?.backingScaleFactor ?? 1
        )
        let coveringScale = ImageDisplayGeometry.coveringMagnification(
            imageSize: imagePointSize,
            viewport: viewport
        )
        minMagnification = min(containedScale, 0.05)
        maxMagnification = max(16, coveringScale * 16, 1 / max(scale, 0.01))
        fittedMagnification = scale
        return true
    }

    func constrainedMagnification(_ magnification: CGFloat) -> CGFloat {
        min(max(magnification, minMagnification), maxMagnification)
    }

    func applyFittedMagnification(viewport: CGSize? = nil) {
        guard updateFittedMagnification(viewport: viewport) else { return }
        guard abs(presentationMagnification - fittedMagnification) > magnificationTolerance else {
            return
        }
        setCanvasMagnification(fittedMagnification, centeredAt: imageCenter)
    }

    func viewportMatchesContentSize(_ viewport: CGSize) -> Bool {
        let tolerance = 0.5 / max(window?.backingScaleFactor ?? 1, 1)
        return abs(viewport.width - contentSize.width) <= tolerance
            && abs(viewport.height - contentSize.height) <= tolerance
    }

    func setCanvasMagnification(_ magnification: CGFloat, centeredAt point: CGPoint) {
        let next = constrainedMagnification(magnification)
        switch contentScalingMode {
        case .scrollViewMagnification:
            presentationMagnification = next
            setMagnification(next, centeredAt: point)
        case .documentResize:
            if documentView is SVGCanvasView {
                let signposter = PresentationInstrumentation.signposter
                let interval = signposter.beginInterval(
                    "LiveVectorZoom",
                    id: signposter.makeSignpostID()
                )
                resizeDocument(to: next, centeredAt: point)
                signposter.endInterval("LiveVectorZoom", interval)
            } else {
                resizeDocument(to: next, centeredAt: point)
            }
        }
        scheduleMagnificationNotification()
    }

    /// Пинч и живой ресайз дают десятки тиков за кадр — модель уведомляется
    /// один раз за проход main runloop, последним значением.
    func scheduleMagnificationNotification() {
        guard !pendingMagnificationNotification else { return }
        pendingMagnificationNotification = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            pendingMagnificationNotification = false
            magnificationChanged(presentationMagnification)
        }
    }

    func setCustomMagnification(_ magnification: CGFloat, centeredAt point: CGPoint) {
        magnificationMode = .custom
        setCanvasMagnification(magnification, centeredAt: point)
    }

    var imageCenter: CGPoint {
        switch contentScalingMode {
        case .scrollViewMagnification:
            CGPoint(x: imagePointSize.width / 2, y: imagePointSize.height / 2)
        case .documentResize:
            CGPoint(
                x: imagePointSize.width * presentationMagnification / 2,
                y: imagePointSize.height * presentationMagnification / 2
            )
        }
    }

    var magnificationTolerance: CGFloat {
        magnificationTolerance(for: fittedMagnification)
    }

    func magnificationTolerance(for reference: CGFloat) -> CGFloat {
        let imageExtent = max(imagePointSize.width, imagePointSize.height, 1)
        let backingScale = max(window?.backingScaleFactor ?? 1, 1)
        let halfPixel = 0.5 / (imageExtent * backingScale)
        let floatingPointNoise = max(abs(reference), 1) * CGFloat.ulpOfOne * 16
        return max(halfPixel, floatingPointNoise)
    }

    func resizeDocument(to magnification: CGFloat, centeredAt point: CGPoint) {
        let oldSize = documentView?.frame.size ?? CGSize(
            width: imagePointSize.width * presentationMagnification,
            height: imagePointSize.height * presentationMagnification
        )
        let visible = documentVisibleRect
        let sourceAnchor = CGPoint(
            x: oldSize.width > 0 ? point.x / oldSize.width : 0.5,
            y: oldSize.height > 0 ? point.y / oldSize.height : 0.5
        )
        let viewportAnchor = CGPoint(
            x: visible.width > 0 ? (point.x - visible.minX) / visible.width : 0.5,
            y: visible.height > 0 ? (point.y - visible.minY) / visible.height : 0.5
        )

        presentationMagnification = magnification
        updateDocumentFrameForWindowTransition()
        documentView?.layoutSubtreeIfNeeded()
        let targetPoint = CGPoint(
            x: (documentView?.frame.width ?? oldSize.width) * sourceAnchor.x,
            y: (documentView?.frame.height ?? oldSize.height) * sourceAnchor.y
        )
        applyDocumentMagnification(centeredAt: targetPoint)
        let rendererOwnsAnActiveDeformation = windowTarget?.kind.deformsNativeSurface == true
            && documentView is ImageCanvasWindowTargetResponding
        guard !rendererOwnsAnActiveDeformation else { return }

        var bounds = contentView.bounds
        bounds.origin = CGPoint(
            x: targetPoint.x - bounds.width * viewportAnchor.x,
            y: targetPoint.y - bounds.height * viewportAnchor.y
        )
        bounds = contentView.constrainBoundsRect(bounds)
        contentView.scroll(to: bounds.origin)
        reflectScrolledClipView(contentView)
    }

    func applyDocumentMagnification(centeredAt point: CGPoint) {
        guard contentScalingMode == .documentResize else { return }
        (documentView as? ImageCanvasDocumentScaling)?.imageCanvasSetMagnification(
            presentationMagnification,
            centeredAt: point
        )
    }

    var hasActiveWindowTarget: Bool {
        windowTarget != nil
    }
}
