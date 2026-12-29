import AppKit

/// Owns the current native frame until the same document needs a browser.
/// Resizes render from the display list again, never from an enlarged bitmap.
@MainActor
final class SVGVectorSurface {
    private struct Target: Equatable {
        let size: CGSize
        let backing: CGFloat
        let zoom: CGFloat

        @MainActor init(_ canvas: SVGCanvasView) {
            size = canvas.bounds.size
            backing = canvas.window?.backingScaleFactor ?? 1
            zoom = canvas.intendedMagnification
        }
    }

    private let source: SVGVectorSource
    private let budget: PresentationMemoryBudget
    private var opening: SVGOpeningRequest.Result?
    private let imageView = NSView()
    private var displayed: Target?
    private var worker: SharedPresentationWork<Bool>?
    private var refresh: Task<Void, Never>?
    private(set) var image: CGImage?
    private(set) var enabled = true
    var requestDocument: (@MainActor () async throws -> Void)?

    init(
        source: SVGVectorSource, budget: PresentationMemoryBudget, opening: SVGOpeningRequest.Result? = nil
    ) {
        self.opening = opening
        self.source = source
        self.budget = budget
        // Host the accepted CGImage directly. AppKit does not need to
        // redraw an NSImage into a second backing store at every switch.
        imageView.layer = CALayer()
        imageView.wantsLayer = true
        imageView.layer?.contentsGravity = .resize
        imageView.setAccessibilityHidden(true)
    }

    func prepare(in canvas: SVGCanvasView) async throws -> Bool {
        try Task.checkCancellation()
        while enabled {
            if displayed == Target(canvas) { return true }
            let current: SharedPresentationWork<Bool>
            if let worker, !worker.isCancelled {
                current = worker
            } else {
                current = SharedPresentationWork { [weak self, weak canvas] in
                    guard let self, let canvas else { throw CancellationError() }
                    return try await draw(in: canvas)
                }
                worker = current
            }
            defer { if worker === current { worker = nil } }
            guard try await current.value() else { return false }
            try Task.checkCancellation()
            // The camera can change after the worker finishes, before we resume.
        }
        return false
    }

    private func draw(in canvas: SVGCanvasView) async throws -> Bool {
        let target = Target(canvas)
        let frame: CGImage?
        let initial = opening
        opening = nil
        if let initial, target.size == source.size, target.zoom == 1, target.backing == initial.backing {
            frame = initial.image
        } else {
            do {
                frame = try await source.render(
                    size: target.size, backing: target.backing, magnification: target.zoom, budget: budget
                )
            } catch PresentationMemoryError.transientLimitExceeded {
                return false
            }
        }
        try Task.checkCancellation()
        guard enabled else { return false }
        guard target == Target(canvas) else { return true }
        guard let frame else { return false }
        let size = CGSize(
            width: CGFloat(frame.width) / target.backing, height: CGFloat(frame.height) / target.backing
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        imageView.layer?.contentsScale = target.backing
        imageView.layer?.contents = frame
        imageView.frame = CGRect(origin: .zero, size: size)
        if imageView.superview == nil {
            canvas.addSubview(imageView, positioned: .below, relativeTo: canvas.inputSurface)
        }
        displayed = target
        image = frame
        return true
    }

    func viewportChanged(in canvas: SVGCanvasView) {
        guard let displayed, !canvas.bounds.isEmpty else { return }
        let target = Target(canvas)
        // Keep the accepted drawing under the same point during a gesture,
        // including the interval until a high-zoom WebKit handoff is proven.
        if displayed.size != target.size || imageView.frame.size != target.size {
            let frameSize = CGSize(
                width: ceil(target.size.width * target.backing) / target.backing,
                height: ceil(target.size.height * target.backing) / target.backing
            )
            if imageView.frame.size != frameSize { imageView.frame.size = frameSize }
        }
        guard enabled, canvas.window != nil, displayed != target, refresh == nil else { return }
        refresh = Task { @MainActor [weak self, weak canvas] in
            guard let self, let canvas else { return }
            defer { refresh = nil }
            do {
                guard enabled, canvas.window != nil else { return }
                if try await !prepare(in: canvas), enabled { try await requestDocument?() }
            } catch is CancellationError {
                // A concurrent DOM request retires the drawing worker as it
                // takes ownership of this same canvas.
                return
            } catch {
                if !Task.isCancelled, requestDocument != nil { canvas.authoredDrawingFailed?(error) }
            }
        }
    }

    func beginDocument() {
        opening = nil
        enabled = false
        worker?.cancel()
        worker = nil
    }

    func restoreIfNeeded(in canvas: SVGCanvasView) {
        guard image != nil, requestDocument != nil else { return }
        enabled = true
        viewportChanged(in: canvas)
    }

    func invalidate() {
        refresh?.cancel()
        refresh = nil
        finishDocument()
    }

    func finishDocument() {
        beginDocument()
        requestDocument = nil
        imageView.removeFromSuperview()
        imageView.layer?.contents = nil
        image = nil
        displayed = nil
    }
}
