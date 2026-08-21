import CoreGraphics

enum ScrollViewportGeometry {
    static func proposedOrigin(
        horizontalDelta: CGFloat,
        verticalDelta: CGFloat,
        from origin: CGPoint,
        magnification: CGFloat,
        documentIsFlipped: Bool
    ) -> CGPoint {
        let scale = max(magnification, 0.01)
        let verticalDirection: CGFloat = documentIsFlipped ? -1 : 1
        return CGPoint(
            x: origin.x - horizontalDelta / scale,
            y: origin.y + verticalDelta * verticalDirection / scale
        )
    }
}
