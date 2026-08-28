import AppKit

/// Pure state for the native side of one text viewport. It accumulates the
/// requested window scale while a true-size renderer transaction is in flight.
@MainActor
final class TextDocumentViewportState {
    struct Checkpoint {
        let desiredWindowMagnification: CGFloat?
    }

    private static let maximumMagnification: CGFloat = 16

    private(set) var isApplyingZoom = false
    private var desiredWindowMagnification: CGFloat?

    func reset() {
        isApplyingZoom = false
        desiredWindowMagnification = 1
    }

    func checkpoint() -> Checkpoint {
        Checkpoint(desiredWindowMagnification: desiredWindowMagnification)
    }

    func restore(_ checkpoint: Checkpoint) {
        desiredWindowMagnification = checkpoint.desiredWindowMagnification
        isApplyingZoom = false
    }

    func prepare(windowMagnification: CGFloat) {
        if desiredWindowMagnification == nil {
            desiredWindowMagnification = windowMagnification
        }
    }

    func rebaseAfterExternalResize() {
        guard !isApplyingZoom else { return }
        desiredWindowMagnification = 1
    }

    func proposedWindowMagnification(
        currentWindowMagnification: CGFloat,
        factor: CGFloat
    ) -> CGFloat? {
        guard factor.isFinite, factor > 0, factor != 1 else { return nil }
        let proposed = (desiredWindowMagnification ?? currentWindowMagnification) * factor
        guard proposed.isFinite, proposed > 0 else { return nil }
        return min(proposed, Self.maximumMagnification)
    }

    func requestWindowMagnification(_ requestedMagnification: CGFloat) -> CGFloat? {
        guard requestedMagnification.isFinite, requestedMagnification > 0 else { return nil }
        let requested = min(requestedMagnification, Self.maximumMagnification)
        desiredWindowMagnification = requested
        return requested
    }

    func acceptCommittedWindowMagnification(_ committedMagnification: CGFloat) {
        guard committedMagnification.isFinite, committedMagnification > 0 else { return }
        desiredWindowMagnification = min(committedMagnification, Self.maximumMagnification)
    }

    func intendedWindowMagnification(fallback: CGFloat) -> CGFloat {
        desiredWindowMagnification ?? fallback
    }

    func beginApplyingZoom() {
        isApplyingZoom = true
    }

    func endApplyingZoom() {
        isApplyingZoom = false
    }
}
