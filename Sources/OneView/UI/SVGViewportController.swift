import AppKit
@preconcurrency import WebKit

/// Owns the WebKit half of SVG zoom. AppKit owns window, canvas, and camera
/// geometry; this controller applies the same target directly to WebKit and
/// proves the final vector frame without putting a bitmap in the success path.
@MainActor
final class SVGViewportController {
    enum Phase: Equatable {
        case stable
        case interacting
        case settling
        case recovering
    }

    typealias RecoveryRequest = @MainActor () -> Void

    private weak var webView: WKWebView?
    private weak var canvasView: SVGCanvasView?
    private let frameProbe: WebKitFrameProbe
    private let readinessPolicy: SVGReadinessPolicy
    private let readinessClock: PresentationReadinessClock
    private let recoveryRequest: RecoveryRequest
    private var settlementTask: Task<Void, Never>?
    private var recoveryImage: NSImage?
    private var recoveryCoverView: NSImageView?
    private var revision: UInt64 = 0
    private var isInvalidated = false

    /// Cropping preserves exact pixels while bounding one retained BGRA cover
    /// to 16 MiB. Recovery displays the crop at native size without resampling.
    private static let maximumRecoverySnapshotPixelDimension = 2048

    private(set) var phase: Phase = .stable
    private(set) var intendedMagnification: CGFloat = 1
    private(set) var committedMagnification: CGFloat = 1

    init(
        webView: WKWebView,
        canvasView: SVGCanvasView,
        frameProbe: WebKitFrameProbe = WebKitFrameProbe(),
        readinessPolicy: SVGReadinessPolicy = .production,
        readinessClock: PresentationReadinessClock = .continuous,
        recoveryRequest: @escaping RecoveryRequest = {}
    ) {
        self.webView = webView
        self.canvasView = canvasView
        self.frameProbe = frameProbe
        self.readinessPolicy = readinessPolicy
        self.readinessClock = readinessClock
        self.recoveryRequest = recoveryRequest
    }

    var hasRecoveryCover: Bool {
        recoveryCoverView != nil
    }

    func commitInitialFrame(_ image: NSImage, magnification: CGFloat) {
        guard !isInvalidated, phase != .recovering,
              magnification.isFinite, magnification > 0
        else { return }
        intendedMagnification = magnification
        committedMagnification = magnification
        recoveryImage = boundedRecoveryImage(image)
        phase = .stable
    }

    func beginMagnification() {
        guard !isInvalidated else { return }
        settlementTask?.cancel()
        settlementTask = nil
        revision &+= 1
        if phase != .recovering {
            phase = .interacting
        }
    }

    func apply(_ magnification: CGFloat, centeredAt point: CGPoint) {
        guard magnification.isFinite, magnification > 0, !isInvalidated else { return }
        intendedMagnification = magnification
        revision &+= 1
        settlementTask?.cancel()
        settlementTask = nil
        guard phase != .recovering, let webView else { return }
        webView.setMagnification(magnification, centeredAt: point)
    }

    func endMagnification() {
        guard !isInvalidated, phase != .recovering else { return }
        revision &+= 1
        let requestRevision = revision
        let target = intendedMagnification
        phase = .settling
        settlementTask?.cancel()
        settlementTask = Task { @MainActor [weak self] in
            await self?.settle(to: target, revision: requestRevision)
        }
    }

    func beginExternalRecovery() {
        guard !isInvalidated else { return }
        revision &+= 1
        settlementTask?.cancel()
        settlementTask = nil
        phase = .recovering
        installRecoveryCover()
    }

    func completeRecovery(centeredAt point: CGPoint) async throws {
        guard !isInvalidated, phase == .recovering, let webView else {
            throw PresentationPreparationError.renderingFailed
        }
        let deadline = readinessPolicy.rollbackDeadline(using: readinessClock)
        while true {
            try Task.checkCancellation()
            let requestRevision = revision
            let target = intendedMagnification
            webView.setMagnification(target, centeredAt: point)
            let snapshot: NSImage
            do {
                snapshot = try await proveExactFrame(
                    magnification: target,
                    deadline: deadline
                )
            } catch {
                guard requestRevision == revision else { continue }
                throw error
            }
            guard !isInvalidated else { throw CancellationError() }
            guard requestRevision == revision else { continue }
            committedMagnification = target
            recoveryImage = boundedRecoveryImage(snapshot)
            phase = .stable
            settlementTask = nil
            removeRecoveryCover()
            return
        }
    }

    func synchronizeRecoveryCoverFrame() {
        guard let recoveryCoverView, let canvasView else { return }
        let visibleRect = canvasView.visibleRect
        recoveryCoverView.frame = visibleRect.isEmpty ? canvasView.bounds : visibleRect
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        revision &+= 1
        settlementTask?.cancel()
        settlementTask = nil
        recoveryImage = nil
        removeRecoveryCover()
    }
}

