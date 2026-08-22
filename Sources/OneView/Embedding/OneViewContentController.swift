import AppKit
import SwiftUI
import WebKit

/// A window-free OneView surface for cards and other native containers.
/// The host owns activation and sizing; this controller owns exactly one file.
@MainActor
public final class OneViewContentController: NSViewController {
    public private(set) var fileURL: URL?
    public private(set) var mode: OneViewContentMode
    public private(set) var state: OneViewContentState = .empty {
        didSet { stateDidChange?(state) }
    }

    public var stateDidChange: ((OneViewContentState) -> Void)?

    private let previewService: OneViewPreviewService
    private let presentationResolver = PresentationResolver()
    private var requestID = UUID()
    private var loadTask: Task<Void, Never>?
    private var hostedController: NSViewController?
    private var currentDocument: EditableTextDocument?
    private var currentDocumentURL: URL?
    private var videoPlayback: VideoPlaybackController?
    private var svgPresentation: SVGPresentationController?
    private var pdfPresentation: PDFPresentationController?
    private var systemPreviewPresentation: SystemPreviewController?
    private weak var preparationHost: PresentationPreparationHostView?

    public init(
        fileURL: URL? = nil,
        mode: OneViewContentMode = .preview,
        previewService: OneViewPreviewService = .shared
    ) {
        self.fileURL = fileURL?.standardizedFileURL
        self.mode = mode
        self.previewService = previewService
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override public func loadView() {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        self.view = view
        beginCurrentRequest()
    }

    override public func viewDidDisappear() {
        super.viewDidDisappear()
        suspend()
    }

    public func setFileURL(_ fileURL: URL?) {
        let normalized = fileURL?.standardizedFileURL
        guard normalized != self.fileURL else { return }
        self.fileURL = normalized
        beginCurrentRequest(flushingCurrentDocument: true)
    }

    public func setMode(_ mode: OneViewContentMode) {
        guard mode != self.mode else { return }
        let shouldFlush = self.mode == .edit && mode != .edit
        self.mode = mode
        beginCurrentRequest(flushingCurrentDocument: shouldFlush)
    }

    @discardableResult
    public func save() async -> Bool {
        guard let currentDocument else { return true }
        return await currentDocument.flush()
    }

    public func suspend() {
        loadTask?.cancel()
        loadTask = nil
        videoPlayback?.pause()
        svgPresentation?.pause()
        stopWebLoading(in: viewIfLoaded)
    }

    private func beginCurrentRequest(flushingCurrentDocument: Bool = false) {
        guard isViewLoaded else { return }
        loadTask?.cancel()
        videoPlayback?.pause()
        svgPresentation?.invalidate()
        svgPresentation = nil
        pdfPresentation?.invalidate()
        pdfPresentation = nil
        systemPreviewPresentation?.invalidate()
        systemPreviewPresentation = nil
        preparationHost?.removeFromSuperview()
        requestID = UUID()
        let requestID = requestID
        let targetURL = fileURL
        let targetMode = mode
        if let targetURL {
            state = .loading(targetURL)
            presentLoading()
        } else {
            state = .empty
        }
        loadTask = Task { [weak self] in
            guard let self else { return }
            if flushingCurrentDocument, let currentDocument, currentDocument.isModified {
                let saved = await currentDocument.flush()
                if !saved {
                    guard requestID == self.requestID else { return }
                    presentFailure(
                        for: currentDocument.url,
                        message: currentDocument.saveFailureDescription
                            ?? "Не удалось сохранить изменения перед переходом."
                    )
                    return
                }
            }
            guard !Task.isCancelled, requestID == self.requestID else { return }
            await load(targetURL, mode: targetMode, requestID: requestID)
        }
    }

    private func load(
        _ fileURL: URL?,
        mode: OneViewContentMode,
        requestID: UUID
    ) async {
        guard let fileURL else {
            clearRepresentation()
            state = .empty
            return
        }
        do {
            switch mode {
            case .preview:
                let frame = try await previewService.preview(
                    for: fileURL,
                    maximumPixelDimension: previewPixelBudget
                )
                try Task.checkCancellation()
                guard requestID == self.requestID else { return }
                presentPreview(frame, fileURL: fileURL)
            case .read, .edit:
                try await loadInteractive(fileURL, mode: mode, requestID: requestID)
            }
            guard requestID == self.requestID else { return }
            state = .ready(fileURL)
        } catch is CancellationError {
            return
        } catch {
            guard requestID == self.requestID else { return }
            presentFailure(for: fileURL, message: error.localizedDescription)
        }
    }

    private func loadInteractive(
        _ fileURL: URL,
        mode: OneViewContentMode,
        requestID: UUID
    ) async throws {
        switch try await presentationResolver.resolve(fileURL) {
        case .raster:
            try await loadRaster(fileURL, requestID: requestID)
        case .pdf:
            try await loadPDF(fileURL, requestID: requestID)
        case .svg:
            try await loadSVG(fileURL, requestID: requestID)
        case .video:
            try await loadVideo(fileURL, requestID: requestID)
        case let .text(format):
            try await loadText(fileURL, format: format, allowsEditing: mode == .edit, requestID: requestID)
        case .systemPreview:
            try await loadSystemPreview(fileURL, requestID: requestID)
        }
    }

    private func loadRaster(_ fileURL: URL, requestID: UUID) async throws {
        let frame = try await previewService.preview(
            for: fileURL,
            maximumPixelDimension: interactivePixelBudget
        )
        try Task.checkCancellation()
        guard requestID == self.requestID else { return }
        presentImageReader(frame, fileURL: fileURL)
    }

    private func loadSVG(_ fileURL: URL, requestID: UUID) async throws {
        let document = try await SVGDocumentLoader.load(fileURL)
        try Task.checkCancellation()
        guard requestID == self.requestID else { return }
        let presentation = SVGPresentationController(document: document, autoplay: true)
        svgPresentation = presentation
        stageSVG(presentation)
        do {
            try await presentation.prepare()
        } catch {
            discardSVG(presentation)
            throw error
        }
        guard !Task.isCancelled, requestID == self.requestID else {
            discardSVG(presentation)
            return
        }
        presentSVGReader(presentation)
    }

    private func loadPDF(_ fileURL: URL, requestID: UUID) async throws {
        let presentation = try await PDFPresentationController.load(fileURL, pageIndex: 0)
        try Task.checkCancellation()
        guard requestID == self.requestID else {
            presentation.invalidate()
            return
        }
        pdfPresentation = presentation
        stage(.pdf(presentation), sourceSize: presentation.sourceGeometry.size)
        do {
            try await presentation.prepare()
        } catch {
            discardPDF(presentation)
            throw error
        }
        guard !Task.isCancelled, requestID == self.requestID else {
            discardPDF(presentation)
            return
        }
        presentPDFReader(presentation)
    }

    private func loadVideo(_ fileURL: URL, requestID: UUID) async throws {
        let playback = try await VideoPlaybackController.load(fileURL)
        try Task.checkCancellation()
        guard requestID == self.requestID else {
            playback.invalidate()
            return
        }
        videoPlayback?.invalidate()
        videoPlayback = playback
        stage(.video(playback), sourceSize: playback.pixelSize)
        do {
            try await playback.prepare()
        } catch {
            discardVideo(playback)
            throw error
        }
        guard !Task.isCancelled, requestID == self.requestID else {
            discardVideo(playback)
            return
        }
        presentVideoReader(playback)
    }

    private func loadSystemPreview(_ fileURL: URL, requestID: UUID) async throws {
        let presentation = SystemPreviewController(url: fileURL, autoplay: false)
        systemPreviewPresentation = presentation
        stage(.systemPreview(presentation), sourceSize: presentation.sourceGeometry.size)
        do {
            try await presentation.prepare()
        } catch {
            discardSystemPreview(presentation)
            throw error
        }
        guard !Task.isCancelled, requestID == self.requestID else {
            discardSystemPreview(presentation)
            return
        }
        presentSystemPreviewReader(presentation)
    }

    private func loadText(
        _ fileURL: URL,
        format: TextDocumentFormat,
        allowsEditing: Bool,
        requestID: UUID
    ) async throws {
        let document: EditableTextDocument
        let requiresPreparation: Bool
        if currentDocumentURL == fileURL, let currentDocument {
            document = currentDocument
            requiresPreparation = false
        } else {
            let loaded = try await TextDocumentLoader.loadDocument(fileURL)
            try Task.checkCancellation()
            guard requestID == self.requestID else { return }
            document = EditableTextDocument(
                url: fileURL,
                format: format,
                source: loaded.source,
                fileSnapshot: loaded.fileSnapshot
            )
            currentDocument = document
            currentDocumentURL = fileURL
            requiresPreparation = true
        }
        if requiresPreparation {
            stage(.text(document), sourceSize: CGSize(width: 720, height: 520))
            do {
                try await document.presentationSurface.prepare(
                    document,
                    allowsEditing: allowsEditing
                )
            } catch {
                discardText(document)
                throw error
            }
            guard !Task.isCancelled, requestID == self.requestID else {
                discardText(document)
                return
            }
        }
        presentTextReader(document, allowsEditing: allowsEditing)
    }
}

private extension OneViewContentController {
    private func discardSVG(_ presentation: SVGPresentationController) {
        presentation.invalidate()
        guard svgPresentation === presentation else { return }
        svgPresentation = nil
        preparationHost?.removeFromSuperview()
    }

