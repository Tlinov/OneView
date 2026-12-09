import AppKit
@testable import OneView
import Testing

struct MediaScrollGestureRouterTests {
    @Test func oneNavigationGestureProducesOneTransition() throws {
        var router = MediaScrollGestureRouter()

        let beginning = try router.route(
            scrollEvent(horizontal: 47, phase: .began),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )
        let threshold = try router.route(
            scrollEvent(horizontal: 1, phase: .changed),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )
        let tail = try router.route(
            scrollEvent(horizontal: 80, phase: .changed),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )

        #expect(beginning == .suppress)
        #expect(threshold == .navigate(.horizontal(.next)))
        #expect(tail == .suppress)
    }

    @Test func viewportHandsOffOnlyAfterAFullThresholdBeyondItsEdge() throws {
        var router = MediaScrollGestureRouter()
        var viewportCanConsume = true
        let beginning = try router.route(
            scrollEvent(vertical: 20, phase: .began),
            viewportCanConsume: { _ in viewportCanConsume },
            navigationIsAvailable: { _ in true }
        )
        viewportCanConsume = false
        let edge = try router.route(
            scrollEvent(vertical: 47, phase: .changed),
            viewportCanConsume: { _ in viewportCanConsume },
            navigationIsAvailable: { _ in true }
        )
        let threshold = try router.route(
            scrollEvent(vertical: 1, phase: .changed),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )

        #expect(beginning == .viewport)
        #expect(edge == .suppress)
        #expect(threshold == .navigate(.vertical(.next)))
    }

    @Test func reversingAtTheEdgeReturnsTheGestureToTheViewport() throws {
        var router = MediaScrollGestureRouter()
        var consumableDirection = NavigationDirection.next
        _ = try router.route(
            scrollEvent(horizontal: 20, phase: .began),
            viewportCanConsume: { intent in
                intent.swipe == .horizontal(consumableDirection)
            },
            navigationIsAvailable: { _ in true }
        )
        consumableDirection = .previous
        let edge = try router.route(
            scrollEvent(horizontal: 30, phase: .changed),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )
        let reversal = try router.route(
            scrollEvent(horizontal: -10, phase: .changed),
            viewportCanConsume: { intent in
                intent.swipe == .horizontal(.previous)
            },
            navigationIsAvailable: { _ in true }
        )

        #expect(edge == .suppress)
        #expect(reversal == .viewport)
    }

    @Test func momentumAtTheViewportEdgeCannotNavigate() throws {
        var router = MediaScrollGestureRouter()
        _ = try router.route(
            scrollEvent(horizontal: 20, phase: .began),
            viewportCanConsume: { _ in true },
            navigationIsAvailable: { _ in true }
        )
        let fingersLifted = try router.route(
            scrollEvent(horizontal: 0, phase: .ended),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )
        let momentum = try router.route(
            scrollEvent(horizontal: 80, momentum: .begin),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )

        #expect(fingersLifted == .viewport)
        #expect(momentum == .viewport)
    }

    @Test func viewportKeepsItsMomentumAfterTheFingersLift() throws {
        var router = MediaScrollGestureRouter()

        let beginning = try router.route(
            scrollEvent(horizontal: 20, phase: .began),
            viewportCanConsume: { _ in true },
            navigationIsAvailable: { _ in true }
        )
        let fingersLifted = try router.route(
            scrollEvent(horizontal: 0, phase: .ended),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )
        let momentum = try router.route(
            scrollEvent(horizontal: 20, momentum: .begin),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )

        #expect(beginning == .viewport)
        #expect(fingersLifted == .viewport)
        #expect(momentum == .viewport)
    }

    @Test func nextGestureMayBeginClearsTheCompletedViewportOwner() throws {
        var router = MediaScrollGestureRouter()
        _ = try router.route(
            scrollEvent(horizontal: 20, phase: .began),
            viewportCanConsume: { _ in true },
            navigationIsAvailable: { _ in true }
        )
        _ = try router.route(
            scrollEvent(horizontal: 0, phase: .ended),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )

        let mayBegin = try router.route(
            scrollEvent(phase: .mayBegin),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )
        let nextGesture = try router.route(
            scrollEvent(horizontal: 60, phase: .began),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )

        #expect(mayBegin == .suppress)
        #expect(nextGesture == .navigate(.horizontal(.next)))
    }

    @Test func orphanedMomentumIsSuppressedWithoutItsOriginalOwner() throws {
        var router = MediaScrollGestureRouter()

        let route = try router.route(
            scrollEvent(horizontal: 100, momentum: .begin),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )

        #expect(route == .suppress)
    }

    @Test func navigationCanBecomeAvailableWhileGestureIsPending() throws {
        var router = MediaScrollGestureRouter()

        let beginning = try router.route(
            scrollEvent(horizontal: 60, phase: .began),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in false }
        )
        let changed = try router.route(
            scrollEvent(horizontal: 10, phase: .changed),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )

        #expect(beginning == .suppress)
        #expect(changed == .navigate(.horizontal(.next)))
    }

    @Test func cancelledGestureCannotClaimNavigation() throws {
        var router = MediaScrollGestureRouter()

        let route = try router.route(
            scrollEvent(horizontal: 80, phase: .cancelled),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )

        #expect(route == .suppress)
    }

    @Test func dominantAxisIgnoresSmallCrossAxisNoise() throws {
        var router = MediaScrollGestureRouter()

        let route = try router.route(
            scrollEvent(horizontal: 60, vertical: 4, phase: .began),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )

        #expect(route == .navigate(.horizontal(.next)))
    }

    @Test func longHorizontalSwipeSurvivesVerticalNoiseInItsFirstPacket() throws {
        var router = MediaScrollGestureRouter()

        let beginning = try router.route(
            scrollEvent(horizontal: 1, vertical: 2, phase: .began),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )
        let changed = try router.route(
            scrollEvent(horizontal: 80, phase: .changed),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: { _ in true }
        )

        #expect(beginning == .suppress)
        #expect(changed == .navigate(.horizontal(.next)))
    }

    @Test func unavailableInitialDirectionCanRecoverAfterARealReversal() throws {
        var router = MediaScrollGestureRouter()
        let onlyPreviousIsAvailable: (NavigationSwipe) -> Bool = { swipe in
            swipe == .horizontal(.previous)
        }

        let unavailableDirection = try router.route(
            scrollEvent(horizontal: 60, phase: .began),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: onlyPreviousIsAvailable
        )
        let availableDirection = try router.route(
            scrollEvent(horizontal: -140, phase: .changed),
            viewportCanConsume: { _ in false },
            navigationIsAvailable: onlyPreviousIsAvailable
        )

        #expect(unavailableDirection == .suppress)
        #expect(availableDirection == .navigate(.horizontal(.previous)))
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
        event.flags = []
        return try #require(NSEvent(cgEvent: event))
    }
}
