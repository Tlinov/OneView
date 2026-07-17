import CoreGraphics
@testable import Imagen
import Testing

struct WindowFirstMagnificationTests {
    @Test func ignoresTheZeroDeltaAtGestureStart() {
        var magnification = WindowFirstMagnification()
        var resizeAttempts = 0

        magnification.begin()
        let action = magnification.update(magnification: 0) { _ in
            resizeAttempts += 1
            return WindowZoomResult(resizedWindow: true, canvasFactor: nil)
        }

        #expect(action == .waiting)
        #expect(resizeAttempts == 0)
    }

    @Test func accumulatesSmallDeltasBeforeChoosingATarget() throws {
        var magnification = WindowFirstMagnification(minimumEffectiveDelta: 0.01)
        var receivedFactor: CGFloat?

        magnification.begin()
        let resized = WindowZoomResult(resizedWindow: true, canvasFactor: nil)
        #expect(magnification.update(magnification: 0.004) { _ in resized } == .waiting)
        #expect(magnification.update(magnification: 0.004) { _ in resized } == .waiting)
        let action = magnification.update(magnification: 0.004) { factor in
            receivedFactor = factor
            return resized
        }

        #expect(action == .resizedWindow)
        #expect(receivedFactor != nil)
        #expect(try #require(receivedFactor) > 1.01)
    }

    @Test func staysWithTheWindowUntilItReachesTheBoundary() {
        var magnification = WindowFirstMagnification()
        var resizeAttempts = 0
        let resizeWindow: (CGFloat) -> WindowZoomResult = { factor in
            resizeAttempts += 1
            return resizeAttempts == 1
                ? WindowZoomResult(resizedWindow: true, canvasFactor: nil)
                : WindowZoomResult(resizedWindow: false, canvasFactor: factor)
        }

        magnification.begin()
        #expect(magnification.update(magnification: 0.1, resizeWindow: resizeWindow) == .resizedWindow)
        #expect(magnification.update(magnification: 0.1, resizeWindow: resizeWindow) == .zoomCanvas(1.1))
        #expect(magnification.update(magnification: 0.05, resizeWindow: resizeWindow) == .zoomCanvas(1.05))
        #expect(resizeAttempts == 2)
    }

    @Test func preservesTheResidualZoomWhenTheWindowCrossesTheSecondBoundary() {
        var magnification = WindowFirstMagnification()
        magnification.begin()

        let action = magnification.update(magnification: 0.25) { _ in
            WindowZoomResult(resizedWindow: true, canvasFactor: 1.08)
        }

        #expect(action == .resizedWindowAndZoomCanvas(1.08))
    }
}
