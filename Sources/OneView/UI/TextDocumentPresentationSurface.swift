import AppKit
import Foundation
@preconcurrency import WebKit

@MainActor
struct TextDocumentSurfaceBehavior {
    let command: ViewerControls.Event?
    let windowScaler: TextDocumentWindowScaler
    let horizontalNavigationEnabled: Bool
    let canNavigateHorizontally: (NavigationDirection) -> Bool
    let navigateHorizontally: (NavigationDirection) -> Void

    static let staging = TextDocumentSurfaceBehavior(
        command: nil,
        windowScaler: .inert,
        horizontalNavigationEnabled: true,
        canNavigateHorizontally: { _ in false },
        navigateHorizontally: { _ in }
    )
}

@MainActor
struct TextDocumentSurfaceUpdate {
    let source: String
    let sourceRevision: Int
    let presentationProfile: TextDocumentPresentationProfile
    let documentURL: URL
    let isEditable: Bool
    let replaceSource: @MainActor (String) -> Bool

    init(
        _ document: EditableTextDocument,
        allowsEditing: Bool,
        replaceSourceOverride: (@MainActor (String) -> Bool)? = nil
    ) {
        source = document.source
        sourceRevision = document.sourceRevision
        presentationProfile = document.format.presentationProfile
        documentURL = document.url
        isEditable = allowsEditing
        replaceSource = { source in
            guard replaceSourceOverride?(source) ?? true else { return false }
            return document.replaceSource(source)
        }
    }
}

struct TextPresentationReadinessPolicy {
    let preparationTimeout: Duration
    let firstExactFrameTimeout: Duration
    let rollbackTimeout: Duration

    static let production = Self(
        preparationTimeout: .seconds(8),
        firstExactFrameTimeout: .seconds(2),
        rollbackTimeout: .milliseconds(750)
    )

    @MainActor
    func preparationDeadline(
        using clock: PresentationReadinessClock
    ) -> PresentationReadinessDeadline {
        clock.deadline(after: preparationTimeout)
    }

    @MainActor
    func firstExactFrameDeadline(
        using clock: PresentationReadinessClock
    ) -> PresentationReadinessDeadline {
        clock.deadline(after: firstExactFrameTimeout)
    }

    @MainActor
    func acknowledgementDeadline(
        using clock: PresentationReadinessClock
    ) -> PresentationReadinessDeadline {
        clock.deadline(after: rollbackTimeout)
    }

    @MainActor
    func rollbackDeadline(
        using clock: PresentationReadinessClock
    ) -> PresentationReadinessDeadline {
        clock.deadline(after: rollbackTimeout)
    }
}

/// The native renderer owned by one `TextPresentationController`.
///
/// This type owns WebKit mechanics only: one WKWebView, its bridge, and the
/// short-lived exact-frame cover used while an already visible document is
/// replaced. Document identity and the single pending replacement belong to
/// `TextPresentationController`.
@MainActor
final class TextDocumentPresentationSurface {
    typealias FirstFrameProof = @MainActor (TextDocumentWebView) async throws -> Void

    let finder = TextDocumentFinder()
    let canvasView: NSView

    private let webView: TextDocumentWebView
    private let coordinator: TextDocumentBridgeCoordinator
    private let frameProbe: WebKitFrameProbe
    private let readinessPolicy: TextPresentationReadinessPolicy
    private let readinessClock: PresentationReadinessClock
    private let injectedFirstFrameProof: FirstFrameProof?
    private var coverView: NSImageView?
    private var commitFinalizationTask: Task<Void, Never>?
    private var seededZoomInput = false
    private var isInvalidated = false

    init(
        viewportMemory: TextDocumentViewportMemory = TextDocumentViewportMemory(),
        frameProbe: WebKitFrameProbe = WebKitFrameProbe(),
        readinessPolicy: TextPresentationReadinessPolicy = .production,
        readinessClock: PresentationReadinessClock = .continuous,
        firstFrameProof: FirstFrameProof? = nil,
        referenceNavigator: DocumentReferenceNavigator = DocumentReferenceNavigator(),
        shellProvider: @escaping () throws -> String = TextDocumentHTML.shell
    ) {
        self.frameProbe = frameProbe
        self.readinessPolicy = readinessPolicy
        self.readinessClock = readinessClock
        injectedFirstFrameProof = firstFrameProof

        let coordinator = TextDocumentBridgeCoordinator(
            replaceSource: { _ in false },
            viewportMemory: viewportMemory,
            shellProvider: shellProvider,
            referenceNavigator: referenceNavigator,
            frameProbe: frameProbe
        )
        self.coordinator = coordinator
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.setURLSchemeHandler(
            coordinator.assetSchemeHandler,
            forURLScheme: DocumentRendererAssetSchemeHandler.scheme
        )
        configuration.setURLSchemeHandler(
            coordinator.resourceSchemeHandler,
            forURLScheme: DocumentResourceSchemeHandler.scheme
        )
        configuration.userContentController.add(
            coordinator,
            name: TextDocumentBridgeCoordinator.messageHandlerName
        )
        let webView = TextDocumentWebView(frame: .zero, configuration: configuration)
        self.webView = webView
        webView.navigationDelegate = coordinator
        webView.allowsMagnification = true
        webView.setValue(false, forKey: "drawsBackground")

        let canvasView = NSView(frame: .zero)
        self.canvasView = canvasView
        canvasView.wantsLayer = true
        canvasView.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        canvasView.addSubview(webView)
        webView.frame = canvasView.bounds
        webView.autoresizingMask = [.width, .height]
    }

