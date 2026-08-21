import AppKit
@testable import Imagen
import Testing

struct ImageCanvasPanTests {
    @MainActor
    @Test func pointerPanHasTheSameScreenDisplacementAtEveryMagnification() {
        for magnification: CGFloat in [1, 4, 8] {
            let scrollView = makePointerCanvas(magnification: magnification)
            let origin = scrollView.contentView.bounds.origin

            scrollView.beginPointerPan(at: CGPoint(x: 100, y: 100))
            scrollView.updatePointerPan(to: CGPoint(x: 120, y: 110))
            scrollView.endPointerPan()

            let destination = scrollView.contentView.bounds.origin
            #expect(abs((destination.x - origin.x) * magnification + 20) < 0.001)
            #expect(abs((destination.y - origin.y) * magnification - 10) < 0.001)
        }
    }

    @MainActor
    @Test func pointerPanNeverExposesSpaceOutsideTheDocument() {
        let scrollView = makePointerCanvas(magnification: 4)
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)

        scrollView.beginPointerPan(at: CGPoint(x: 100, y: 100))
        scrollView.updatePointerPan(to: CGPoint(x: 200, y: 0))
        scrollView.endPointerPan()

        #expect(scrollView.contentView.bounds.minX >= 0)
        #expect(scrollView.contentView.bounds.minY >= 0)

        var maximumBounds = scrollView.contentView.bounds
        maximumBounds.origin = CGPoint(
            x: scrollView.imagePointSize.width - maximumBounds.width,
            y: scrollView.imagePointSize.height - maximumBounds.height
        )
        scrollView.contentView.scroll(to: maximumBounds.origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let maximumOrigin = scrollView.contentView.bounds.origin

        scrollView.beginPointerPan(at: CGPoint(x: 100, y: 100))
        scrollView.updatePointerPan(to: CGPoint(x: 0, y: 200))
        scrollView.endPointerPan()

        #expect(scrollView.contentView.bounds.origin == maximumOrigin)
    }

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

        #expect(viewportRoute == .native(.viewport))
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

        #expect(viewportRoute == .native(.viewport))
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
    private func makePointerCanvas(magnification: CGFloat) -> ImageCanvasScrollView {
        let scrollView = makeScrollView(
            imageSize: CGSize(width: 1600, height: 1600),
            viewportSize: CGSize(width: 200, height: 200)
        )
        scrollView.changeMagnification(by: magnification / scrollView.magnification)
        return scrollView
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
        verticalDelta: Int32
    ) -> NSEvent? {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: verticalDelta,
            wheel2: horizontalDelta,
            wheel3: 0
        ) else { return nil }
        return NSEvent(cgEvent: event)
    }
}
