import AppKit

/// A window-free OneView surface for cards and other native containers.
/// The host owns activation and sizing; this facade delegates interactive
/// lifecycle to `EmbeddedPresentationSession` and passive stills to the
/// independent `OneViewPreviewService`.
@MainActor
public final class OneViewContentController: NSViewController {
    public private(set) var fileURL: URL?
    public private(set) var mode: OneViewContentMode
    public private(set) var state: OneViewContentState = .empty {
        didSet { stateDidChange?(state) }
    }

    public var stateDidChange: ((OneViewContentState) -> Void)?

    private var draftStore: OneViewDraftStore?
    private var exitTask: Task<Bool, Never>?
    private var suspension: Task<Void, Never>?
    private var resumeIntent: ContentIntent?
    private let previewService: OneViewPreviewService
    private let candidateFactory: PresentationCandidateFactory
    let pdfPasswordPrompt = PDFPasswordPrompt()
    private let textViewportMemory = TextDocumentViewportMemory()
    private var requestID = UUID()
    private var loadTask: Task<Void, Never>?
    private var pendingIntent: ContentIntent?
    private weak var textTransitionController: TextPresentationController?

    private lazy var renderer = EmbeddedPresentationRenderer(parentController: self)
    private lazy var presentationSession = EmbeddedPresentationSession(
        factory: candidateFactory,
        stageChanged: { [weak self] presentation in
            self?.renderer.stage(presentation)
        },
        didCommit: { [weak self] asset, presentation in
            guard let self else { return }
            renderer.commit(
                presentation,
                asset: asset,
                allowsEditing: pendingIntent?.mode == .edit
                    || (pendingIntent == nil && mode == .edit)
            )
        },
        didFail: { [weak self] asset, error in
            guard let self else { return }
            renderer.presentFailure(
                fileURL: asset.url,
                message: error.localizedDescription
            )
            state = .failed(asset.url, error.localizedDescription)
        }
    )

    public init(
        fileURL: URL? = nil,
        mode: OneViewContentMode = .preview,
        previewService: OneViewPreviewService = .shared
    ) {
        self.fileURL = fileURL?.standardizedFileURL
        self.mode = mode
        self.previewService = previewService
        candidateFactory = PresentationCandidateFactory()
        super.init(nibName: nil, bundle: nil)
    }

    /// The host chooses the local profile and can enumerate drafts through the store.
    public convenience init(
        fileURL: URL? = nil,
        mode: OneViewContentMode = .preview,
        previewService: OneViewPreviewService = .shared,
        draftStore: OneViewDraftStore
    ) {
        self.init(fileURL: fileURL, mode: mode, previewService: previewService)
        self.draftStore = draftStore
    }

