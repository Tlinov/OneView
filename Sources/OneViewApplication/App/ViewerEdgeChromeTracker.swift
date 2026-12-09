import AppKit
import Combine

/// Tracks pointer proximity to the window's edges (including background windows
/// when visible under the cursor) and native menu tracking so chrome reveals
/// seamlessly without overlapping content at rest.
@MainActor
final class ViewerEdgeChromeTracker {
    private static let topEnterInset: CGFloat = 48
    private static let topHoldInset: CGFloat = 64
    private static let bottomEnterInset: CGFloat = 64
    private static let bottomHoldInset: CGFloat = 84
    private static let leadingEnterInset: CGFloat = 34
    private static let leadingHoldInset: CGFloat = 212
    private static let leadingEnterDelay: Duration = .milliseconds(65)
    private static let backgroundEnterDelay: Duration = .milliseconds(80)
    private static let exitDelay: Duration = .milliseconds(210)

    private weak var window: NSWindow?
    private weak var viewer: ViewerModel?
    private weak var trackedView: NSView?
    private let trackingTarget: EdgeTrackingTarget
    private var trackingArea: NSTrackingArea?
    private var localEventMonitor: Any?
    private var observations = Set<AnyCancellable>()
    private var publishedZones: Set<ViewerChromeEdgeZone> = []
    private var suppressedZones: Set<ViewerChromeEdgeZone> = []
    private var pendingZones: Set<ViewerChromeEdgeZone>?
    private var transitionTask: Task<Void, Never>?
    private var isInvalidated = false

    init(window: NSWindow, viewer: ViewerModel) {
        self.window = window
        self.viewer = viewer
        trackingTarget = EdgeTrackingTarget()
        trackingTarget.onMouseEvent = { [weak self] event in
            self?.handleMouseEvent(event)
        }
        trackingTarget.onMouseExit = { [weak self] in
            self?.handlePointerExit()
        }
        viewer.chromeHoverDidSuppress = { [weak self] in
            self?.suppressHoverUntilPointerLeaves()
        }
        installTrackingArea(on: window)
        installLocalMonitor()
        observeLifecycleNotifications(for: window)
    }

    isolated deinit {
        invalidate()
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        transitionTask?.cancel()
        transitionTask = nil
        pendingZones = nil
        observations.removeAll()
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
        if let trackingArea, let trackedView {
            trackedView.removeTrackingArea(trackingArea)
        }
        trackingArea = nil
        trackedView = nil
        trackingTarget.onMouseEvent = nil
        trackingTarget.onMouseExit = nil
        viewer?.chromeHoverDidSuppress = nil
    }

    static func zones(
        for pointInContent: CGPoint,
        in bounds: CGRect,
        current: Set<ViewerChromeEdgeZone>,
        hasBottom: Bool,
        hasLeading: Bool
    ) -> Set<ViewerChromeEdgeZone> {
        guard bounds.width > 0, bounds.height > 0, bounds.contains(pointInContent) else {
            return []
        }
        let fromTop = bounds.maxY - pointInContent.y
        let fromBottom = pointInContent.y - bounds.minY
        let fromLeading = pointInContent.x - bounds.minX

        var active: Set<ViewerChromeEdgeZone> = []
        let topLimit = current.contains(.top) ? topHoldInset : topEnterInset
        if fromTop <= topLimit {
            active.insert(.top)
        }
        if hasBottom {
            let bottomLimit = current.contains(.bottom) ? bottomHoldInset : bottomEnterInset
            if fromBottom <= bottomLimit {
                active.insert(.bottom)
            }
        }
        if hasLeading {
            let leadingLimit = current.contains(.leading) ? leadingHoldInset : leadingEnterInset
            let clearsTopCorner = current.contains(.leading) || fromTop > topEnterInset
            if fromLeading <= leadingLimit, clearsTopCorner {
                active.insert(.leading)
            }
        }
        return active
    }
}

