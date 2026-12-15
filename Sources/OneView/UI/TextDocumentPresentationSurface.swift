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
    let viewMode: TextDocumentViewMode
    let documentURL: URL
    let isEditable: Bool
    let applyEdits: @MainActor ([TextDocumentEdit], Bool) -> Bool
    let compositionEnded: @MainActor () -> Void
    let replaceSource: @MainActor (String, Bool) -> Bool

    func prepareResourceRoot() async -> EmbeddedDocumentResourceRoot? {
        if case .source = presentationProfile { return nil }
        let root = documentURL.standardizedFileURL.deletingLastPathComponent()
        return await Task.detached(priority: Task.currentPriority) {
            try? EmbeddedDocumentResourceRoot(root)
        }.value
    }

    init(
        _ document: EditableTextDocument,
        allowsEditing: Bool,
        viewMode: TextDocumentViewMode = .automatic,
        replaceSourceOverride: (@MainActor (String) -> Bool)? = nil
    ) {
        source = document.source
        sourceRevision = document.sourceRevision
        presentationProfile = document.format.presentationProfile
        self.viewMode = viewMode
        documentURL = document.url
        isEditable = allowsEditing
        applyEdits = { edits, composing in
            guard let next = TextDocumentEdit.apply(edits, to: document.source),
                  replaceSourceOverride?(next) ?? true else { return false }
            return document.replaceSource(next, composing: composing)
        }
        compositionEnded = { document.scheduleAutosave() }
        replaceSource = { source, composing in
            guard replaceSourceOverride?(source) ?? true else { return false }
            return document.replaceSource(source, composing: composing)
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
    func cleanupDeadline(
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

    let webView: TextDocumentWebView
    let webEnvironment: TextDocumentWebEnvironment
    let coordinator: TextDocumentBridgeCoordinator
    let frameProbe: WebKitFrameProbe
    let readinessPolicy: TextPresentationReadinessPolicy
    let readinessClock: PresentationReadinessClock
    let injectedFirstFrameProof: FirstFrameProof?
    let failureReporter: PresentationFailureReporter
    var coverView: NSImageView?
    var commitFinalizationTask: Task<Void, Never>?
    var viewHierarchyLease: UUID?
    var seededZoomInput = false
    var isInvalidated = false
    var terminalRuntimeFailureWasReported = false

    init(
        viewportMemory: TextDocumentViewportMemory = TextDocumentViewportMemory(),
        frameProbe: WebKitFrameProbe = WebKitFrameProbe(),
        readinessPolicy: TextPresentationReadinessPolicy = .production,
        readinessClock: PresentationReadinessClock = .continuous,
        firstFrameProof: FirstFrameProof? = nil,
        referenceNavigator: DocumentReferenceNavigator = DocumentReferenceNavigator(),
        shellProvider: @escaping () throws -> String = TextDocumentHTML.shell,
        webEnvironment: TextDocumentWebEnvironment = TextDocumentWebEnvironment(),
        failureReporter: @escaping PresentationFailureReporter = PresentationInstrumentation
            .recordFailure
    ) {
        self.frameProbe = frameProbe
        self.readinessPolicy = readinessPolicy
        self.readinessClock = readinessClock
        injectedFirstFrameProof = firstFrameProof
        self.webEnvironment = webEnvironment
        self.failureReporter = failureReporter

        let coordinator = TextDocumentBridgeCoordinator(
            viewportMemory: viewportMemory,
            shellProvider: shellProvider,
            referenceNavigator: referenceNavigator,
            frameProbe: frameProbe,
            resourceSchemeHandler: webEnvironment.resourceSchemeHandler
        )
        self.coordinator = coordinator
        let webView = webEnvironment.makeWebView(
            frame: .zero,
            coordinator: coordinator
        )
        self.webView = webView
        webView.navigationDelegate = coordinator
        webView.onDocumentViewportFailure { [weak coordinator] error in
            coordinator?.finishRuntimeFailure(error)
        }
        webView.allowsMagnification = true
        webView.revealHostWindowMaterial()

        let canvasView = NSView(frame: .zero)
        self.canvasView = canvasView
        canvasView.wantsLayer = true
        canvasView.layer?.backgroundColor = NSColor.clear.cgColor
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
        await webEnvironment.prepareForUse()
        try Task.checkCancellation()
        guard !isInvalidated else { throw CancellationError() }
        await finishCommitFinalization()
        let resourceRoot = await update.prepareResourceRoot()
        try Task.checkCancellation()
        guard !isInvalidated else { throw CancellationError() }
        _ = try preparationDeadline.remaining(timedOutAs: TextDocumentBridgeError.timedOut)
        ensureRenderableBounds()
        var candidate = coordinator.makeCandidate(update, resourceRoot: resourceRoot)
        var installed = false
        var failurePhase = PresentationFailurePhase.prepare
        do {
            _ = try await coordinator.prepare(
                candidate,
                in: webView,
                deadline: preparationDeadline
            )
            try Task.checkCancellation()
            failurePhase = .firstFrame
            let firstFrameDeadline = readinessPolicy.firstExactFrameDeadline(
                using: readinessClock
            )
            candidate = try await checkpointCandidateViewport(
                candidate,
                deadline: firstFrameDeadline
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
            try await stageCandidateViewport(candidate, deadline: firstFrameDeadline)
            try await proveFirstExactFrame(
                matching: receipt,
                deadline: firstFrameDeadline
            )
            try Task.checkCancellation()
            return candidate
        } catch {
            throw await resolvePreparationFailure(
                error,
                candidate: candidate,
                installed: installed,
                protectsCommittedFrame: protectsCommittedFrame,
                phase: failurePhase
            )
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
            throw await resolveCommitFailure(error, candidate: candidate)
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
        let readinessPolicy = readinessPolicy
        let readinessClock = readinessClock
        let deadline = readinessPolicy.acknowledgementDeadline(using: readinessClock)
        commitFinalizationTask?.cancel()
        commitFinalizationTask = Task { @MainActor [weak self] in
            do {
                try await coordinator.finalizeInstalled(
                    candidate,
                    in: webView,
                    deadline: deadline
                )
            } catch {
                guard !Task.isCancelled else { return }
                let retryDeadline = readinessPolicy.cleanupDeadline(using: readinessClock)
                _ = try? await coordinator.finalizeInstalled(
                    candidate,
                    in: webView,
                    deadline: retryDeadline
                )
            }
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
        if let checkpoint = candidate.viewportCheckpoint {
            try await webView.restoreDocumentViewport(
                checkpoint,
                deadline: deadline
            )
        }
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
        if webView.frame != canvasView.bounds {
            webView.frame = canvasView.bounds
        }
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

    func acceptRenamedURL(from previousURL: URL, to renamedURL: URL) {
        guard !isInvalidated else { return }
        coordinator.acceptRenamedURL(from: previousURL, to: renamedURL)
    }

    func retireCover() {
        coverView?.removeFromSuperview()
        coverView = nil
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        webView.invalidateDocumentViewport()
        commitFinalizationTask?.cancel()
        commitFinalizationTask = nil
        retireCover()
        finder.detach(from: webView)
        webView.textFinder = nil
        webEnvironment.retire(webView)
        if webView.navigationDelegate === coordinator {
            webView.navigationDelegate = nil
        }
        coordinator.releaseDocumentResources()
        webView.stopLoading()
        canvasView.removeFromSuperview()
    }

    func attachToViewHierarchy(lease: UUID) {
        guard !isInvalidated else { return }
        viewHierarchyLease = lease
    }

    func detachFromViewHierarchy(lease: UUID) {
        guard !isInvalidated else { return }
        guard viewHierarchyLease == lease else { return }
        viewHierarchyLease = nil
        coordinator.captureViewport(in: webView)
        finder.detach(from: webView)
        webView.textFinder = nil
        canvasView.removeFromSuperview()
    }
}