    init(
        fileURL: URL? = nil,
        mode: OneViewContentMode = .preview,
        previewService: OneViewPreviewService = .shared,
        candidateFactory: PresentationCandidateFactory
    ) {
        self.fileURL = fileURL?.standardizedFileURL
        self.mode = mode
        self.previewService = previewService
        self.candidateFactory = candidateFactory
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override public func loadView() {
        view = renderer.view
        renderer.installPasswordPrompt(pdfPasswordPrompt)
        beginCurrentRequest(
            target: ContentIntent(fileURL: fileURL, mode: mode)
        )
    }

    override public func viewDidAppear() {
        super.viewDidAppear()
        if let resumeIntent { beginCurrentRequest(target: resumeIntent) }
    }

    override public func viewDidDisappear() {
        super.viewDidDisappear()
        suspend()
    }

    public func setFileURL(_ fileURL: URL?) {
        let normalized = fileURL?.standardizedFileURL
        let target = ContentIntent(
            fileURL: normalized,
            mode: pendingIntent?.mode ?? resumeIntent?.mode ?? mode
        )
        guard pendingIntent != target,
              resumeIntent != nil || pendingIntent != nil || normalized != self.fileURL || needsReload
        else { return }
        beginCurrentRequest(target: target)
    }

    public func setMode(_ mode: OneViewContentMode) {
        let intent = pendingIntent ?? resumeIntent ?? ContentIntent(fileURL: fileURL, mode: self.mode)
        let target = ContentIntent(fileURL: intent.fileURL, mode: mode)
        guard pendingIntent != target,
              resumeIntent != nil || pendingIntent != nil || mode != self.mode || needsReload
        else { return }
        beginCurrentRequest(target: target)
    }

    @discardableResult
    public func save() async -> Bool {
        if presentationSession.strandedDocument != nil { return await presentationSession.settleDetachedWrite() }
        if let exitTask { return await exitTask.value }
        guard let controller = presentationSession.currentTextPresentation,
              let document = controller.document
        else { return true }
        guard await controller.synchronizeActiveEdits() else { return false }
        return await document.flush()
    }

    var ownedDocument: EditableTextDocument? {
        presentationSession.strandedDocument ?? presentationSession.currentTextPresentation?.document
    }

    /// Includes the last text accepted before a failed WebKit session.
    public var hasUnsavedEdits: Bool {
        ownedDocument.map { $0.saveState != .saved } ?? false
    }

    public var recoveryError: String? {
        ownedDocument?.recoveryError
    }

    /// Wait for the accepted revision to reach the host's recovery store.
    /// This does not write to the original file.
    public func flushDraft() async -> Bool {
        guard let document = ownedDocument, document.saveState != .saved else { return true }
        guard draftStore != nil else { return false }
        let revision = document.sourceRevision
        guard await document.awaitRecoveryWrites(), revision == document.sourceRevision else { return false }
        return document.saveState == .saved || document.protectedRevision == revision
    }

    public func saveCopy(to destination: URL) async throws -> Bool {
        let session = presentationSession
        if let detached = session.strandedDocument {
            guard try await detached.saveCopy(to: destination) else { return false }
            session.releaseRecoveredDocument(detached)
            resumeIntent = ContentIntent(fileURL: fileURL, mode: mode)
            return true
        }
        guard let controller = session.currentTextPresentation, let document = controller.document,
              await controller.synchronizeActiveEdits(), controller.document === document else { return false }
        return try await document.saveCopy(to: destination)
    }

    public func suspend() {
        guard isViewLoaded else { return }
        if let pendingIntent { resumeIntent = pendingIntent }
        loadTask?.cancel()
        loadTask = nil
        requestID = UUID()
        let id = requestID
        pdfPasswordPrompt.cancel()
        renderer.endOpening()
        pendingIntent = nil
        if case .loading = state {
            state = renderer.hasExactContent ? fileURL.map(OneViewContentState.ready) ?? .empty : .empty
        }
        let exit = exitTask
        suspension = Task { [weak self, presentationSession] in
            await presentationSession.suspend()
            _ = await exit?.value
            guard let self, requestID == id else { return }
            endTextTransitionIfVisible(allowsEditing: mode == .edit)
            suspension = nil
        }
    }
}

private extension OneViewContentController {
    var needsReload: Bool {
        if case .failed = state { return !renderer.hasExactContent }
        return false
    }

    struct ContentIntent: Equatable {
        let fileURL: URL?
        let mode: OneViewContentMode
    }

    func beginCurrentRequest(target: ContentIntent) {
        resumeIntent = nil
        guard isViewLoaded else {
            fileURL = target.fileURL
            mode = target.mode
            return
        }
        loadTask?.cancel()
        requestID = UUID()
        let id = requestID
        pendingIntent = target
        if target.fileURL != nil {
            renderer.beginOpening { [weak self] in self?.cancelOpening() }
        }
        loadTask = Task { [weak self, suspension] in
            await suspension?.value
            guard let self, id == requestID, !Task.isCancelled else { return }
            await executeRequest(target, requestID: id)
        }
        if let url = target.fileURL, suspension == nil { state = .loading(url) }
    }

    func executeRequest(_ target: ContentIntent, requestID: UUID) async {
        let resumed = suspension != nil
        suspension = nil
        if resumed, let url = target.fileURL { state = .loading(url) }
        guard requestID == self.requestID, !Task.isCancelled else { return }
        guard await prepareCurrentDocumentTransition(requestID: requestID),
              !Task.isCancelled, requestID == self.requestID else { return }
        do {
            guard let targetURL = target.fileURL else {
                await presentationSession.clear()
                guard requestID == self.requestID, !Task.isCancelled else { return }
                renderer.clear()
                accept(target)
                endTextTransitionIfVisible(allowsEditing: target.mode == .edit)
                state = .empty
                return
            }
            try await load(targetURL, mode: target.mode, requestID: requestID)
            guard requestID == self.requestID, !Task.isCancelled else { return }
            accept(target)
            endTextTransitionIfVisible(allowsEditing: target.mode == .edit)
            state = .ready(targetURL)
        } catch is CancellationError {
            cancelledRequest(requestID)
            return
        } catch {
            guard requestID == self.requestID else { return }
            pendingIntent = nil
            endTextTransitionIfVisible(allowsEditing: mode == .edit)
            guard let targetURL = target.fileURL else { return }
            presentFailure(for: targetURL, message: error.localizedDescription)
        }
    }

    func cancelledRequest(_ requestID: UUID) {
        guard requestID == self.requestID, !Task.isCancelled else { return }
        finishCancellation()
    }