    private func discardPDF(_ presentation: PDFPresentationController) {
        presentation.invalidate()
        guard pdfPresentation === presentation else { return }
        pdfPresentation = nil
        preparationHost?.removeFromSuperview()
    }

    private func discardVideo(_ playback: VideoPlaybackController) {
        playback.invalidate()
        guard videoPlayback === playback else { return }
        videoPlayback = nil
        preparationHost?.removeFromSuperview()
    }

    private func discardText(_ document: EditableTextDocument) {
        document.presentationSurface.invalidate()
        guard currentDocument === document else { return }
        currentDocument = nil
        currentDocumentURL = nil
        preparationHost?.removeFromSuperview()
    }

    private func discardSystemPreview(_ presentation: SystemPreviewController) {
        presentation.invalidate()
        guard systemPreviewPresentation === presentation else { return }
        systemPreviewPresentation = nil
        preparationHost?.removeFromSuperview()
    }

    private var previewPixelBudget: Int {
        pixelBudget(minimum: 512, maximum: 2048)
    }

    private var interactivePixelBudget: Int {
        pixelBudget(minimum: 1024, maximum: 4096)
    }

    private func pixelBudget(minimum: Int, maximum: Int) -> Int {
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        let extent = max(view.bounds.width, view.bounds.height) * scale
        return min(max(Int(ceil(extent)), minimum), maximum)
    }
}

private extension OneViewContentController {
    private func presentPreview(_ frame: OneViewPreviewFrame, fileURL: URL) {
        discardInteractiveMediaIfNeeded(for: fileURL)
        let imageView = NSImageView()
        imageView.image = NSImage(cgImage: frame.image, size: frame.sourceSize)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.animates = false
        imageView.setAccessibilityRole(.image)
        imageView.setAccessibilityLabel(fileURL.lastPathComponent)
        show(imageView)
    }

