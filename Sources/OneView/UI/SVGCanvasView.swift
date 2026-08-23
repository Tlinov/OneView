import AppKit
@preconcurrency import WebKit

final class SVGCanvasView: NSView {
    let inputSurface = CanvasImageView()
    var windowTargetChanged: (Bool) -> Void = { _ in }
    weak var viewportTransaction: SVGViewportTransaction?

    private let webView: WKWebView

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true
        webView.frame = bounds
        webView.autoresizingMask = [.width, .height]
        addSubview(webView)
        inputSurface.setAccessibilityRole(.image)
        inputSurface.frame = bounds
        inputSurface.autoresizingMask = [.width, .height]
        addSubview(inputSurface)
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
        webView.frame = bounds
        inputSurface.frame = bounds
        viewportTransaction?.synchronizeTransitionViewFrame()
    }

    var hasMagnificationTransitionBuffer: Bool {
        viewportTransaction?.hasTransitionBuffer == true
            || viewportTransaction?.hasRecoveryCover == true
    }

    var hasMagnificationRecoveryCover: Bool {
        viewportTransaction?.hasRecoveryCover == true
    }

    var lastZoomRefinementUsedBuffer: Bool {
        viewportTransaction?.lastRefinementUsedBuffer == true
    }
}

final class OneViewSVGWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        guard let outerScrollView = enclosingImageCanvasScrollView else {
            super.scrollWheel(with: event)
            return
        }
        outerScrollView.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        guard let outerScrollView = enclosingImageCanvasScrollView else {
            super.magnify(with: event)
            return
        }
        outerScrollView.magnify(with: event)
    }
}

extension SVGCanvasView: ImageCanvasWindowTargetResponding {
    func imageCanvasWindowTargetDidChange(isActive: Bool) {
        windowTargetChanged(isActive)
    }
}

extension SVGCanvasView: ImageCanvasDocumentScaling {
    func imageCanvasSetMagnification(_ magnification: CGFloat, centeredAt point: CGPoint) {
        guard magnification.isFinite, magnification > 0 else { return }
        if let viewportTransaction {
            viewportTransaction.setImmediately(magnification, centeredAt: point)
        } else {
            webView.setMagnification(magnification, centeredAt: point)
        }
    }

    var renderingMagnification: CGFloat {
        webView.magnification
    }
}

extension SVGCanvasView: ImageCanvasDeferredDocumentScaling {
    var imageCanvasLayoutMagnification: CGFloat {
        viewportTransaction?.layoutMagnification ?? webView.magnification
    }

    var imageCanvasNeedsMagnificationRefinement: Bool {
        viewportTransaction?.needsRefinement == true
    }

    func imageCanvasRefineMagnification(
        _ magnification: CGFloat,
        applyGeometry: @escaping @MainActor (CGFloat) -> CGPoint?,
        completion: @escaping @MainActor (SVGViewportTransaction.Outcome) -> Void
    ) {
        guard let viewportTransaction else {
            if let point = applyGeometry(magnification) {
                webView.setMagnification(magnification, centeredAt: point)
                completion(.committed(magnification: magnification))
            } else {
                completion(.failed(magnification: webView.magnification))
            }
            return
        }
        viewportTransaction.refine(
            to: magnification,
            applyGeometry: applyGeometry,
            completion: completion
        )
    }
}