    func cancelOpening() {
        loadTask?.cancel()
        loadTask = nil
        requestID = UUID()
        pdfPasswordPrompt.cancel()
        let id = requestID
        pendingIntent = nil
        renderer.endOpening()
        loadTask = Task { [weak self, exitTask, presentationSession] in
            await presentationSession.cancelPending()
            _ = await exitTask?.value
            guard let self, id == requestID else { return }
            finishCancellation()
        }
    }

    func finishCancellation() {
        renderer.endOpening()
        pendingIntent = nil
        endTextTransitionIfVisible(allowsEditing: mode == .edit)
        if renderer.hasExactContent {
            state = fileURL.map(OneViewContentState.ready) ?? .empty
        } else {
            renderer.clear()
            fileURL = nil
            state = .empty
        }
    }

    /// All replacement intents share the same exit from the committed document.
    /// Cancelling a destination never cancels synchronization or the write to A.
    func prepareCurrentDocumentTransition(requestID: UUID) async -> Bool {
        let session = presentationSession
        if let detached = session.strandedDocument, await !(session.settleDetachedWrite()) {
            guard requestID == self.requestID, !Task.isCancelled else { return false }
            pendingIntent = nil
            presentFailure(for: detached.url, message: OneViewL10n.string("draft.interrupted"))
            return false
        }
        guard requestID == self.requestID, !Task.isCancelled else { return false }
        guard let controller = session.currentTextPresentation,
              let document = controller.document else { return true }
        if textTransitionController !== controller || exitTask == nil {
            textTransitionController = controller
            exitTask = Task {
                guard await controller.synchronizeActiveEdits(freezing: true),
                      controller.document === document else { return false }
                if await document.hasSavedCopyOfCurrentEdits() { return true }
                return await document.flush()
            }
        }
        let saved = await exitTask?.value == true
        guard requestID == self.requestID, !Task.isCancelled else { return false }
        if saved, session.currentTextPresentation == nil, document.saveState == .saved {
            session.releaseRecoveredDocument(document)
            return true
        }
        guard saved, session.currentTextPresentation === controller,
              controller.document === document
        else {
            pendingIntent = nil
            endTextTransitionIfVisible(allowsEditing: mode == .edit)
            presentFailure(for: document.url, message: document.saveFailureDescription
                ?? OneViewL10n.string("error.save_before_transition"))
            return false
        }
        return true
    }

    func load(
        _ fileURL: URL,
        mode: OneViewContentMode,
        requestID: UUID
    ) async throws {
        switch mode {
        case .preview:
            await presentationSession.cancelPending()
            let frame = try await previewService.preview(
                for: fileURL,
                maximumPixelDimension: previewPixelBudget
            )
            try Task.checkCancellation()
            guard requestID == self.requestID else { throw CancellationError() }
            renderer.presentPassive(frame, fileURL: fileURL)
            presentationSession.retireCommitted()
        case .read, .edit:
            var options = PresentationCandidateOptions()
            options.requestPDFPassword = { [weak self] retry in
                guard let self else { throw CancellationError() }
                return try await pdfPasswordPrompt.request(for: fileURL, retry: retry)
            }
            options.rasterMaxPixelSize = interactivePixelBudget
            options.autoplayAnimations = true
            options.autoplayVideos = false
            options.textAllowsEditing = mode == .edit
            options.draftStore = draftStore
            options.textViewportMemory = textViewportMemory
            options.reuseMatchingTextDocument = true
            try await presentationSession.replace(
                with: ImageAsset(url: fileURL),
                options: options
            )
        }
        try Task.checkCancellation()
        guard requestID == self.requestID else { throw CancellationError() }
    }

    func accept(_ intent: ContentIntent) {
        renderer.endOpening()
        fileURL = intent.fileURL
        mode = intent.mode
        pendingIntent = nil
    }

    func endTextTransitionIfVisible(allowsEditing: Bool) {
        exitTask = nil
        guard let controller = textTransitionController else { return }
        textTransitionController = nil
        guard presentationSession.currentTextPresentation === controller else { return }
        controller.endEditTransition(allowsEditing: allowsEditing)
    }

    func presentFailure(for fileURL: URL, message: String) {
        renderer.endOpening()
        if !renderer.hasExactContent {
            renderer.presentFailure(fileURL: fileURL, message: message)
        }
        state = .failed(fileURL, message)
    }

    var previewPixelBudget: Int {
        pixelBudget(minimum: 512, maximum: 2048)
    }

    var interactivePixelBudget: Int {
        pixelBudget(minimum: 1024, maximum: 4096)
    }

    func pixelBudget(minimum: Int, maximum: Int) -> Int {
        let scale = view.window?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor
            ?? 1
        let extent = max(view.bounds.width, view.bounds.height) * scale
        return min(max(Int(ceil(extent)), minimum), maximum)
    }
}

private extension EditableTextDocument {
    var saveFailureDescription: String? {
        if case let .failed(message) = saveState { return message }
        return nil
    }
}
