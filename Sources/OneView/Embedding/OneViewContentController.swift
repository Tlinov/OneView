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

    override public func viewDidDisappear() {
        super.viewDidDisappear()
        suspend()
    }

    public func setFileURL(_ fileURL: URL?) {
        let normalized = fileURL?.standardizedFileURL
        let target = ContentIntent(
            fileURL: normalized,
            mode: pendingIntent?.mode ?? mode
        )
        guard pendingIntent != target,
              pendingIntent != nil || normalized != self.fileURL
        else { return }
        beginCurrentRequest(
            target: target,
            flushingCurrentDocument: true
        )
    }

    public func setMode(_ mode: OneViewContentMode) {
        let target = ContentIntent(
            fileURL: pendingIntent?.fileURL ?? fileURL,
            mode: mode
        )
        guard pendingIntent != target,
              pendingIntent != nil || mode != self.mode
        else { return }
        let shouldFlush = self.mode == .edit && mode != .edit
        beginCurrentRequest(
            target: target,
            flushingCurrentDocument: shouldFlush
        )
    }

    @discardableResult
    public func save() async -> Bool {
        guard let controller = presentationSession.currentTextPresentation,
              let document = controller.document
        else { return true }
        guard await controller.synchronizeActiveEdits() else { return false }
        return await document.flush()
    }

    public func suspend() {
        loadTask?.cancel()
        loadTask = nil
        renderer.endOpening()
        pendingIntent = nil
        let allowsEditing = mode == .edit
        Task { [weak self] in
            guard let self else { return }
            await presentationSession.suspend()
            endTextTransitionIfVisible(allowsEditing: allowsEditing)
        }
    }
}

private extension OneViewContentController {
    struct ContentIntent: Equatable {
        let fileURL: URL?
        let mode: OneViewContentMode
    }

    func beginCurrentRequest(
        target: ContentIntent,
        flushingCurrentDocument: Bool = false
    ) {
        guard isViewLoaded else { return }
        loadTask?.cancel()
        requestID = UUID()
        let requestID = requestID
        pendingIntent = target

        if let targetURL = target.fileURL {
            state = .loading(targetURL)
        }
        if target.fileURL != nil {
            renderer.beginOpening { [weak self] in self?.cancelOpening() }
        }
        loadTask = Task { [weak self] in
            await self?.executeRequest(
                target,
                flushingCurrentDocument: flushingCurrentDocument,
                requestID: requestID
            )
        }
    }

    func executeRequest(
        _ target: ContentIntent,
        flushingCurrentDocument: Bool,
        requestID: UUID
    ) async {
        if flushingCurrentDocument {
            guard await prepareCurrentDocumentTransition(
                for: target,
                requestID: requestID
            ) else { return }
        }
        guard !Task.isCancelled, requestID == self.requestID else { return }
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
        finishCancellation()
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

    func prepareCurrentDocumentTransition(
        for target: ContentIntent,
        requestID: UUID
    ) async -> Bool {
        guard let controller = presentationSession.currentTextPresentation,
              let document = controller.document
        else { return true }
        guard await controller.synchronizeActiveEdits() else {
            if pendingIntent == target { pendingIntent = nil }
            presentFailure(
                for: document.url,
                message: OneViewL10n.string("error.save_before_transition")
            )
            return false
        }
        if document.isModified {
            let saved = await document.flush()
            guard requestID == self.requestID else { return false }
            guard saved else {
                if pendingIntent == target { pendingIntent = nil }
                presentFailure(
                    for: document.url,
                    message: document.saveFailureDescription
                        ?? OneViewL10n.string("error.save_before_transition")
                )
                return false
            }
        }
        if textTransitionController == nil {
            textTransitionController = controller
            controller.beginEditTransition()
        }
        guard textTransitionController === controller else { return false }
        return requestID == self.requestID && !Task.isCancelled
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
