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
            return true
        }

        #expect(action == .waiting)
        #expect(resizeAttempts == 0)
    }

    @Test func accumulatesSmallDeltasBeforeChoosingATarget() throws {
        var magnification = WindowFirstMagnification(minimumEffectiveDelta: 0.01)
        var receivedFactor: CGFloat?

        magnification.begin()
        #expect(magnification.update(magnification: 0.004) { _ in true } == .waiting)
        #expect(magnification.update(magnification: 0.004) { _ in true } == .waiting)
        let action = magnification.update(magnification: 0.004) { factor in
            receivedFactor = factor
            return true
        }

        #expect(action == .resizedWindow)
        #expect(receivedFactor != nil)
        #expect(try #require(receivedFactor) > 1.01)
    }

    @Test func staysWithTheWindowUntilItReachesTheBoundary() {
        var magnification = WindowFirstMagnification()
        var resizeAttempts = 0
        let resizeWindow: (CGFloat) -> Bool = { _ in
            resizeAttempts += 1
            return resizeAttempts == 1
        }

        magnification.begin()
        #expect(magnification.update(magnification: 0.1, resizeWindow: resizeWindow) == .resizedWindow)
        #expect(magnification.update(magnification: 0.1, resizeWindow: resizeWindow) == .zoomCanvas(1.1))
        #expect(magnification.update(magnification: 0.05, resizeWindow: resizeWindow) == .zoomCanvas(1.05))
        #expect(resizeAttempts == 2)
    }
}
