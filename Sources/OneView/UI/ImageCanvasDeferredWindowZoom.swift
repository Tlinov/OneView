import AppKit

/// The bounded part of a staged document that the native window may reveal.
/// Coordinates are in the document view, while `rendererSize` identifies the
/// exact native surface generation that must have produced the frame.
struct ImageCanvasWindowFrameRequest: Equatable {
    let rendererSize: CGSize
    let documentRect: CGRect
}

/// A renderer that crosses a process boundary confirms its staged frame before
/// `ImageCanvasScrollView` lets NSWindow reveal it. The scroll view remains the
/// only owner of camera, canvas, and window geometry.
@MainActor
protocol ImageCanvasDeferredWindowZoomParticipant: AnyObject {
    func imageCanvasConfirmWindowFrame(
        _ request: ImageCanvasWindowFrameRequest
    ) async throws
}

struct ImageCanvasDeferredWindowZoomState {
    enum Phase: Equatable {
        case active
        case confirmingFrame
    }

    let owner: ObjectIdentifier
    let baselineMagnification: CGFloat
    var accumulatedFactor: CGFloat = 1
    var plan: ViewerWindowZoomPlan?
    var targetMagnification: CGFloat
    var sourceAnchor = CGPoint(x: 0.5, y: 0.5)
    var viewportAnchor = CGPoint(x: 0.5, y: 0.5)
    var screenAnchor: CGPoint?
    var phase = Phase.active
}

extension ImageCanvasScrollView {
    var deferredWindowZoomParticipant: ImageCanvasDeferredWindowZoomParticipant? {
        documentView as? ImageCanvasDeferredWindowZoomParticipant
    }

    func screenPoint(forDocumentPoint point: CGPoint) -> CGPoint? {
        guard let documentView, let window else { return nil }
        return window.convertPoint(
            toScreen: documentView.convert(point, to: nil)
        )
    }

    /// Returns true when the cross-process renderer accepted ownership of this
    /// window step. During a gesture only the already clipped canvas changes;
    /// the native window is committed once, after the last frame receipt.
    @discardableResult
    func stageDeferredWindowZoom(by factor: CGFloat, centeredAt point: CGPoint) -> Bool {
        guard factor.isFinite, factor > 0,
              let documentView,
              deferredWindowZoomParticipant != nil
        else { return false }

        let owner = ObjectIdentifier(documentView)
        if deferredWindowZoomState?.owner != owner {
            cancelDeferredWindowZoom()
            deferredWindowZoomState = ImageCanvasDeferredWindowZoomState(
                owner: owner,
                baselineMagnification: presentationMagnification,
                targetMagnification: presentationMagnification
            )
        } else {
            deferredWindowCommitTask?.cancel()
            deferredWindowCommitTask = nil
            deferredWindowZoomRevision &+= 1
            deferredWindowZoomState?.phase = .active
        }

        guard var state = deferredWindowZoomState else { return false }
        state.accumulatedFactor = min(
            max(state.accumulatedFactor * factor, 0.01),
            100
        )

        let oldSize = documentView.frame.size
        let visible = documentVisibleRect
        state.sourceAnchor = CGPoint(
            x: oldSize.width > 0 ? point.x / oldSize.width : 0.5,
            y: oldSize.height > 0 ? point.y / oldSize.height : 0.5
        )
        state.viewportAnchor = CGPoint(
            x: visible.width > 0 ? (point.x - visible.minX) / visible.width : 0.5,
            y: visible.height > 0 ? (point.y - visible.minY) / visible.height : 0.5
        )
        state.screenAnchor = screenPoint(forDocumentPoint: point)
        state.plan = windowScaler.plan(
            state.accumulatedFactor,
            magnificationGestureIsActive ? state.screenAnchor : nil
        )

        state.targetMagnification = deferredWindowTargetMagnification(for: state)

        // Shrinking a canvas inside the still-large window would itself expose
        // black seams. Keep covering the current viewport until the one final
        // window shrink; growth can be rendered ahead of the clipped window.
        let currentCoverage = ImageDisplayGeometry.coveringMagnification(
            imageSize: imagePointSize,
            viewport: contentSize
        )
        let previewMagnification = max(state.targetMagnification, currentCoverage)
        deferredWindowZoomState = state
        magnificationMode = .custom
        setCanvasMagnification(
            constrainedMagnification(previewMagnification),
            centeredAt: point
        )
        if !magnificationGestureIsActive {
            confirmAndCommitDeferredWindowZoom()
        }
        return true
    }

