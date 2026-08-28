import AppKit

/// Pure state for the native side of one text viewport. It accumulates the
/// requested window scale while a true-size renderer transaction is in flight.
@MainActor
final class TextDocumentViewportState {
    struct Checkpoint {
        let desiredWindowMagnification: CGFloat?
        let acceptedWindowMagnification: CGFloat?
    }

    private static let maximumMagnification: CGFloat = 16

    private(set) var isApplyingZoom = false
    private var desiredWindowMagnification: CGFloat?
    private var acceptedWindowMagnification: CGFloat?

    func reset() {
        isApplyingZoom = false
        desiredWindowMagnification = 1
        acceptedWindowMagnification = 1
    }

    func checkpoint() -> Checkpoint {
        Checkpoint(
            desiredWindowMagnification: desiredWindowMagnification,
            acceptedWindowMagnification: acceptedWindowMagnification
        )
    }

    func restore(_ checkpoint: Checkpoint) {
        desiredWindowMagnification = checkpoint.desiredWindowMagnification
        acceptedWindowMagnification = checkpoint.acceptedWindowMagnification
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
        acceptedWindowMagnification = 1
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

    func acceptCommittedWindowMagnification(
        _ committedMagnification: CGFloat,
        updatesIntent: Bool = true
    ) {
        guard committedMagnification.isFinite, committedMagnification > 0 else { return }
        let accepted = min(committedMagnification, Self.maximumMagnification)
        acceptedWindowMagnification = accepted
        if updatesIntent {
            desiredWindowMagnification = accepted
        }
    }

    func intendedWindowMagnification(fallback: CGFloat) -> CGFloat {
        desiredWindowMagnification ?? fallback
    }

    func lastAcceptedWindowMagnification(fallback: CGFloat) -> CGFloat {
        acceptedWindowMagnification ?? fallback
    }

    func rejectOutstandingIntent() {
        desiredWindowMagnification = acceptedWindowMagnification
    }

    func beginApplyingZoom() {
        isApplyingZoom = true
    }

    func endApplyingZoom() {
        isApplyingZoom = false
    }
}
