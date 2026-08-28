import AppKit

/// Pure state for the native side of one text viewport. It keeps the stable
/// logical page and accumulates zoom input while a WebKit transaction is in flight.
@MainActor
final class TextDocumentViewportState {
    struct Checkpoint {
        let logicalPageWidth: CGFloat?
        let desiredMagnification: CGFloat?
    }

    private static let maximumMagnification: CGFloat = 16

    private(set) var logicalPageWidth: CGFloat?
    private(set) var isApplyingZoom = false
    private var desiredMagnification: CGFloat?

    func reset() {
        logicalPageWidth = nil
        isApplyingZoom = false
        desiredMagnification = 1
    }

    func checkpoint() -> Checkpoint {
        Checkpoint(
            logicalPageWidth: logicalPageWidth,
            desiredMagnification: desiredMagnification
        )
    }

    func restore(_ checkpoint: Checkpoint) {
        logicalPageWidth = checkpoint.logicalPageWidth
        desiredMagnification = checkpoint.desiredMagnification
        isApplyingZoom = false
    }

    @discardableResult
    func prepare(viewportWidth: CGFloat, magnification: CGFloat) -> CGFloat? {
        if logicalPageWidth == nil, viewportWidth >= 100 {
            logicalPageWidth = viewportWidth / max(magnification, 0.01)
        }
        if desiredMagnification == nil {
            desiredMagnification = magnification
        }
        return logicalPageWidth
    }

    @discardableResult
    func rebaseAfterExternalResize(
        viewportWidth: CGFloat,
        magnification: CGFloat
    ) -> CGFloat? {
        guard !isApplyingZoom, abs(magnification - 1) < 0.001,
              viewportWidth >= 100
        else { return logicalPageWidth }
        logicalPageWidth = viewportWidth
        return logicalPageWidth
    }

    func proposedMagnification(
        currentMagnification: CGFloat,
        factor: CGFloat
    ) -> CGFloat? {
        guard factor.isFinite, factor > 0, factor != 1 else { return nil }
        let proposed = (desiredMagnification ?? currentMagnification) * factor
        guard proposed.isFinite, proposed > 0 else { return nil }
        return min(proposed, Self.maximumMagnification)
    }

    func requestMagnification(_ requestedMagnification: CGFloat) -> CGFloat? {
        guard requestedMagnification.isFinite, requestedMagnification > 0 else { return nil }
        let requested = min(requestedMagnification, Self.maximumMagnification)
        desiredMagnification = requested
        return requested
    }

    func acceptCommittedMagnification(_ committedMagnification: CGFloat) {
        guard committedMagnification.isFinite, committedMagnification > 0 else { return }
        desiredMagnification = min(committedMagnification, Self.maximumMagnification)
    }

    func intendedMagnification(fallback: CGFloat) -> CGFloat {
        desiredMagnification ?? fallback
    }

    func beginApplyingZoom() {
        isApplyingZoom = true
    }

    func endApplyingZoom() {
        isApplyingZoom = false
    }
}
