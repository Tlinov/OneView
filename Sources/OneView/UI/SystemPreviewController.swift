import AppKit
import Foundation
@preconcurrency import QuickLookUI

@MainActor
package final class SystemPreviewController {
    typealias FirstFrameReadiness = @MainActor (
        SystemPreviewCanvasView,
        SystemPreviewLoadingReceipt,
        Duration
    ) async throws -> Void

    private(set) var url: URL
    package let sourceGeometry: ImageSourceGeometry
    let canvasView: SystemPreviewCanvasView

    private var sourceFingerprint: String
    private var sourceRenameIdentity: String?
    private var isCommitted = false
    private var isPrepared = false
    private var isInvalidated = false
    private var loadingReceipt: SystemPreviewLoadingReceipt?
    private var liveRevealTask: Task<Void, Never>?
    private let firstFrameReadiness: FirstFrameReadiness

    init(
        url: URL,
        autoplay: Bool,
        sourceGeometry: ImageSourceGeometry = PresentationSourceRepository.SystemPreviewSource
            .defaultGeometry,
        sourceFingerprint: String? = nil,
        warmFrame: PassivePreviewArtifact? = nil,
        firstFrameReadiness: @escaping FirstFrameReadiness = QuickLookFirstFrameProbe.wait
    ) {
        self.url = url.standardizedFileURL
        self.sourceGeometry = sourceGeometry
        self.sourceFingerprint = sourceFingerprint
            ?? FileContentFingerprint.make(for: self.url)
        canvasView = SystemPreviewCanvasView(
            url: self.url,
            autostarts: autoplay,
            warmFrame: warmFrame
        )
        self.firstFrameReadiness = firstFrameReadiness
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

        let loadingReceipt = try canvasView.beginLoading()
        let frameInterval = signposter.beginInterval(
            "FirstExactFrame",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("FirstExactFrame", frameInterval) }
        if canvasView.hasWarmFrame {
            await Task.yield()
            try canvasView.proveWarmFrame()
            sourceRenameIdentity = FileContentFingerprint.renameStableIdentity(for: url)
            try acceptPreparedSource(loadingReceipt)
            self.loadingReceipt = loadingReceipt
            return
        }
        try await firstFrameReadiness(canvasView, loadingReceipt, .seconds(2))
        try Task.checkCancellation()
        guard !isInvalidated else { throw CancellationError() }
        try canvasView.completeLoading(loadingReceipt)
        try acceptPreparedSource(loadingReceipt)
    }

    func commit() {
        guard isPrepared, !isInvalidated else { return }
        isCommitted = true
        guard let loadingReceipt,
              liveRevealTask == nil,
              canvasView.hasWarmFrame
        else { return }
        liveRevealTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.loadingReceipt?.revision == loadingReceipt.revision { liveRevealTask = nil }
            }
            do {
                try await firstFrameReadiness(canvasView, loadingReceipt, .seconds(2))
                try acceptPreparedSource(loadingReceipt)
                try canvasView.completeLoading(loadingReceipt)
                canvasView.revealLivePreview()
                self.loadingReceipt = nil
                liveRevealTask = nil
            } catch {
                // The system thumbnail continues as the exact surface when
                // live Quick Look misses its bounded reveal.
            }
        }
    }

    package func move(to url: URL) {
        let nextURL = url.standardizedFileURL
        guard !isInvalidated, nextURL != self.url else { return }
        self.url = nextURL
        liveRevealTask?.cancel()
        liveRevealTask = nil
        if canvasView.hasWarmFrame {
            sourceFingerprint = FileContentFingerprint.make(for: nextURL)
            guard let sourceRenameIdentity,
                  sourceRenameIdentity == FileContentFingerprint.renameStableIdentity(for: nextURL)
            else {
                canvasView.assetURL = nextURL
                loadingReceipt = nil
                return
            }
        }
        loadingReceipt = canvasView.retarget(to: nextURL, previous: loadingReceipt)
        if isCommitted, loadingReceipt != nil { commit() }
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        liveRevealTask?.cancel()
        liveRevealTask = nil
        loadingReceipt = nil
        canvasView.invalidate()
    }

    private func acceptPreparedSource(_ receipt: SystemPreviewLoadingReceipt) throws {
        try Task.checkCancellation()
        guard !isInvalidated, canvasView.matches(receipt) else { throw CancellationError() }
        guard sourceFingerprint == FileContentFingerprint.make(for: url) else {
            throw PresentationPreparationError.sourceChangedDuringPreparation
        }
        isPrepared = true
    }
}

/// Quick Look exposes no first-frame callback. This is the one deliberately
/// bounded polling probe left in the interactive lifecycle: it waits for two
/// stable rendered samples that differ from the pre-item baseline.
@MainActor
private enum QuickLookFirstFrameProbe {
    static func wait(
        for canvasView: SystemPreviewCanvasView,
        receipt: SystemPreviewLoadingReceipt,
        timeout: Duration
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        var stability = StableNativeFramePolicy(
            baseline: receipt.baseline
        )
        while clock.now < deadline {
            try Task.checkCancellation()
            canvasView.layoutSubtreeIfNeeded()
            guard canvasView.matches(receipt) else { throw CancellationError() }
            if let sample = canvasView.frameSample(), stability.accepts(sample) {
                return
            }
            try await Task.sleep(for: .milliseconds(16))
        }
        throw PresentationPreparationError.timedOut
    }
}

