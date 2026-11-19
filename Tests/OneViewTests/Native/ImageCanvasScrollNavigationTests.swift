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

        let viewportRoute = try scrollView.routeScrollGesture(#require(scrollEvent(
            horizontalDelta: 0,
            verticalDelta: 60
        )))

        #expect(viewportRoute == .viewport)
        #expect(directions.isEmpty)

        scrollView.contentView.scroll(to: CGPoint(x: maximumOrigin.x, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let navigationRoute = try scrollView.routeScrollGesture(#require(scrollEvent(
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

        let viewportRoute = try scrollView.routeScrollGesture(#require(scrollEvent(
            horizontalDelta: 60,
            verticalDelta: 0
        )))

        #expect(viewportRoute == .viewport)
        #expect(directions.isEmpty)

        scrollView.contentView.scroll(to: CGPoint(x: 0, y: maximumOrigin.y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let navigationRoute = try scrollView.routeScrollGesture(#require(scrollEvent(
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

        let route = try scrollView.routeScrollGesture(#require(scrollEvent(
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

        let route = try replacement.routeScrollGesture(#require(scrollEvent(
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

        try scrollView.scrollWheel(with: #require(scrollEvent(
            horizontalDelta: 1,
            verticalDelta: 2,
            phase: .began
        )))
        try scrollView.scrollWheel(with: #require(scrollEvent(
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

        let pan = try scrollView.routeScrollGesture(#require(scrollEvent(
            horizontalDelta: 20,
            verticalDelta: 0,
            phase: .began
        )))
        scrollView.contentView.scroll(to: CGPoint(x: 0, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let edge = try scrollView.routeScrollGesture(#require(scrollEvent(
            horizontalDelta: 47,
            verticalDelta: 0,
            phase: .changed
        )))
        let threshold = try scrollView.routeScrollGesture(#require(scrollEvent(
            horizontalDelta: 1,
            verticalDelta: 0,
            phase: .changed
        )))

        #expect(pan == .viewport)
        #expect(edge == .suppress)
        #expect(threshold == .navigate(.horizontal(.next)))
    }

    @MainActor
    @Test func commandWheelZoomsBothWaysAndLeavesOrdinaryWheelNavigationAvailable() throws {
        let size = CGSize(width: 400, height: 400)
        let view = makeScrollView(imageSize: size, viewportSize: size)
        var pages: [NavigationDirection] = []
        view.navigatePagesVertically = { pages.append($0) }
        let start = view.presentationMagnification
        for units in [CGScrollEventUnit.line, .pixel] {
            let delta: Int32 = units == .line ? 1 : 24
            try view.scrollWheel(with: #require(scrollEvent(
                horizontalDelta: 0, verticalDelta: delta, units: units, flags: .maskCommand
            )))
            #expect(view.presentationMagnification > start)
            try view.scrollWheel(with: #require(scrollEvent(
                horizontalDelta: 0, verticalDelta: -delta, units: units, flags: .maskCommand
            )))
            #expect(abs(view.presentationMagnification - start) < 0.001)
        }
        #expect(pages.isEmpty)
        try view.scrollWheel(with: #require(scrollEvent(
            horizontalDelta: 0, verticalDelta: 1, units: .line
        )))
        #expect(pages == [.next])
    }

    @MainActor
    @Test func releasingCommandMidGestureDoesNotPanOrNavigateWithTheTail() throws {
        let size = CGSize(width: 400, height: 400)
        let view = makeScrollView(imageSize: size, viewportSize: size)
        var files: [NavigationDirection] = []
        view.navigateHorizontally = { files.append($0) }
        try view.scrollWheel(with: #require(scrollEvent(
            horizontalDelta: 0, verticalDelta: 20, phase: .began, flags: .maskCommand
        )))
        let zoom = view.presentationMagnification
        let origin = view.contentView.bounds.origin
        try view.scrollWheel(with: #require(scrollEvent(
            horizontalDelta: 120, verticalDelta: 0, phase: .changed
        )))
        try view.scrollWheel(with: #require(scrollEvent(
            horizontalDelta: 0, verticalDelta: 0, phase: .ended
        )))
        try view.scrollWheel(with: #require(scrollEvent(
            horizontalDelta: 80, verticalDelta: 40, momentum: .begin
        )))
        try view.scrollWheel(with: #require(scrollEvent(
            horizontalDelta: 0, verticalDelta: 0, momentum: .end
        )))
        #expect(files.isEmpty)
        #expect(view.presentationMagnification == zoom)
        #expect(view.contentView.bounds.origin == origin)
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

    private func scrollEvent(
        horizontalDelta: Int32,
        verticalDelta: Int32,
        phase: CGScrollPhase? = nil,
        momentum: CGMomentumScrollPhase? = nil,
        units: CGScrollEventUnit = .pixel,
        flags: CGEventFlags = []
    ) -> NSEvent? {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: units,
            wheelCount: 2,
            wheel1: verticalDelta,
            wheel2: horizontalDelta,
            wheel3: 0
        ) else { return nil }
        event.flags = flags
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
