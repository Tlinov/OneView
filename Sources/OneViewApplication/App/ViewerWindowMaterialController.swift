import AppKit

/// Owns the viewer's one Liquid Glass surface and its stable full-screen backdrop.
/// A dedicated full-screen Space replaces the desktop with its own transition
/// backdrop, so the semantic full-screen material is present before that begins.
@MainActor
final class ViewerWindowMaterialController {
    enum Phase: Equatable {
        case windowed
        case enteringFullScreen
        case fullScreen
        case exitingFullScreen
    }

    let contentView: NSView
    let glassView: NSGlassEffectView
    let fullScreenBackdrop: NSVisualEffectView
    private(set) var phase: Phase = .windowed

    init(size: CGSize) {
        contentView = NSView(frame: CGRect(origin: .zero, size: size))

        fullScreenBackdrop = NSVisualEffectView(frame: contentView.bounds)
        fullScreenBackdrop.autoresizingMask = [.width, .height]
        fullScreenBackdrop.material = .fullScreenUI
        fullScreenBackdrop.blendingMode = .withinWindow
        fullScreenBackdrop.state = .active
        fullScreenBackdrop.isHidden = true
        contentView.addSubview(fullScreenBackdrop)

        glassView = NSGlassEffectView(frame: contentView.bounds)
        glassView.autoresizingMask = [.width, .height]
        glassView.style = .regular
        glassView.contentView = contentView
    }

    func willEnterFullScreen() {
        phase = .enteringFullScreen
        setFullScreenBackdropVisible(true)
    }

    func didEnterFullScreen() {
        phase = .fullScreen
        setFullScreenBackdropVisible(true)
    }

    func willExitFullScreen() {
        phase = .exitingFullScreen
        setFullScreenBackdropVisible(true)
    }

    func didExitFullScreen() {
        phase = .windowed
        setFullScreenBackdropVisible(false)
    }

    func didFailToEnterFullScreen() {
        phase = .windowed
        setFullScreenBackdropVisible(false)
    }

    func didFailToExitFullScreen() {
        phase = .fullScreen
        setFullScreenBackdropVisible(true)
    }

    private func setFullScreenBackdropVisible(_ isVisible: Bool) {
        fullScreenBackdrop.isHidden = !isVisible
        contentView.layoutSubtreeIfNeeded()
        glassView.window?.displayIfNeeded()
    }
}