    private func presentImageReader(_ frame: OneViewPreviewFrame, fileURL: URL) {
        discardInteractiveMediaIfNeeded(for: fileURL)
        let scrollView = ImageCanvasScrollView()
        scrollView.drawsBackground = false
        let imageView = CanvasImageView()
        imageView.displayedImage = frame.image
        imageView.assetURL = fileURL
        imageView.setAccessibilityRole(.image)
        imageView.setAccessibilityLabel(fileURL.lastPathComponent)
        scrollView.documentView = imageView
        show(scrollView)
        scrollView.updateImagePointSize(frame.sourceSize)
        scrollView.fitImage()
    }

    private func stageSVG(_ presentation: SVGPresentationController) {
        stage(.svg(presentation), sourceSize: presentation.document.sourceGeometry.size)
    }

    private func stage(_ presentation: PreparedPresentation, sourceSize: CGSize) {
        let stagingBounds = if view.bounds.width > 0, view.bounds.height > 0 {
            view.bounds
        } else {
            CGRect(origin: .zero, size: sourceSize)
        }
        let host = PresentationPreparationHostView(frame: stagingBounds)
        host.autoresizingMask = [.width, .height]
        host.mount(presentation)
        view.addSubview(host, positioned: .below, relativeTo: view.subviews.first)
        preparationHost = host
    }

    private func presentSVGReader(_ presentation: SVGPresentationController) {
        videoPlayback?.invalidate()
        videoPlayback = nil
        preparationHost?.removeFromSuperview()
        let scrollView = ImageCanvasScrollView()
        scrollView.drawsBackground = false
        scrollView.contentScalingMode = .documentResize
        presentation.canvasView.inputSurface.performWindowDrag = { _ in }
        scrollView.documentView = presentation.canvasView
        show(scrollView)
        scrollView.updateImagePointSize(presentation.document.sourceGeometry.size)
        scrollView.fitImage()
    }