    func resumeDeferredWindowZoom() {
        guard deferredWindowZoomState != nil else { return }
        deferredWindowCommitTask?.cancel()
        deferredWindowCommitTask = nil
        deferredWindowZoomRevision &+= 1
        deferredWindowZoomState?.phase = .active
    }

    func confirmAndCommitDeferredWindowZoom() {
        guard !magnificationGestureIsActive,
              var state = deferredWindowZoomState
        else { return }
        guard let plan = state.plan else {
            finishDeferredWindowZoomWithoutWindowChange(state)
            return
        }
        guard let participant = deferredWindowZoomParticipant else {
            cancelDeferredWindowZoom()
            return
        }

        deferredWindowZoomRevision &+= 1
        let revision = deferredWindowZoomRevision
        state.phase = .confirmingFrame
        deferredWindowZoomState = state
        let request = windowFrameRequest(for: state, plan: plan)
        let needsAdvanceRendering = state.targetMagnification
            >= presentationMagnification - magnificationTolerance

        deferredWindowCommitTask?.cancel()
        deferredWindowCommitTask = Task { @MainActor [weak self, weak documentView] in
            guard let self, let documentView else { return }
            do {
                if needsAdvanceRendering {
                    try await participant.imageCanvasConfirmWindowFrame(request)
                } else {
                    // A shrink clips the existing complete surface first; no
                    // undisplayed smaller surface needs to be manufactured.
                    await Task.yield()
                }
                try Task.checkCancellation()
                guard deferredWindowZoomRevision == revision,
                      deferredWindowZoomState?.phase == .confirmingFrame,
                      self.documentView === documentView
                else { return }
                commitDeferredWindowZoom(state, plan: plan)
            } catch {
                guard deferredWindowZoomRevision == revision,
                      !Task.isCancelled
                else { return }
                // A missing remote frame never authorizes native window
                // growth. The already usable canvas remains zoomed in-place.
                deferredWindowCommitTask = nil
                deferredWindowZoomState = nil
            }
        }
    }

    func cancelDeferredWindowZoom() {
        deferredWindowZoomRevision &+= 1
        deferredWindowCommitTask?.cancel()
        deferredWindowCommitTask = nil
        deferredWindowZoomState = nil
    }
}

private extension ImageCanvasScrollView {
    func deferredWindowTargetMagnification(
        for state: ImageCanvasDeferredWindowZoomState
    ) -> CGFloat {
        guard let plan = state.plan else { return state.baselineMagnification }
        let windowFactor = plan.magnification / max(plan.sourceMagnification, 0.001)
        let residualCanvasFactor = max(state.accumulatedFactor / windowFactor, 1)
        return ImageDisplayGeometry.coveringMagnification(
            imageSize: imagePointSize,
            viewport: plan.contentSize
        ) * residualCanvasFactor
    }

    func finishDeferredWindowZoomWithoutWindowChange(
        _ state: ImageCanvasDeferredWindowZoomState
    ) {
        let targetPoint = CGPoint(
            x: (documentView?.frame.width ?? 0) * state.sourceAnchor.x,
            y: (documentView?.frame.height ?? 0) * state.sourceAnchor.y
        )
        setCanvasMagnification(state.baselineMagnification, centeredAt: targetPoint)
        restoreDocumentAnchor(
            state.sourceAnchor,
            at: state.screenAnchor,
            fallbackViewportAnchor: state.viewportAnchor
        )
        deferredWindowZoomState = nil
        deferredWindowCommitTask = nil
        if abs(presentationMagnification - fittedMagnification) <= magnificationTolerance {
            magnificationMode = .fitted
        }
    }