    var renderingView: TextDocumentWebView {
        webView
    }

    var hasTransitionCover: Bool {
        coverView != nil
    }

    func onRuntimeFailure(_ handler: @escaping @MainActor (Error) -> Void) {
        coordinator.onRuntimeFailure(handler)
    }

    func prepareCandidate(
        _ update: TextDocumentSurfaceUpdate,
        protectsCommittedFrame: Bool
    ) async throws -> TextDocumentBridgeCandidate {
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "PrepareSurface",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("PrepareSurface", interval) }
        let preparationDeadline = readinessPolicy.preparationDeadline(using: readinessClock)
        try Task.checkCancellation()
        guard !isInvalidated else { throw CancellationError() }
        await finishCommitFinalization()
        try Task.checkCancellation()
        _ = try preparationDeadline.remaining(timedOutAs: TextDocumentBridgeError.timedOut)
        ensureRenderableBounds()
        let candidate = coordinator.makeCandidate(update, in: webView)
        var installed = false
        do {
            _ = try await coordinator.prepare(
                candidate,
                in: webView,
                deadline: preparationDeadline
            )
            try Task.checkCancellation()
            let firstFrameDeadline = readinessPolicy.firstExactFrameDeadline(
                using: readinessClock
            )
            if protectsCommittedFrame {
                try await installExactCover(deadline: firstFrameDeadline)
            }
            let receipt = try await coordinator.install(
                candidate,
                in: webView,
                deadline: firstFrameDeadline
            )
            installed = true
            try await proveFirstExactFrame(
                matching: receipt,
                deadline: firstFrameDeadline
            )
            try Task.checkCancellation()
            return candidate
        } catch {
            do {
                try await restoreAfterFailedPreparation(candidate, installed: installed)
            } catch {
                retireCover()
                throw TextDocumentBridgeError.failed(code: "rollback_failed")
            }
            throw error
        }
    }

    /// Produces the bridge's bounded commit receipt while the exact A cover and
    /// the native A document still own what the user sees. A missing receipt is
    /// resolved by a proved rollback before this method returns an error.
    func acknowledgeCandidate(_ candidate: TextDocumentBridgeCandidate) async throws {
        let deadline = readinessPolicy.acknowledgementDeadline(using: readinessClock)
        do {
            try await coordinator.acknowledgeInstalled(
                candidate,
                in: webView,
                deadline: deadline
            )
            try Task.checkCancellation()
        } catch {
            let commitError = error
            do {
                try await rollbackCandidate(candidate)
            } catch {
                throw TextDocumentBridgeError.failed(code: "rollback_failed")
            }
            throw commitError
        }
    }

    /// The controller invokes this synchronously after the matching candidate
    /// owns the native model. The cover then leaves in the same MainActor turn.
    func completeCandidate(
        _ candidate: TextDocumentBridgeCandidate,
        behavior: TextDocumentSurfaceBehavior
    ) {
        coordinator.activate(candidate, behavior: behavior, in: webView)
        retireCover()
        let coordinator = coordinator
        let webView = webView
        let deadline = readinessPolicy.acknowledgementDeadline(using: readinessClock)
        commitFinalizationTask?.cancel()
        commitFinalizationTask = Task { @MainActor [weak self] in
            _ = try? await coordinator.finalizeInstalled(
                candidate,
                in: webView,
                deadline: deadline
            )
            guard let self, !Task.isCancelled else { return }
            commitFinalizationTask = nil
        }
    }

    func rollbackCandidate(_ candidate: TextDocumentBridgeCandidate) async throws {
        try await rollbackCandidate(
            candidate,
            deadline: readinessPolicy.rollbackDeadline(using: readinessClock)
        )
    }

    private func rollbackCandidate(
        _ candidate: TextDocumentBridgeCandidate,
        deadline: PresentationReadinessDeadline
    ) async throws {
        let receipt = try await coordinator.rollback(
            candidate,
            in: webView,
            deadline: deadline
        )
        try await proveExactFrame(
            documentID: receipt.visibleDocumentID,
            generation: receipt.visibleGeneration,
            deadline: deadline
        )
        retireCover()
    }

    func updateActive(
        _ update: TextDocumentSurfaceUpdate,
        behavior: TextDocumentSurfaceBehavior
    ) -> Bool {
        guard !isInvalidated else { return false }
        finder.attach(to: webView)
        webView.textFinder = finder
        let requiresRendererUpdate = coordinator.updateActive(
            update,
            behavior: behavior,
            in: webView
        )
        if seededZoomInput {
            webView.consume(behavior.command)
        } else {
            webView.seedZoomCommand(behavior.command?.id)
            seededZoomInput = true
        }
        return requiresRendererUpdate
    }

    func retireCover() {
        coverView?.removeFromSuperview()
        coverView = nil
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        commitFinalizationTask?.cancel()
        commitFinalizationTask = nil
        retireCover()
        finder.detach(from: webView)
        webView.textFinder = nil
        coordinator.captureViewport(in: webView)
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: TextDocumentBridgeCoordinator.messageHandlerName
        )
        if webView.navigationDelegate === coordinator {
            webView.navigationDelegate = nil
        }
        coordinator.releaseDocumentResources()
        webView.stopLoading()
        canvasView.removeFromSuperview()
    }

    func detachFromViewHierarchy() {
        guard !isInvalidated else { return }
        coordinator.captureViewport(in: webView)
        finder.detach(from: webView)
        webView.textFinder = nil
        canvasView.removeFromSuperview()
    }
}

