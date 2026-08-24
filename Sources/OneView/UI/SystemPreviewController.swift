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

    private let sourceFingerprint: String
    private var isPrepared = false
    private var isInvalidated = false
    private let firstFrameReadiness: FirstFrameReadiness

    init(
        url: URL,
        autoplay: Bool,
        sourceGeometry: ImageSourceGeometry = PresentationSourceRepository.SystemPreviewSource
            .defaultGeometry,
        sourceFingerprint: String? = nil,
        firstFrameReadiness: @escaping FirstFrameReadiness = QuickLookFirstFrameProbe.wait
    ) {
        self.url = url.standardizedFileURL
        self.sourceGeometry = sourceGeometry
        self.sourceFingerprint = sourceFingerprint
            ?? FileContentFingerprint.make(for: self.url)
        canvasView = SystemPreviewCanvasView(
            url: self.url,
            autostarts: autoplay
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
        try await firstFrameReadiness(canvasView, loadingReceipt, .seconds(2))
        try Task.checkCancellation()
        guard !isInvalidated else { throw CancellationError() }
        try canvasView.completeLoading(loadingReceipt)
        guard sourceFingerprint == FileContentFingerprint.make(for: url) else {
            throw PresentationPreparationError.sourceChangedDuringPreparation
        }
        isPrepared = true
    }

    package func move(to url: URL) {
        self.url = url.standardizedFileURL
        canvasView.assetURL = self.url
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        canvasView.invalidate()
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
    private var hasStartedLoading = false
    private var loadingRevision: UInt64 = 0

    init(url: URL, autostarts: Bool) {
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
        previewView.previewItem = assetURL as NSURL
        previewView.refreshPreviewItem()
        return SystemPreviewLoadingReceipt(
            revision: loadingRevision,
            url: assetURL,
            baseline: baseline
        )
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
        previewView.close()
        removeFromSuperview()
    }
}

final class OneViewQuickLookView: QLPreviewView {
    override func scrollWheel(with event: NSEvent) {
        let horizontalIntent = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        guard horizontalIntent, let outerScrollView = enclosingImageCanvasScrollView else {
            super.scrollWheel(with: event)
            return
        }
        outerScrollView.scrollWheel(with: event)
    }
}
