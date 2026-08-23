import AppKit
@testable import OneView
import Testing

struct ImageCanvasScrollNavigationTests {
    @MainActor
    @Test func pageNavigationFollowsTheVerticalScrollOutcome() throws {
        let scrollView = makeScrollView(
            imageSize: CGSize(width: 400, height: 800),
            viewportSize: CGSize(width: 400, height: 400)
        )
        var directions: [NavigationDirection] = []
        scrollView.navigatePagesVertically = { directions.append($0) }
        scrollView.changeMagnification(by: 2)
        let visible = scrollView.documentVisibleRect
        scrollView.contentView.scroll(to: CGPoint(
            x: scrollView.contentView.bounds.minX,
            y: scrollView.imagePointSize.height - visible.height
        ))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let maximumOrigin = scrollView.contentView.bounds.origin

        let viewportRoute = try scrollView.routeScrollGesture(#require(preciseScrollEvent(
            horizontalDelta: 0,
            verticalDelta: 60
        )))

        #expect(viewportRoute == .viewport)
        #expect(directions.isEmpty)

        scrollView.contentView.scroll(to: CGPoint(x: maximumOrigin.x, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let navigationRoute = try scrollView.routeScrollGesture(#require(preciseScrollEvent(
            horizontalDelta: 0,
            verticalDelta: 60
        )))

        #expect(navigationRoute == .navigate(.vertical(.next)))
    }

    @MainActor
    @Test func fileNavigationFollowsTheHorizontalScrollOutcome() throws {
        let scrollView = makeScrollView(
            imageSize: CGSize(width: 800, height: 400),
            viewportSize: CGSize(width: 400, height: 400)
        )
        var directions: [NavigationDirection] = []
        scrollView.navigateHorizontally = { directions.append($0) }
        scrollView.changeMagnification(by: 2)
        let visible = scrollView.documentVisibleRect
        scrollView.contentView.scroll(to: CGPoint(
            x: scrollView.imagePointSize.width - visible.width,
            y: scrollView.contentView.bounds.minY
        ))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let maximumOrigin = scrollView.contentView.bounds.origin

        let viewportRoute = try scrollView.routeScrollGesture(#require(preciseScrollEvent(
            horizontalDelta: 60,
            verticalDelta: 0
        )))

        #expect(viewportRoute == .viewport)
        #expect(directions.isEmpty)

        scrollView.contentView.scroll(to: CGPoint(x: 0, y: maximumOrigin.y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let navigationRoute = try scrollView.routeScrollGesture(#require(preciseScrollEvent(
            horizontalDelta: 60,
            verticalDelta: 0
        )))

        #expect(navigationRoute == .navigate(.horizontal(.next)))
    }

    @MainActor
    @Test func navigationAtAnEdgeRestoresCrossAxisTrackpadNoise() throws {
        let scrollView = makeScrollView(
            imageSize: CGSize(width: 800, height: 800),
            viewportSize: CGSize(width: 400, height: 400)
        )
        scrollView.changeMagnification(by: 2)
        scrollView.contentView.scroll(to: CGPoint(x: 0, y: 300))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let origin = scrollView.contentView.bounds.origin
        var directions: [NavigationDirection] = []
        scrollView.navigateHorizontally = { directions.append($0) }

        let route = try scrollView.routeScrollGesture(#require(preciseScrollEvent(
            horizontalDelta: 60,
            verticalDelta: 4
        )))

        #expect(scrollView.contentView.bounds.origin == origin)
        #expect(route == .navigate(.horizontal(.next)))
    }

    @MainActor
    @Test func replacementCanvasRejectsMomentumFromThePreviousFile() throws {
        let replacement = makeScrollView(
            imageSize: CGSize(width: 800, height: 400),
            viewportSize: CGSize(width: 400, height: 400)
        )
        replacement.changeMagnification(by: 2)
        let origin = replacement.contentView.bounds.origin

        let route = try replacement.routeScrollGesture(#require(preciseScrollEvent(
            horizontalDelta: 80,
            verticalDelta: 0,
            momentum: .begin
        )))

        #expect(route == .suppress)
        #expect(replacement.contentView.bounds.origin == origin)
    }

    @MainActor
    @Test func fittedCanvasRecoversLongHorizontalSwipeAfterNoisyFirstPacket() throws {
        let scrollView = makeScrollView(
            imageSize: CGSize(width: 800, height: 400),
            viewportSize: CGSize(width: 400, height: 400)
        )
        var directions: [NavigationDirection] = []
        scrollView.navigateHorizontally = { directions.append($0) }

        try scrollView.scrollWheel(with: #require(preciseScrollEvent(
            horizontalDelta: 1,
            verticalDelta: 2,
            phase: .began
        )))
        try scrollView.scrollWheel(with: #require(preciseScrollEvent(
            horizontalDelta: 80,
            verticalDelta: 0,
            phase: .changed
        )))

        #expect(directions == [.next])
    }

    @MainActor
    @Test func zoomedCanvasNavigatesAfterAFullDragBeyondItsReachedEdge() throws {
        let scrollView = makeScrollView(
            imageSize: CGSize(width: 800, height: 400),
            viewportSize: CGSize(width: 400, height: 400)
        )
        scrollView.changeMagnification(by: 2)
        scrollView.contentView.scroll(to: CGPoint(x: 200, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        var directions: [NavigationDirection] = []
        scrollView.navigateHorizontally = { directions.append($0) }

        let pan = try scrollView.routeScrollGesture(#require(preciseScrollEvent(
            horizontalDelta: 20,
            verticalDelta: 0,
            phase: .began
        )))
        scrollView.contentView.scroll(to: CGPoint(x: 0, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let edge = try scrollView.routeScrollGesture(#require(preciseScrollEvent(
            horizontalDelta: 47,
            verticalDelta: 0,
            phase: .changed
        )))
        let threshold = try scrollView.routeScrollGesture(#require(preciseScrollEvent(
            horizontalDelta: 1,
            verticalDelta: 0,
            phase: .changed
        )))

        #expect(pan == .viewport)
        #expect(edge == .suppress)
        #expect(threshold == .navigate(.horizontal(.next)))
    }

    @MainActor
    private func makeScrollView(
        imageSize: CGSize,
        viewportSize: CGSize
    ) -> ImageCanvasScrollView {
        let scrollView = ImageCanvasScrollView(frame: CGRect(origin: .zero, size: viewportSize))
        scrollView.documentView = CanvasImageView(frame: CGRect(origin: .zero, size: imageSize))
        scrollView.imagePointSize = imageSize
        scrollView.layoutSubtreeIfNeeded()
        scrollView.fitImage()
        return scrollView
    }

    private func preciseScrollEvent(
        horizontalDelta: Int32,
        verticalDelta: Int32,
        phase: CGScrollPhase? = nil,
        momentum: CGMomentumScrollPhase? = nil
    ) -> NSEvent? {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: verticalDelta,
            wheel2: horizontalDelta,
            wheel3: 0
        ) else { return nil }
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
        return NSEvent(cgEvent: event)
    }
}
