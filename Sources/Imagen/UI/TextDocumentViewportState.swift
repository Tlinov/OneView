import AppKit

/// Shared text-document geometry invariant. Renderers still own their native
/// viewport, while this state owns one logical page width and one window/detail
/// magnification transaction.
@MainActor
final class TextDocumentViewportState {
    private static let maximumMagnification: CGFloat = 16

    private(set) var logicalPageWidth: CGFloat?
    private(set) var isApplyingZoom = false

    func reset() {
        logicalPageWidth = nil
        isApplyingZoom = false
    }

    @discardableResult
    func prepare(viewportWidth: CGFloat, magnification: CGFloat) -> CGFloat? {
        if logicalPageWidth == nil, viewportWidth >= 100 {
            logicalPageWidth = viewportWidth / max(magnification, 0.01)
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

    func applyZoom(
        currentMagnification: CGFloat,
        factor: CGFloat,
        scaleWindow: TextDocumentWindowScaleHandler,
        apply: (CGFloat) -> Void
    ) {
        guard factor.isFinite, factor > 0, factor != 1 else { return }
        applyMagnification(
            currentMagnification: currentMagnification,
            requestedMagnification: currentMagnification * factor,
            scaleWindow: scaleWindow,
            apply: apply
        )
    }

    func applyMagnification(
        currentMagnification: CGFloat,
        requestedMagnification: CGFloat,
        scaleWindow: TextDocumentWindowScaleHandler,
        apply: (CGFloat) -> Void
    ) {
        guard requestedMagnification.isFinite, requestedMagnification > 0 else { return }
        let requested = min(requestedMagnification, Self.maximumMagnification)
        isApplyingZoom = true
        defer { isApplyingZoom = false }
        let resolved = scaleWindow(requested)?.documentMagnification
            ?? max(1, requested)
        guard abs(resolved - currentMagnification) > 0.000_001 else { return }
        apply(resolved)
    }
}