private extension TextDocumentPresentationSurface {
    func finishCommitFinalization() async {
        guard let commitFinalizationTask else { return }
        _ = await commitFinalizationTask.result
        self.commitFinalizationTask = nil
    }

    func restoreAfterFailedPreparation(
        _ candidate: TextDocumentBridgeCandidate,
        installed: Bool
    ) async throws {
        if installed {
            try await Task { @MainActor [self] in
                try await rollbackCandidate(candidate)
            }.value
            return
        }

        let deadline = readinessPolicy.rollbackDeadline(using: readinessClock)
        let cleanup = Task { @MainActor [self] in
            try await coordinator.discard(candidate, in: webView, deadline: deadline)
        }
        let receipt = try await cleanup.value
        if let receipt, receipt.status == "rolledBack" {
            try await proveExactFrame(
                documentID: receipt.visibleDocumentID,
                generation: receipt.visibleGeneration,
                deadline: deadline
            )
        }
        retireCover()
    }

    func ensureRenderableBounds() {
        if canvasView.bounds.width <= 0 || canvasView.bounds.height <= 0 {
            canvasView.frame.size = CGSize(width: 720, height: 520)
        }
        webView.frame = canvasView.bounds
        canvasView.layoutSubtreeIfNeeded()
        webView.layoutSubtreeIfNeeded()
    }

    func installExactCover(deadline: PresentationReadinessDeadline) async throws {
        guard coverView == nil else { return }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        configuration.afterScreenUpdates = false
        let image = try await frameProbe.snapshot(
            of: webView,
            configuration: configuration,
            timeout: deadline.remaining()
        )
        try deadline.check()
        try Task.checkCancellation()
        let cover = NSImageView(frame: canvasView.bounds)
        cover.image = image
        cover.imageAlignment = .alignCenter
        cover.imageScaling = .scaleAxesIndependently
        cover.animates = false
        cover.autoresizingMask = [.width, .height]
        cover.wantsLayer = true
        cover.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        cover.layer?.magnificationFilter = .linear
        cover.layer?.minificationFilter = .linear
        canvasView.addSubview(cover, positioned: .above, relativeTo: webView)
        coverView = cover
    }

    func proveFirstExactFrame(
        matching receipt: TextDocumentBridgeReceipt,
        deadline: PresentationReadinessDeadline
    ) async throws {
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "FirstExactFrame",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("FirstExactFrame", interval) }
        if let injectedFirstFrameProof {
            try await injectedFirstFrameProof(webView)
        }
        try await proveExactFrame(
            documentID: receipt.visibleDocumentID,
            generation: receipt.visibleGeneration,
            deadline: deadline,
            skipsSnapshot: injectedFirstFrameProof != nil
        )
    }

    func proveExactFrame(
        documentID: String,
        generation: Int,
        deadline: PresentationReadinessDeadline,
        skipsSnapshot: Bool = false
    ) async throws {
        guard webView.bounds.width > 0, webView.bounds.height > 0 else {
            throw PresentationPreparationError.renderingFailed
        }
        async let bridgeReceipt = try frameProbe.animationFrameTextDocumentReceipt(
            in: webView,
            timeout: deadline.remaining()
        )
        if skipsSnapshot {
            let receipt = try await bridgeReceipt
            try deadline.check()
            guard receipt.visibleDocumentID == documentID,
                  receipt.visibleGeneration == generation
            else { throw PresentationPreparationError.renderingFailed }
            return
        }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        configuration.afterScreenUpdates = true
        async let snapshot = try frameProbe.snapshot(
            of: webView,
            configuration: configuration,
            timeout: deadline.remaining()
        )
        let receipt = try await bridgeReceipt
        _ = try await snapshot
        try deadline.check()
        guard receipt.visibleDocumentID == documentID,
              receipt.visibleGeneration == generation
        else { throw PresentationPreparationError.renderingFailed }
    }
}
