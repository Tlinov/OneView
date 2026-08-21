import AppKit
@testable import Imagen
import Testing

struct MediaScrollGestureRouterTests {
    @Test func oneNavigationGestureProducesOneTransition() throws {
        var router = MediaScrollGestureRouter()

        let beginning = try router.route(
            scrollEvent(horizontal: 30, phase: .began),
            viewportCanConsume: { _, _ in false },
            navigationIsAvailable: { _ in true }
        )
        let threshold = try router.route(
            scrollEvent(horizontal: 30, phase: .changed),
            viewportCanConsume: { _, _ in false },
            navigationIsAvailable: { _ in true }
        )
        let tail = try router.route(
            scrollEvent(horizontal: 80, phase: .changed),
            viewportCanConsume: { _, _ in false },
            navigationIsAvailable: { _ in true }
        )

        #expect(beginning == .suppress)
        #expect(threshold == .navigate(.horizontal(.next)))
        #expect(tail == .suppress)
    }

    @Test func viewportKeepsTheWholeGestureAfterReachingItsEdge() throws {
        var router = MediaScrollGestureRouter()
        var viewportCanConsume = true
        let beginning = try router.route(
            scrollEvent(vertical: 20, phase: .began),
            viewportCanConsume: { _, _ in viewportCanConsume },
            navigationIsAvailable: { _ in true }
        )
        viewportCanConsume = false
        let edge = try router.route(
            scrollEvent(vertical: 80, phase: .changed),
            viewportCanConsume: { _, _ in viewportCanConsume },
            navigationIsAvailable: { _ in true }
        )
        _ = try router.route(
            scrollEvent(vertical: 0, phase: .ended),
            viewportCanConsume: { _, _ in false },
            navigationIsAvailable: { _ in true }
        )
        let nextGesture = try router.route(
            scrollEvent(vertical: 60, phase: .began),
            viewportCanConsume: { _, _ in false },
            navigationIsAvailable: { _ in true }
        )

        #expect(beginning == .native(.viewport))
        #expect(edge == .native(.viewport))
        #expect(nextGesture == .navigate(.vertical(.next)))
    }

    @Test func momentumNeverBecomesNavigation() throws {
        var router = MediaScrollGestureRouter()

        let route = try router.route(
            scrollEvent(horizontal: 100, momentum: .begin),
            viewportCanConsume: { _, _ in false },
            navigationIsAvailable: { _ in true }
        )

        #expect(route == .native(.bounce))
    }

    @Test func unavailableNeighborUsesNativeBounce() throws {
        var router = MediaScrollGestureRouter()

        let route = try router.route(
            scrollEvent(horizontal: 80, phase: .began),
            viewportCanConsume: { _, _ in false },
            navigationIsAvailable: { _ in false }
        )

        #expect(route == .native(.bounce))
    }

    @Test func dominantAxisIgnoresSmallCrossAxisNoise() throws {
        var router = MediaScrollGestureRouter()

        let route = try router.route(
            scrollEvent(horizontal: 60, vertical: 4, phase: .began),
            viewportCanConsume: { _, _ in false },
            navigationIsAvailable: { _ in true }
        )

        #expect(route == .navigate(.horizontal(.next)))
    }

    private func scrollEvent(
        horizontal: Int32 = 0,
        vertical: Int32 = 0,
        phase: CGScrollPhase? = nil,
        momentum: CGMomentumScrollPhase? = nil
    ) throws -> NSEvent {
        let event = try #require(CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: vertical,
            wheel2: horizontal,
            wheel3: 0
        ))
        if let phase {
            event.setIntegerValueField(
                .scrollWheelEventScrollPhase,
                value: Int64(phase.rawValue)
            )
        }
        if let momentum {
            event.setIntegerValueField(
                .scrollWheelEventMomentumPhase,
                value: Int64(momentum.rawValue)
            )
        }
        return try #require(NSEvent(cgEvent: event))
    }
}
