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
    let presentationSessionID: UUID?
    let presentationProfile: TextDocumentPresentationProfile
    let documentURL: URL
    let isEditable: Bool
    let replaceSource: @MainActor (String) -> Bool
}

@MainActor
extension TextDocumentSurfaceUpdate {
    init(_ document: EditableTextDocument, allowsEditing: Bool) {
        source = document.source
        sourceRevision = document.sourceRevision
        presentationSessionID = document.presentationSessionID
        presentationProfile = document.format.presentationProfile
        documentURL = document.url
        isEditable = allowsEditing && document.acceptsEdits
        replaceSource = document.replaceSource
    }
}

/// One native CodeMirror surface for one text-presentation lifecycle. It can
/// stage a new document inside the existing editor while the previous editor
/// state remains visible, then hands that same WKWebView to the committed UI.
@MainActor
final class TextDocumentPresentationSurface: ObservableObject {
    typealias FirstFrameProof = @MainActor (TextDocumentWebView) async throws -> Void

    let finder = TextDocumentFinder()

    private struct Runtime {
        let webView: TextDocumentWebView
        let coordinator: TextDocumentPreviewCoordinator
    }

    private struct PreparationFlight {
        let id: UUID
        let task: Task<Void, Error>
    }

    private let viewportMemory: TextDocumentViewportMemory
    private let injectedFirstFrameProof: FirstFrameProof?
    private var runtimeStorage: Runtime?
    private var preparationFlight: PreparationFlight?
    private var preparedDocumentID: ObjectIdentifier?
    private var seededZoomInput = false
    private var isInvalidated = false

    init(
        viewportMemory: TextDocumentViewportMemory = TextDocumentViewportMemory(),
        firstFrameProof: FirstFrameProof? = nil
    ) {
        self.viewportMemory = viewportMemory
        injectedFirstFrameProof = firstFrameProof
    }

    var canvasView: TextDocumentWebView {
        runtime.webView
    }

    func hasPrepared(_ document: EditableTextDocument) -> Bool {
        preparedDocumentID == ObjectIdentifier(document)
    }

    func prepare(
        _ document: EditableTextDocument,
        allowsEditing: Bool = true
    ) async throws {
        let documentID = ObjectIdentifier(document)
        if preparedDocumentID == documentID { return }
        if let preparationFlight {
            try await awaitPreparation(preparationFlight.task)
            if preparedDocumentID == documentID { return }
        }
        guard !isInvalidated else { throw CancellationError() }

        let flightID = UUID()
        let task = Task { @MainActor [weak self, weak document] in
            guard let self, let document else { throw CancellationError() }
            try await prepareExactPresentation(document, allowsEditing: allowsEditing)
            preparedDocumentID = documentID
        }
        preparationFlight = PreparationFlight(
            id: flightID,
            task: task
        )
        do {
            try await awaitPreparation(task)
            clearPreparationFlight(id: flightID)
        } catch {
            clearPreparationFlight(id: flightID)
            throw error
        }
    }

    private func awaitPreparation(_ task: Task<Void, Error>) async throws {
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    @discardableResult
    func update(
        _ update: TextDocumentSurfaceUpdate,
        behavior: TextDocumentSurfaceBehavior
    ) -> TextDocumentCommitReceipt {
        let runtime = runtime
        let webView = runtime.webView
        finder.attach(to: webView)
        webView.textFinder = finder
        webView.updateRepresentation(
            documentURL: update.documentURL,
            horizontalNavigationEnabled: behavior.horizontalNavigationEnabled,
            canNavigateHorizontally: behavior.canNavigateHorizontally,
            navigateHorizontally: behavior.navigateHorizontally
        )
        webView.windowScaler = behavior.windowScaler
        if seededZoomInput {
            webView.consume(behavior.command)
        } else {
            webView.seedZoomCommand(behavior.command?.id)
            seededZoomInput = true
        }
        runtime.coordinator.replaceSource = update.replaceSource
        return runtime.coordinator.update(
            webView,
            source: update.source,
            sourceRevision: update.sourceRevision,
            presentationSessionID: update.presentationSessionID,
            presentationProfile: update.presentationProfile,
            documentURL: update.documentURL,
            isEditable: update.isEditable
        )
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        preparationFlight?.task.cancel()
        preparationFlight = nil
        guard let runtimeStorage else { return }
        let webView = runtimeStorage.webView
        finder.detach(from: webView)
        webView.textFinder = nil
        runtimeStorage.coordinator.captureViewport(in: webView)
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: TextDocumentPreviewCoordinator.messageHandlerName
        )
        if webView.navigationDelegate === runtimeStorage.coordinator {
            webView.navigationDelegate = nil
        }
        runtimeStorage.coordinator.releaseDocumentResources()
        webView.stopLoading()
        webView.removeFromSuperview()
    }

    func detachFromViewHierarchy() {
        guard let runtimeStorage, !isInvalidated else { return }
        let webView = runtimeStorage.webView
        runtimeStorage.coordinator.captureViewport(in: webView)
        finder.detach(from: webView)
        webView.textFinder = nil
        webView.removeFromSuperview()
    }

    private func clearPreparationFlight(id: UUID) {
        guard preparationFlight?.id == id else { return }
        preparationFlight = nil
    }
}

private extension TextDocumentPresentationSurface {
    private var runtime: Runtime {
        if let runtimeStorage { return runtimeStorage }
        let coordinator = TextDocumentPreviewCoordinator(
            replaceSource: { _ in false },
            viewportMemory: viewportMemory
        )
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
            name: TextDocumentPreviewCoordinator.messageHandlerName
        )
        let webView = TextDocumentWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = coordinator
        webView.allowsMagnification = true
        webView.setValue(false, forKey: "drawsBackground")
        let runtime = Runtime(webView: webView, coordinator: coordinator)
        runtimeStorage = runtime
        return runtime
    }

    private func prepareExactPresentation(
        _ document: EditableTextDocument,
        allowsEditing: Bool
    ) async throws {
        let signposter = PresentationInstrumentation.signposter
        let surfaceInterval = signposter.beginInterval(
            "PrepareSurface",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("PrepareSurface", surfaceInterval) }
        try Task.checkCancellation()
        guard !isInvalidated else { throw CancellationError() }
        if canvasView.bounds.width <= 0 || canvasView.bounds.height <= 0 {
            canvasView.frame.size = CGSize(width: 720, height: 520)
        }
        let receipt = update(
            TextDocumentSurfaceUpdate(document, allowsEditing: allowsEditing),
            behavior: .staging
        )
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(8))
        while clock.now < deadline {
            try Task.checkCancellation()
            guard !isInvalidated else { throw CancellationError() }
            if runtime.coordinator.hasCommitted(receipt) {
                try await proveFirstExactFrame()
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw PresentationPreparationError.timedOut
    }

    private func proveFirstExactFrame() async throws {
        let signposter = PresentationInstrumentation.signposter
        let interval = signposter.beginInterval(
            "FirstExactFrame",
            id: signposter.makeSignpostID()
        )
        defer { signposter.endInterval("FirstExactFrame", interval) }
        if let injectedFirstFrameProof {
            try await injectedFirstFrameProof(canvasView)
            return
        }
        canvasView.layoutSubtreeIfNeeded()
        let bounds = canvasView.bounds
        guard bounds.width > 0, bounds.height > 0 else {
            throw PresentationPreparationError.renderingFailed
        }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = bounds
        let snapshot = try await canvasView.takeSnapshot(configuration: configuration)
        guard snapshot.size.width > 0, snapshot.size.height > 0 else {
            throw PresentationPreparationError.renderingFailed
        }
    }
}
