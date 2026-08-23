import AppKit

/// Normalizes commands and a trackpad gesture into multiplicative zoom steps.
/// It owns input continuity only; rendered viewport state belongs to each renderer.
final class TextZoomInputController {
    struct Step: Equatable {
        let factor: CGFloat
        let viewportAnchor: CGPoint
    }

    private var gesture = MagnificationGestureAccumulator()
    private var gestureViewportAnchor: CGPoint?
    private var lastCommandID: UUID?

    init(lastCommandID: UUID? = nil) {
        self.lastCommandID = lastCommandID
    }

    func reset() {
        gesture.reset()
        gestureViewportAnchor = nil
    }

    func seedCommandID(_ commandID: UUID?) {
        lastCommandID = commandID
    }

    func command(for event: ViewerControls.Event?) -> ViewerControls.Command? {
        guard let event, event.id != lastCommandID else { return nil }
        lastCommandID = event.id
        return event.command
    }

    func step(
        phase: NSEvent.Phase,
        magnification: CGFloat,
        viewportAnchor: CGPoint
    ) -> Step? {
        if phase.contains(.began) {
            gesture.reset()
            gestureViewportAnchor = viewportAnchor
        } else if gestureViewportAnchor == nil {
            gestureViewportAnchor = viewportAnchor
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            reset()
            return nil
        }
        guard let factor = gesture.consume(phase: phase, magnification: magnification) else {
            return nil
        }
        return Step(
            factor: factor,
            viewportAnchor: gestureViewportAnchor ?? viewportAnchor
        )
    }
}