    func commitDeferredWindowZoom(
        _ state: ImageCanvasDeferredWindowZoomState,
        plan: ViewerWindowZoomPlan
    ) {
        defer {
            deferredWindowCommitTask = nil
            deferredWindowZoomState = nil
        }
        guard let transition = windowScaler.commit(plan) else { return }

        window?.contentView?.layoutSubtreeIfNeeded()
        updateFittedMagnification(viewport: transition.contentSize)
        let windowFactor = plan.magnification / max(plan.sourceMagnification, 0.001)
        let residualCanvasFactor = max(state.accumulatedFactor / windowFactor, 1)
        let targetMagnification = constrainedMagnification(
            ImageDisplayGeometry.coveringMagnification(
                imageSize: imagePointSize,
                viewport: transition.contentSize
            ) * residualCanvasFactor
        )
        let currentSize = documentView?.frame.size ?? .zero
        let targetPoint = CGPoint(
            x: currentSize.width * state.sourceAnchor.x,
            y: currentSize.height * state.sourceAnchor.y
        )
        setCanvasMagnification(targetMagnification, centeredAt: targetPoint)
        restoreDocumentAnchor(
            state.sourceAnchor,
            at: state.screenAnchor,
            fallbackViewportAnchor: state.viewportAnchor
        )
        magnificationMode = abs(targetMagnification - fittedMagnification)
            <= magnificationTolerance ? .fitted : .custom
    }

    func windowFrameRequest(
        for state: ImageCanvasDeferredWindowZoomState,
        plan: ViewerWindowZoomPlan
    ) -> ImageCanvasWindowFrameRequest {
        guard let documentView else {
            return ImageCanvasWindowFrameRequest(rendererSize: .zero, documentRect: .zero)
        }
        let documentSize = documentView.bounds.size
        let requestedSize = CGSize(
            width: min(plan.contentSize.width, documentSize.width),
            height: min(plan.contentSize.height, documentSize.height)
        )
        let targetPoint = CGPoint(
            x: documentSize.width * state.sourceAnchor.x,
            y: documentSize.height * state.sourceAnchor.y
        )
        var origin = CGPoint(
            x: targetPoint.x - requestedSize.width * state.viewportAnchor.x,
            y: targetPoint.y - requestedSize.height * state.viewportAnchor.y
        )
        origin.x = min(max(origin.x, 0), max(documentSize.width - requestedSize.width, 0))
        origin.y = min(max(origin.y, 0), max(documentSize.height - requestedSize.height, 0))
        return ImageCanvasWindowFrameRequest(
            rendererSize: documentSize,
            documentRect: CGRect(origin: origin, size: requestedSize)
        )
    }

    func restoreDocumentAnchor(
        _ sourceAnchor: CGPoint,
        at screenPoint: CGPoint?,
        fallbackViewportAnchor: CGPoint
    ) {
        guard let documentView else { return }
        let targetPoint = CGPoint(
            x: documentView.frame.width * sourceAnchor.x,
            y: documentView.frame.height * sourceAnchor.y
        )
        let viewportPoint: CGPoint
        if let screenPoint, let window {
            let point = contentView.convert(
                window.convertPoint(fromScreen: screenPoint),
                from: nil
            )
            viewportPoint = CGPoint(
                x: point.x - contentView.bounds.minX,
                y: point.y - contentView.bounds.minY
            )
        } else {
            viewportPoint = CGPoint(
                x: contentView.bounds.width * fallbackViewportAnchor.x,
                y: contentView.bounds.height * fallbackViewportAnchor.y
            )
        }
        var bounds = contentView.bounds
        bounds.origin = CGPoint(
            x: targetPoint.x - viewportPoint.x,
            y: targetPoint.y - viewportPoint.y
        )
        bounds = contentView.constrainBoundsRect(bounds)
        contentView.scroll(to: bounds.origin)
        reflectScrolledClipView(contentView)
    }
}
