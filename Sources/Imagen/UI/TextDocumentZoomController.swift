import AppKit

/// Owns the shared window-first zoom lifecycle for rendered and plain-text documents.
final class TextDocumentZoomController {
    struct Target: Equatable {
        let magnification: CGFloat
        let windowScreenAnchor: CGPoint?

        var resizedWindow: Bool {
            windowScreenAnchor != nil
        }
    }

    struct MagnificationStep: Equatable {
        let factor: CGFloat
        let screenAnchor: CGPoint?
    }

    private var coupledMagnification: CGFloat = 1
    private var accumulatedGestureFactor: CGFloat = 1
    private var gestureScreenAnchor: CGPoint?
    private var lastCommandID: UUID?

    func reset() {
        coupledMagnification = 1
        accumulatedGestureFactor = 1
        gestureScreenAnchor = nil
    }

    func factor(for command: ViewerControls.Event?) -> CGFloat? {
        guard let command, command.id != lastCommandID else { return nil }
        lastCommandID = command.id
        return switch command.command {
        case .zoomIn: 1.25
        case .zoomOut: 0.8
        case .fit, .actualSize: nil
        }
    }

    func magnificationStep(
        for event: NSEvent,
        screenAnchor: CGPoint?
    ) -> MagnificationStep? {
        magnificationStep(
            phase: event.phase,
            magnification: event.magnification,
            screenAnchor: screenAnchor
        )
    }

    func magnificationStep(
        phase: NSEvent.Phase,
        magnification: CGFloat,
        screenAnchor: CGPoint?
    ) -> MagnificationStep? {
        if phase.contains(.began) {
            accumulatedGestureFactor = 1
            gestureScreenAnchor = screenAnchor
        } else if gestureScreenAnchor == nil {
            gestureScreenAnchor = screenAnchor
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            accumulatedGestureFactor = 1
            gestureScreenAnchor = nil
            return nil
        }
        accumulatedGestureFactor *= min(max(1 + magnification, 0.1), 10)
        guard abs(accumulatedGestureFactor - 1) >= 0.002 else { return nil }
        defer { accumulatedGestureFactor = 1 }
        return MagnificationStep(
            factor: accumulatedGestureFactor,
            screenAnchor: gestureScreenAnchor
        )
    }

    func target(
        factor: CGFloat,
        currentMagnification: CGFloat,
        resizeWindow: ViewerWindowZoomHandler
    ) -> Target? {
        guard factor.isFinite, factor > 0, factor != 1 else { return nil }
        if factor < 1, currentMagnification > coupledMagnification + 0.001 {
            return Target(
                magnification: max(currentMagnification * factor, coupledMagnification),
                windowScreenAnchor: nil
            )
        }
        if let transition = resizeWindow(factor) {
            coupledMagnification *= transition.scaleFactor
            return Target(
                magnification: coupledMagnification,
                windowScreenAnchor: transition.screenAnchor
            )
        }
        guard factor > 1 else { return nil }
        return Target(
            magnification: min(currentMagnification * factor, 16),
            windowScreenAnchor: nil
        )
    }
}
