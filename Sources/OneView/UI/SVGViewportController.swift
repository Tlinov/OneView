import AppKit
@preconcurrency import WebKit

/// Owns the WebKit half of SVG zoom. AppKit owns window, canvas, and camera
/// geometry; this controller synchronously applies the same target to WebKit.
/// A completed gesture has no asynchronous refinement or bitmap fallback.
@MainActor
final class SVGViewportController {
    enum Phase: Equatable {
        case preparing
        case stable
        case interacting
        case recovering
    }

    private weak var webView: WKWebView?
    private var isInvalidated = false

    private(set) var phase: Phase = .preparing
    private(set) var intendedMagnification: CGFloat = 1
    private(set) var committedMagnification: CGFloat = 1

    init(webView: WKWebView) {
        self.webView = webView
    }

    func presentationDidBecomeReady() {
        guard !isInvalidated, let webView else { return }
        if phase == .recovering {
            webView.setMagnification(intendedMagnification, centeredAt: .zero)
        } else {
            intendedMagnification = webView.magnification
        }
        committedMagnification = intendedMagnification
        phase = .stable
    }

    func beginMagnification() {
        guard !isInvalidated, phase != .preparing, phase != .recovering else { return }
        phase = .interacting
    }

    func apply(_ magnification: CGFloat, centeredAt _: CGPoint) {
        guard magnification.isFinite, magnification > 0, !isInvalidated else { return }
        intendedMagnification = magnification
        guard phase != .preparing, phase != .recovering, let webView else { return }
        // The outer canvas is the camera owner. Giving the same anchor to
        // WebKit would create a second, independently rounded scroll owner.
        webView.setMagnification(magnification, centeredAt: .zero)
    }

    func endMagnification() {
        guard !isInvalidated, phase != .preparing, phase != .recovering else { return }
        committedMagnification = intendedMagnification
        phase = .stable
    }

    func beginExternalRecovery() {
        guard !isInvalidated else { return }
        phase = .recovering
    }

    func invalidate() {
        isInvalidated = true
    }
}
