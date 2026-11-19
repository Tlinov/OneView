import AppKit

@MainActor
protocol CommandScrollZoomTarget: NSView {
    func consumeCommandScroll(_ event: NSEvent) -> Bool
}

/// Own a modified scroll through finger lift and momentum, even if Command is
/// released first. Only live vertical input changes magnification.
@MainActor
final class CommandScrollZoom {
    private var ownsGesture = false

    private var monitor: Any?

    /// AppKit and native document subviews can consume scroll events before
    /// the outer scroll view's responder method. Claim only this viewport.
    func observe(_ view: any CommandScrollZoomTarget) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        ownsGesture = false
        guard view.window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self, weak view] event in
            guard let self, let view, ownsGesture || event.modifierFlags.contains(.command),
                  let window = event.window, window === view.window,
                  let hit = window.contentViewHit(at: event.locationInWindow),
                  hit === view || hit.isDescendant(of: view)
            else { return event }
            return view.consumeCommandScroll(event) ? nil : event
        }
    }

    isolated deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    func consume(_ event: NSEvent, zoom: (CGFloat) -> Void) -> Bool {
        let phase = event.phase
        let momentum = event.momentumPhase
        let standalone = phase.isEmpty && momentum.isEmpty
        if standalone || phase.contains(.began) || phase.contains(.mayBegin) {
            ownsGesture = false
        }

        let command = event.modifierFlags.contains(.command)
        guard command || ownsGesture else { return false }
        if !momentum.isEmpty || phase.contains(.cancelled) {
            if phase.contains(.cancelled) || momentum.contains(.ended) || momentum.contains(.cancelled) {
                ownsGesture = false
            }
            return true
        }

        ownsGesture = !standalone
        let delta = event.scrollingDeltaY
        guard command, delta.isFinite, delta != 0,
              abs(delta) >= abs(event.scrollingDeltaX)
        else { return true }

        // A wheel reports lines per tick. A trackpad reports points, so each
        // unit represents a smaller change of scale.
        let precise = event.hasPreciseScrollingDeltas
        let limit: CGFloat = precise ? 120 : 4
        let distance = min(max(delta, -limit), limit)
        zoom(pow(precise ? 1.006 : 1.15, distance))
        return true
    }
}

extension NSWindow {
    func contentViewHit(at windowPoint: CGPoint) -> NSView? {
        guard let contentView else { return nil }
        // NSView.hitTest takes a point in its superview, including for flipped content.
        let point = contentView.superview?.convert(windowPoint, from: nil) ?? windowPoint
        return contentView.hitTest(point)
    }
}
