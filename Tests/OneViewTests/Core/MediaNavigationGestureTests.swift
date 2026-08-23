@testable import OneView
import Testing

struct MediaNavigationGestureTests {
    @Test func horizontalGestureNavigatesOnceAfterCrossingItsThreshold() {
        var gesture = MediaNavigationGesture()

        #expect(gesture.update(horizontalDelta: 24, verticalDelta: 3, threshold: 56) == nil)
        #expect(gesture.update(horizontalDelta: 34, verticalDelta: 2, threshold: 56) == .horizontal(.next))
        #expect(gesture.update(horizontalDelta: -80, verticalDelta: 0, threshold: 56) == nil)

        gesture.reset()
        #expect(gesture.update(horizontalDelta: -60, verticalDelta: 4, threshold: 56) == .horizontal(.previous))
    }

    @Test func verticalGestureIsClassifiedAsPageNavigation() {
        var gesture = MediaNavigationGesture()

        #expect(gesture.update(horizontalDelta: 20, verticalDelta: 40, threshold: 56) == nil)
        #expect(gesture.update(horizontalDelta: 20, verticalDelta: 35, threshold: 56) == .vertical(.next))
    }
}