struct SystemPreviewLoadingReceipt {
    let revision: UInt64
    let url: URL
    let baseline: NativeFrameSample
}

@MainActor
final class SystemPreviewCanvasView: NSView {
    let previewView: OneViewQuickLookView
    var assetURL: URL

    private let autostarts: Bool
    private var warmFrameView: SystemPreviewWarmFrameView?
    private var hasStartedLoading = false
    private var loadingRevision: UInt64 = 0

    init(url: URL, autostarts: Bool, warmFrame: PassivePreviewArtifact?) {
        assetURL = url
        self.autostarts = autostarts
        previewView = OneViewQuickLookView(frame: .zero, style: .normal)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        previewView.shouldCloseWithWindow = false
        previewView.autostarts = autostarts
        previewView.frame = bounds
        previewView.autoresizingMask = [.width, .height]
        addSubview(previewView)
        if let warmFrame {
            let view = SystemPreviewWarmFrameView(frame: bounds)
            view.image = NSImage(
                cgImage: warmFrame.image,
                size: warmFrame.sourceGeometry.size
            )
            view.imageScaling = .scaleProportionallyUpOrDown
            view.autoresizingMask = [.width, .height]
            addSubview(view)
            warmFrameView = view
        }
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
        warmFrameView?.frame = bounds
    }

    var hasWarmFrame: Bool {
        warmFrameView?.superview === self && warmFrameView?.image != nil
    }

    func proveWarmFrame() throws {
        layoutSubtreeIfNeeded()
        guard bounds.width > 0,
              bounds.height > 0,
              let warmFrameView,
              warmFrameView.superview === self,
              warmFrameView.image != nil,
              NativeViewFrameSampler.sample(warmFrameView) != nil
        else { throw PresentationPreparationError.renderingFailed }
    }

    func beginLoading() throws -> SystemPreviewLoadingReceipt {
        guard !hasStartedLoading else {
            throw PresentationPreparationError.renderingFailed
        }
        layoutSubtreeIfNeeded()
        guard let baseline = sampledPreviewFrame() else {
            throw PresentationPreparationError.renderingFailed
        }
        hasStartedLoading = true
        loadingRevision &+= 1
        previewView.autostarts = false
        // Assigning a new item already starts generation. Refresh is for
        // changes to the contents of the same item.
        previewView.previewItem = assetURL as NSURL
        return SystemPreviewLoadingReceipt(
            revision: loadingRevision,
            url: assetURL,
            baseline: baseline
        )
    }

    func retarget(
        to url: URL,
        previous: SystemPreviewLoadingReceipt?
    ) -> SystemPreviewLoadingReceipt? {
        assetURL = url
        guard hasStartedLoading else { return nil }
        loadingRevision &+= 1
        previewView.previewItem = url as NSURL
        // The pre-item canvas is still the correct baseline. A sample taken
        // during rename can already contain the very same finished document.
        guard let previous else { return nil }
        return SystemPreviewLoadingReceipt(revision: loadingRevision, url: url, baseline: previous.baseline)
    }

    func matches(_ receipt: SystemPreviewLoadingReceipt) -> Bool {
        hasStartedLoading
            && loadingRevision == receipt.revision
            && assetURL == receipt.url
            && previewView.previewItem?.previewItemURL?.standardizedFileURL
            == receipt.url.standardizedFileURL
    }

    func completeLoading(_ receipt: SystemPreviewLoadingReceipt) throws {
        guard matches(receipt) else { throw CancellationError() }
        previewView.autostarts = autostarts
    }

    func revealLivePreview() {
        warmFrameView?.removeFromSuperview()
        warmFrameView = nil
    }

    func frameSample() -> NativeFrameSample? {
        guard hasStartedLoading, bounds.width > 0, bounds.height > 0 else { return nil }
        return sampledPreviewFrame()
    }

    private func sampledPreviewFrame() -> NativeFrameSample? {
        NativeViewFrameSampler.sample(previewView)
    }

    func invalidate() {
        loadingRevision &+= 1
        hasStartedLoading = false
        revealLivePreview()
        previewView.close()
        removeFromSuperview()
    }
}

private final class SystemPreviewWarmFrameView: NSImageView {
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }
}

final class OneViewQuickLookView: QLPreviewView {
    override func scrollWheel(with event: NSEvent) {
        let zoomIntent = MouseWheelZoomPolicy.hasZoomModifier(event.modifierFlags)
        let horizontalIntent = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        guard zoomIntent || horizontalIntent,
              let outerScrollView = enclosingImageCanvasScrollView
        else {
            super.scrollWheel(with: event)
            return
        }
        outerScrollView.scrollWheel(with: event)
    }
}