private extension SVGViewportController {
    func settle(to magnification: CGFloat, revision requestRevision: UInt64) async {
        let deadline = readinessPolicy.zoomDeadline(using: readinessClock)
        do {
            let snapshot = try await proveExactFrame(
                magnification: magnification,
                deadline: deadline
            )
            guard isCurrent(requestRevision) else { return }
            committedMagnification = magnification
            recoveryImage = boundedRecoveryImage(snapshot)
            phase = .stable
            settlementTask = nil
        } catch {
            guard isCurrent(requestRevision) else { return }
            phase = .recovering
            settlementTask = nil
            installRecoveryCover()
            recoveryRequest()
        }
    }

    func proveExactFrame(
        magnification: CGFloat,
        deadline: PresentationReadinessDeadline
    ) async throws -> NSImage {
        guard let webView else { throw PresentationPreparationError.renderingFailed }
        let receiptTimeout = try deadline.remaining()
        async let receipt = frameProbe.animationFrameViewportReceipt(
            in: webView,
            timeout: receiptTimeout
        )
        let snapshot = try await captureVisibleSnapshot(deadline: deadline)
        let metrics = try await receipt
        try deadline.check()
        guard viewportMatches(metrics, magnification: magnification) else {
            throw PresentationPreparationError.renderingFailed
        }
        return snapshot
    }

    func captureVisibleSnapshot(
        deadline: PresentationReadinessDeadline
    ) async throws -> NSImage {
        guard let webView, let canvasView,
              webView.bounds.width > 0, webView.bounds.height > 0
        else { throw PresentationPreparationError.renderingFailed }
        let visibleCanvasRect = canvasView.visibleRect.isEmpty
            ? canvasView.bounds
            : canvasView.visibleRect
        var snapshotRect = webView.convert(visibleCanvasRect, from: canvasView)
            .intersection(webView.bounds)
        if snapshotRect.isEmpty {
            snapshotRect = webView.bounds
        }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = snapshotRect
        configuration.afterScreenUpdates = true
        let image = try await frameProbe.snapshot(
            of: webView,
            configuration: configuration,
            timeout: deadline.remaining()
        )
        try deadline.check()
        return image
    }

    func viewportMatches(
        _ metrics: WebKitViewportFrameReceipt,
        magnification: CGFloat
    ) -> Bool {
        guard let webView else { return false }
        let expectedWidth = webView.bounds.width / magnification
        let expectedHeight = webView.bounds.height / magnification
        let dimensionTolerance = max(1, 1 / magnification)
        let scaleTolerance = max(0.001, magnification * 0.001)
        return abs(metrics.width - expectedWidth) <= dimensionTolerance
            && abs(metrics.height - expectedHeight) <= dimensionTolerance
            && abs(webView.magnification - magnification) <= scaleTolerance
    }

    func installRecoveryCover() {
        guard recoveryCoverView == nil,
              let recoveryImage, let canvasView, let webView
        else { return }
        let view = NSImageView(frame: .zero)
        view.image = recoveryImage
        view.imageScaling = .scaleNone
        view.imageAlignment = .alignCenter
        view.animates = false
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        canvasView.addSubview(view, positioned: .above, relativeTo: webView)
        recoveryCoverView = view
        synchronizeRecoveryCoverFrame()
        canvasView.magnificationRecoveryCoverDidChange()
    }

    func boundedRecoveryImage(_ image: NSImage) -> NSImage {
        var proposedRect = CGRect(origin: .zero, size: image.size)
        guard let source = image.cgImage(
            forProposedRect: &proposedRect,
            context: nil,
            hints: nil
        ) else { return image }
        let limit = Self.maximumRecoverySnapshotPixelDimension
        let cropWidth = min(source.width, limit)
        let cropHeight = min(source.height, limit)
        guard cropWidth < source.width || cropHeight < source.height else { return image }
        let cropRect = CGRect(
            x: CGFloat(source.width - cropWidth) / 2,
            y: CGFloat(source.height - cropHeight) / 2,
            width: CGFloat(cropWidth),
            height: CGFloat(cropHeight)
        )
        guard let crop = source.cropping(to: cropRect) else { return image }
        let cropSize = CGSize(
            width: image.size.width * CGFloat(cropWidth) / CGFloat(source.width),
            height: image.size.height * CGFloat(cropHeight) / CGFloat(source.height)
        )
        return NSImage(cgImage: crop, size: cropSize)
    }

    func removeRecoveryCover() {
        let hadCover = recoveryCoverView != nil
        recoveryCoverView?.removeFromSuperview()
        recoveryCoverView = nil
        if hadCover {
            canvasView?.magnificationRecoveryCoverDidChange()
        }
    }

    func isCurrent(_ requestRevision: UInt64) -> Bool {
        requestRevision == revision && !isInvalidated && !Task.isCancelled
    }
}
