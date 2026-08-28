import AppKit

/// Normalizes commands and a trackpad gesture into multiplicative zoom steps.
/// It owns input continuity only; rendered viewport state belongs to each renderer.
final class TextZoomInputController {
    struct Step: Equatable {
        let factor: CGFloat
    }

    private var gesture = MagnificationGestureAccumulator()
    private var lastCommandID: UUID?

    init(lastCommandID: UUID? = nil) {
        self.lastCommandID = lastCommandID
    }

    func reset() {
        gesture.reset()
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
        magnification: CGFloat
    ) -> Step? {
        if phase.contains(.began) {
            gesture.reset()
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            reset()
            return nil
        }
        guard let factor = gesture.consume(phase: phase, magnification: magnification) else {
            return nil
        }
        return Step(factor: factor)
    }
}