private extension ViewerEdgeChromeTracker {
    func installTrackingArea(on window: NSWindow) {
        guard let contentView = window.contentView else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: trackingTarget,
            userInfo: nil
        )
        contentView.addTrackingArea(area)
        trackedView = contentView
        trackingArea = area
    }

    func installLocalMonitor() {
        localEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged, .mouseExited]
        ) { [weak self] event in
            self?.handleMouseEvent(event)
            return event
        }
    }

    func observeLifecycleNotifications(for window: NSWindow) {
        NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)
            .sink { [weak self] _ in self?.handleMenuDidBeginTracking() }
            .store(in: &observations)

        NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)
            .sink { [weak self] _ in self?.handleMenuDidEndTracking() }
            .store(in: &observations)

        NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: window)
            .sink { [weak self] _ in self?.reevaluateCurrentPointer() }
            .store(in: &observations)

        for name in [NSWindow.didMiniaturizeNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.publisher(for: name, object: window)
                .sink { [weak self] _ in self?.clearHoverImmediately() }
                .store(in: &observations)
        }
    }

    func handleMouseEvent(_ event: NSEvent) {
        guard !isInvalidated else { return }
        if event.type == .mouseExited {
            reevaluateCurrentPointer()
            return
        }
        let isDragging = event.type == .leftMouseDragged || NSEvent.pressedMouseButtons != 0
        evaluatePointer(at: NSEvent.mouseLocation, isDragging: isDragging)
    }

    func handlePointerExit() {
        guard !isInvalidated else { return }
        evaluatePointer(at: NSEvent.mouseLocation, isDragging: NSEvent.pressedMouseButtons != 0)
    }

    func reevaluateCurrentPointer() {
        guard !isInvalidated else { return }
        evaluatePointer(at: NSEvent.mouseLocation, isDragging: NSEvent.pressedMouseButtons != 0)
    }

    func handleMenuDidBeginTracking() {
        guard !isInvalidated, let window, let viewer, window.isVisible else { return }
        let pointerOverWindow = isWindowDirectlyUnder(screenPoint: NSEvent.mouseLocation, window: window)
        if window.isKeyWindow || viewer.showsTopHeader || pointerOverWindow {
            viewer.setTopChromeHold(.fileMenu, active: true)
        }
    }

    func handleMenuDidEndTracking() {
        guard !isInvalidated, let viewer else { return }
        viewer.setTopChromeHold(.fileMenu, active: false)
        reevaluateCurrentPointer()
    }

    func suppressHoverUntilPointerLeaves() {
        transitionTask?.cancel()
        transitionTask = nil
        pendingZones = nil
        publishedZones = []
        suppressedZones = rawZones(at: NSEvent.mouseLocation, current: [.top, .bottom, .leading])
    }

    func clearHoverImmediately() {
        transitionTask?.cancel()
        transitionTask = nil
        pendingZones = nil
        suppressedZones = []
        applyHoveredZones([])
    }

    func evaluatePointer(at screenPoint: CGPoint, isDragging: Bool) {
        guard let window, let viewer, window.isVisible, !window.isMiniaturized else {
            clearHoverImmediately()
            return
        }
        publishedZones.formIntersection(viewer.chromeState.hoveredZones)
        guard isWindowDirectlyUnder(screenPoint: screenPoint, window: window) else {
            suppressedZones = []
            scheduleTransition(to: [], delay: Self.exitDelay)
            return
        }

        let referenceZones = publishedZones.union(pendingZones ?? [])
        let detectedZones = rawZones(at: screenPoint, current: referenceZones)
        suppressedZones.formIntersection(detectedZones)
        var targetZones = detectedZones.subtracting(suppressedZones)
        if isDragging {
            targetZones.formIntersection(publishedZones)
        }

        let addedZones = targetZones.subtracting(publishedZones)
        if !addedZones.isEmpty {
            if !window.isKeyWindow {
                scheduleTransition(to: targetZones, delay: Self.backgroundEnterDelay)
            } else if addedZones == [.leading] {
                scheduleTransition(to: targetZones, delay: Self.leadingEnterDelay)
            } else {
                applyHoveredZones(targetZones)
            }
        } else if targetZones != publishedZones {
            scheduleTransition(to: targetZones, delay: Self.exitDelay)
        } else {
            transitionTask?.cancel()
            transitionTask = nil
            pendingZones = nil
        }
    }

    func scheduleTransition(to targetZones: Set<ViewerChromeEdgeZone>, delay: Duration) {
        if pendingZones == targetZones, transitionTask != nil { return }
        transitionTask?.cancel()
        pendingZones = targetZones
        transitionTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, !isInvalidated else { return }
            transitionTask = nil
            pendingZones = nil
            applyHoveredZones(targetZones)
        }
    }

    func applyHoveredZones(_ zones: Set<ViewerChromeEdgeZone>) {
        transitionTask?.cancel()
        transitionTask = nil
        pendingZones = nil
        publishedZones = zones
        viewer?.setHoveredChromeZones(zones)
    }

    func rawZones(
        at screenPoint: CGPoint,
        current: Set<ViewerChromeEdgeZone>
    ) -> Set<ViewerChromeEdgeZone> {
        guard let window, let contentView = window.contentView, let viewer else { return [] }
        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        let localPoint = contentView.convert(windowPoint, from: nil)
        return Self.zones(
            for: localPoint,
            in: contentView.bounds,
            current: current,
            hasBottom: viewer.hasBottomPlaybackChrome,
            hasLeading: viewer.hasLeadingPageRailChrome
        )
    }

    func isWindowDirectlyUnder(screenPoint: CGPoint, window: NSWindow) -> Bool {
        let topNumber = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
        return topNumber == window.windowNumber
    }
}

@MainActor
private final class EdgeTrackingTarget: NSResponder {
    var onMouseEvent: (@MainActor (NSEvent) -> Void)?
    var onMouseExit: (@MainActor () -> Void)?

    override func mouseEntered(with event: NSEvent) {
        onMouseEvent?(event)
    }

    override func mouseMoved(with event: NSEvent) {
        onMouseEvent?(event)
    }

    override func mouseExited(with _: NSEvent) {
        onMouseExit?()
    }
}
