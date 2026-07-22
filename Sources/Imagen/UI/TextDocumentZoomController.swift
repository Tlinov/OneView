import AppKit

/// Owns the shared window-first zoom lifecycle for rendered and plain-text documents.
final class TextDocumentZoomController {
    private var coupledMagnification: CGFloat = 1
    private var accumulatedGestureFactor: CGFloat = 1
    private var lastCommandID: UUID?

    func reset() {
        coupledMagnification = 1
        accumulatedGestureFactor = 1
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

    func factor(for event: NSEvent) -> CGFloat? {
        if event.phase.contains(.began) {
            accumulatedGestureFactor = 1
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            accumulatedGestureFactor = 1
            return nil
        }
        accumulatedGestureFactor *= min(max(1 + event.magnification, 0.1), 10)
        guard abs(accumulatedGestureFactor - 1) >= 0.002 else { return nil }
        defer { accumulatedGestureFactor = 1 }
        return accumulatedGestureFactor
    }

    func targetMagnification(
        factor: CGFloat,
        currentMagnification: CGFloat,
        screenAnchor: CGPoint? = nil,
        resizeWindow: ViewerWindowZoomHandler
    ) -> CGFloat? {
        guard factor.isFinite, factor > 0, factor != 1 else { return nil }
        if factor < 1, currentMagnification > coupledMagnification + 0.001 {
            return max(currentMagnification * factor, coupledMagnification)
        }
        if let transition = resizeWindow(factor, screenAnchor) {
            coupledMagnification *= transition.scaleFactor
            return coupledMagnification
        }
        guard factor > 1 else { return nil }
        return min(currentMagnification * factor, 16)
    }
}
