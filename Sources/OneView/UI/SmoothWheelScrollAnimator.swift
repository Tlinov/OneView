import AppKit
import QuartzCore

/// Frame-rate-independent exponential glide physics for discrete notched mouse wheels.
/// Trackpads, Magic Mouse and third-party smooth-scroll tools emit precise pixel deltas
/// and pass straight through to native AppKit/WebKit momentum untouched.
package struct SmoothWheelScrollPhysics {
    /// Continuous-time decay rate (s⁻¹). τ ≈ 91 ms gives an immediate first-frame
    /// response (~9% at 120 Hz, 67% in 100 ms) and a silky ~300 ms deceleration tail.
    package static let decayRate: CGFloat = 11.0
    package static let pointsPerDiscreteLine: CGFloat = 22.0
    package static let maximumSingleImpulsePoints: CGFloat = 420.0
    package static let minimumRemainingPoints: CGFloat = 0.15
    private static let minimumDeltaTime: Double = 1.0 / 240.0
    private static let maximumDeltaTime: Double = 1.0 / 20.0

    package private(set) var remainingDelta: CGFloat = 0

    package init() {}

    package var isActive: Bool {
        abs(remainingDelta) > 0
    }

    package struct WheelEventSample {
        package let hasPreciseScrollingDeltas: Bool
        package let phase: NSEvent.Phase
        package let momentumPhase: NSEvent.Phase
        package let modifierFlags: NSEvent.ModifierFlags
        package let scrollingDelta: CGVector

        package init(
            hasPreciseScrollingDeltas: Bool,
            phase: NSEvent.Phase = [],
            momentumPhase: NSEvent.Phase = [],
            modifierFlags: NSEvent.ModifierFlags = [],
            scrollingDelta: CGVector
        ) {
            self.hasPreciseScrollingDeltas = hasPreciseScrollingDeltas
            self.phase = phase
            self.momentumPhase = momentumPhase
            self.modifierFlags = modifierFlags
            self.scrollingDelta = scrollingDelta
        }
    }

    package static func shouldSmooth(_ sample: WheelEventSample, reduceMotion: Bool) -> Bool {
        guard !reduceMotion,
              !sample.hasPreciseScrollingDeltas,
              sample.phase.isEmpty,
              sample.momentumPhase.isEmpty,
              sample.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
              sample.scrollingDelta.dy.isFinite,
              abs(sample.scrollingDelta.dy) > CGFloat.ulpOfOne,
              abs(sample.scrollingDelta.dy) >= abs(sample.scrollingDelta.dx)
        else { return false }
        return true
    }

    package static func shouldSmooth(
        _ event: NSEvent,
        reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    ) -> Bool {
        shouldSmooth(
            WheelEventSample(
                hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas,
                phase: event.phase,
                momentumPhase: event.momentumPhase,
                modifierFlags: event.modifierFlags,
                scrollingDelta: CGVector(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY)
            ),
            reduceMotion: reduceMotion
        )
    }

    package static func verticalDownImpulse(forScrollingDeltaY scrollingDeltaY: CGFloat) -> CGFloat {
        let raw = -scrollingDeltaY * pointsPerDiscreteLine
        return min(max(raw, -maximumSingleImpulsePoints), maximumSingleImpulsePoints)
    }

    package mutating func addImpulse(_ delta: CGFloat) {
        guard delta.isFinite, abs(delta) > CGFloat.ulpOfOne else { return }
        if remainingDelta != 0, (delta > 0) != (remainingDelta > 0) {
            // Reversing wheel direction discards any opposing coast immediately.
            remainingDelta = 0
        }
        remainingDelta += delta
    }

    package mutating func step(deltaTime: Double) -> CGFloat {
        guard isActive else { return 0 }
        let clampedDT = min(max(deltaTime, Self.minimumDeltaTime), Self.maximumDeltaTime)
        if abs(remainingDelta) <= Self.minimumRemainingPoints {
            let finalStep = remainingDelta
            remainingDelta = 0
            return finalStep
        }
        let fraction = 1 - CGFloat(exp(-Double(Self.decayRate) * clampedDT))
        let delta = remainingDelta * fraction
        remainingDelta -= delta
        if abs(remainingDelta) <= Self.minimumRemainingPoints {
            let remainder = remainingDelta
            remainingDelta = 0
            return delta + remainder
        }
        return delta
    }

    package mutating func reset() {
        remainingDelta = 0
    }
}

