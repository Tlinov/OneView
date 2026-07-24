import AppKit

enum ScrollViewportGeometry {
    static func proposedOrigin(
        for event: NSEvent,
        from origin: CGPoint,
        magnification: CGFloat,
        documentIsFlipped: Bool
    ) -> CGPoint {
        let scale = max(magnification, 0.01)
        let verticalDirection: CGFloat = documentIsFlipped ? -1 : 1
        return CGPoint(
            x: origin.x - event.scrollingDeltaX / scale,
            y: origin.y + event.scrollingDeltaY * verticalDirection / scale
        )
    }
}
