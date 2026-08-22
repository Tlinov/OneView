import AppKit
import Foundation
@preconcurrency import QuickLookUI

@MainActor
final class SystemPreviewController {
    private(set) var url: URL
    let sourceGeometry: ImageSourceGeometry
    let canvasView: SystemPreviewCanvasView

    private var isPrepared = false
    private var isInvalidated = false

    init(
        url: URL,
        autoplay: Bool,
        sourceGeometry: ImageSourceGeometry = .inferredPoints(CGSize(width: 900, height: 600))
    ) {
        self.url = url.standardizedFileURL
        self.sourceGeometry = sourceGeometry
        canvasView = SystemPreviewCanvasView(
            url: self.url,
            autostarts: autoplay
        )
        canvasView.frame.size = sourceGeometry.size
    }

    func prepare() async throws {
        guard !isPrepared else { return }
        guard !isInvalidated else { throw CancellationError() }
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "PrepareSurface",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("PrepareSurface", interval) }

        canvasView.beginLoading()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(4))
        while clock.now < deadline {
            try Task.checkCancellation()
            guard !isInvalidated else { throw CancellationError() }
            canvasView.layoutSubtreeIfNeeded()
            if canvasView.hasDrawableFrame {
                let frameInterval = signposter.beginInterval(
                    "FirstExactFrame",
                    id: signposter.makeSignpostID()
                )
                signposter.endInterval("FirstExactFrame", frameInterval)
                isPrepared = true
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw PresentationPreparationError.timedOut
    }

    func move(to url: URL) {
        self.url = url.standardizedFileURL
        canvasView.assetURL = self.url
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        canvasView.invalidate()
    }
}

@MainActor
final class SystemPreviewCanvasView: NSView {
    let previewView: ImagenQuickLookView
    var assetURL: URL

    private let autostarts: Bool
    private var hasStartedLoading = false

    init(url: URL, autostarts: Bool) {
        assetURL = url
        self.autostarts = autostarts
        previewView = ImagenQuickLookView(frame: .zero, style: .normal)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        previewView.shouldCloseWithWindow = false
        previewView.autostarts = autostarts
        addSubview(previewView)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool {
        true
    }

    override func layout() {
        super.layout()
        previewView.frame = bounds
    }

    func beginLoading() {
        guard !hasStartedLoading else { return }
        hasStartedLoading = true
        previewView.autostarts = autostarts
        previewView.previewItem = assetURL as NSURL
    }

    var hasDrawableFrame: Bool {
        guard hasStartedLoading, bounds.width > 0, bounds.height > 0 else { return false }
        previewView.displayIfNeeded()
        guard !previewView.subviews.isEmpty,
              let representation = bitmapImageRepForCachingDisplay(in: bounds)
        else { return false }
        cacheDisplay(in: bounds, to: representation)
        return representation.pixelsWide > 0 && representation.pixelsHigh > 0
    }

    func invalidate() {
        previewView.close()
        removeFromSuperview()
    }
}

final class ImagenQuickLookView: QLPreviewView {
    override func scrollWheel(with event: NSEvent) {
        let horizontalIntent = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        guard horizontalIntent, let outerScrollView else {
            super.scrollWheel(with: event)
            return
        }
        outerScrollView.scrollWheel(with: event)
    }

    private var outerScrollView: ImageCanvasScrollView? {
        var candidate = superview
        while let view = candidate {
            if let scrollView = view as? ImageCanvasScrollView { return scrollView }
            candidate = view.superview
        }
        return nil
    }
}