    private func presentPDFReader(_ presentation: PDFPresentationController) {
        videoPlayback?.invalidate()
        videoPlayback = nil
        preparationHost?.removeFromSuperview()
        let scrollView = ImageCanvasScrollView()
        scrollView.drawsBackground = false
        scrollView.contentScalingMode = .documentResize
        scrollView.documentView = presentation.canvasView
        scrollView.navigatePagesVertically = { [weak presentation, weak scrollView] direction in
            guard let presentation else { return }
            let offset = direction == .next ? 1 : -1
            guard presentation.selectPage(at: presentation.pageIndex + offset) else { return }
            scrollView?.updateImagePointSize(presentation.sourceGeometry.size)
        }
        scrollView.canNavigatePagesVertically = { [weak presentation] direction in
            guard let presentation else { return false }
            let target = presentation.pageIndex + (direction == .next ? 1 : -1)
            return target >= 0 && target < presentation.pageCount
        }
        scrollView.verticalPageNavigationEnabled = true
        show(scrollView)
        scrollView.updateImagePointSize(presentation.sourceGeometry.size)
        scrollView.fitImage()
    }

    private func presentVideoReader(_ playback: VideoPlaybackController) {
        if videoPlayback !== playback {
            videoPlayback?.invalidate()
        }
        videoPlayback = playback
        preparationHost?.removeFromSuperview()
        playback.canvasView.singleClick = { [weak playback] in playback?.togglePlayback() }
        show(playback.canvasView)
    }

    private func presentSystemPreviewReader(_ presentation: SystemPreviewController) {
        videoPlayback?.invalidate()
        videoPlayback = nil
        preparationHost?.removeFromSuperview()
        let scrollView = ImageCanvasScrollView()
        scrollView.drawsBackground = false
        scrollView.contentScalingMode = .documentResize
        scrollView.documentView = presentation.canvasView
        show(scrollView)
        scrollView.updateImagePointSize(presentation.sourceGeometry.size)
        scrollView.fitImage()
    }

    private func presentTextReader(
        _ document: EditableTextDocument,
        allowsEditing: Bool
    ) {
        videoPlayback?.invalidate()
        videoPlayback = nil
        let controller = NSHostingController(
            rootView: TextDocumentCanvas(
                document: document,
                allowsEditing: allowsEditing
            )
        )
        show(controller)
    }

    private func presentLoading() {
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .small
        indicator.startAnimation(nil)
        showCentered(indicator)
    }

    private func presentFailure(for fileURL: URL, message: String) {
        let label = NSTextField(wrappingLabelWithString: message)
        label.alignment = .center
        label.textColor = .secondaryLabelColor
        label.maximumNumberOfLines = 4
        label.setAccessibilityLabel("\(fileURL.lastPathComponent): \(message)")
        showCentered(label, width: 320)
        state = .failed(fileURL, message)
    }

    private func show(_ child: NSViewController) {
        removeHostedController()
        addChild(child)
        hostedController = child
        install(child.view)
    }

    private func show(_ contentView: NSView) {
        removeHostedController()
        install(contentView)
    }

    private func install(_ contentView: NSView) {
        view.subviews.forEach { $0.removeFromSuperview() }
        contentView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(contentView)
        NSLayoutConstraint.activate([
            contentView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentView.topAnchor.constraint(equalTo: view.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func showCentered(_ contentView: NSView, width: CGFloat? = nil) {
        removeHostedController()
        view.subviews.forEach { $0.removeFromSuperview() }
        contentView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(contentView)
        var constraints = [
            contentView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            contentView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ]
        if let width {
            constraints.append(contentView.widthAnchor.constraint(lessThanOrEqualToConstant: width))
        }
        NSLayoutConstraint.activate(constraints)
    }

    private func discardInteractiveMediaIfNeeded(for fileURL: URL) {
        videoPlayback?.invalidate()
        videoPlayback = nil
        if currentDocumentURL != fileURL {
            currentDocument?.presentationSurface.invalidate()
            currentDocument = nil
            currentDocumentURL = nil
        }
    }

    private func clearRepresentation() {
        videoPlayback?.invalidate()
        videoPlayback = nil
        svgPresentation?.invalidate()
        svgPresentation = nil
        pdfPresentation?.invalidate()
        pdfPresentation = nil
        systemPreviewPresentation?.invalidate()
        systemPreviewPresentation = nil
        preparationHost = nil
        currentDocument?.presentationSurface.invalidate()
        currentDocument = nil
        currentDocumentURL = nil
        removeHostedController()
        view.subviews.forEach { $0.removeFromSuperview() }
    }

    private func removeHostedController() {
        hostedController?.view.removeFromSuperview()
        hostedController?.removeFromParent()
        hostedController = nil
    }

    private func stopWebLoading(in view: NSView?) {
        guard let view else { return }
        if let webView = view as? WKWebView {
            webView.stopLoading()
        }
        view.subviews.forEach(stopWebLoading)
    }
}

private extension EditableTextDocument {
    var saveFailureDescription: String? {
        if case let .failed(message) = saveState { return message }
        return nil
    }
}