/// Drives `SmoothWheelScrollPhysics` in lockstep with the display via `CADisplayLink`.
/// Stops the display link immediately at rest or boundary hits for strictly 0% idle CPU.
@MainActor
final class SmoothWheelScrollAnimator: NSObject {
    private weak var hostView: NSView?
    private let applyStep: @MainActor (CGFloat) -> Bool
    private var physics = SmoothWheelScrollPhysics()
    private var displayLink: CADisplayLink?
    private var lastFrameTimestamp: CFTimeInterval?

    init(hostView: NSView, applyStep: @escaping @MainActor (CGFloat) -> Bool) {
        self.hostView = hostView
        self.applyStep = applyStep
        super.init()
    }

    var isRunning: Bool {
        displayLink != nil
    }

    func enqueue(scrollingDeltaY: CGFloat) {
        let impulse = SmoothWheelScrollPhysics.verticalDownImpulse(forScrollingDeltaY: scrollingDeltaY)
        guard abs(impulse) > CGFloat.ulpOfOne else { return }
        let wasIdle = !physics.isActive
        physics.addImpulse(impulse)
        if wasIdle {
            // Apply an immediate first-frame slice so wheel response has zero startup latency.
            let initialPeriod = 1.0 / Double(hostView?.window?.screen?.maximumFramesPerSecond ?? 120)
            let initialStep = physics.step(deltaTime: initialPeriod)
            if abs(initialStep) > CGFloat.ulpOfOne, !applyStep(initialStep) {
                stop()
                return
            }
        }
        if physics.isActive {
            startDisplayLinkIfNeeded()
        } else {
            stop()
        }
    }

    func stop() {
        physics.reset()
        lastFrameTimestamp = nil
        displayLink?.invalidate()
        displayLink = nil
    }

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil, let hostView else { return }
        lastFrameTimestamp = nil
        let link = hostView.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard physics.isActive else {
            stop()
            return
        }
        let defaultPeriod = 1.0 / Double(hostView?.window?.screen?.maximumFramesPerSecond ?? 120)
        let deltaTime = lastFrameTimestamp.map { link.timestamp - $0 } ?? defaultPeriod
        lastFrameTimestamp = link.timestamp
        let delta = physics.step(deltaTime: deltaTime)
        guard abs(delta) > CGFloat.ulpOfOne else {
            stop()
            return
        }
        if !applyStep(delta) || !physics.isActive {
            stop()
        }
    }
}

extension TextDocumentWebView {
    func consumeSmoothDiscreteWheel(_ event: NSEvent) -> Bool {
        guard SmoothWheelScrollPhysics.shouldSmooth(event) else { return false }
        let impulse = SmoothWheelScrollPhysics.verticalDownImpulse(forScrollingDeltaY: event.scrollingDeltaY)
        guard abs(impulse) > CGFloat.ulpOfOne else { return false }
        let clientPoint = cssClientPoint(for: event)
        let delta = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), impulse)
        let clientX = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), clientPoint.x)
        let clientY = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), clientPoint.y)
        isSmoothWheelScrolling = true
        evaluateJavaScript(
            "window.OneViewDocumentBridge?.smoothScrollBy?.(\(delta), \(clientX), \(clientY))"
        ) { _, _ in }
        return true
    }

    func cancelSmoothWheelScroll() {
        guard isSmoothWheelScrolling else { return }
        isSmoothWheelScrolling = false
        evaluateJavaScript("window.OneViewDocumentBridge?.cancelSmoothScroll?.()") { _, _ in }
    }
}
