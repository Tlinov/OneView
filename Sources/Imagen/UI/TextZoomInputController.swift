import AppKit

/// Normalizes commands and a trackpad gesture into multiplicative zoom steps.
/// It owns input continuity only; rendered viewport state belongs to each renderer.
final class TextZoomInputController {
    struct Step: Equatable {
        let factor: CGFloat
        let viewportAnchor: CGPoint
    }

    private var accumulatedGestureFactor: CGFloat = 1
    private var gestureViewportAnchor: CGPoint?
    private var lastCommandID: UUID?

    func reset() {
        accumulatedGestureFactor = 1
        gestureViewportAnchor = nil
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

    func step(
        phase: NSEvent.Phase,
        magnification: CGFloat,
        viewportAnchor: CGPoint
    ) -> Step? {
        if phase.contains(.began) {
            accumulatedGestureFactor = 1
            gestureViewportAnchor = viewportAnchor
        } else if gestureViewportAnchor == nil {
            gestureViewportAnchor = viewportAnchor
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            reset()
            return nil
        }
        accumulatedGestureFactor *= min(max(1 + magnification, 0.1), 10)
        guard abs(accumulatedGestureFactor - 1) >= 0.002 else { return nil }
        defer { accumulatedGestureFactor = 1 }
        return Step(
            factor: accumulatedGestureFactor,
            viewportAnchor: gestureViewportAnchor ?? viewportAnchor
        )
    }
}
