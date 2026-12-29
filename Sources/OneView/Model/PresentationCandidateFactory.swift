import CoreGraphics
import Foundation

/// The complete intent needed to prepare one interactive presentation.
/// Format engines receive policy here instead of reading UI or preferences.
@MainActor
package struct PresentationCandidateOptions {
    package typealias SessionFailure = @MainActor (PreparedPresentation, Error) -> Void

    package enum RasterLoad {
        case navigation
        case reload
    }

    package var requestPDFPassword: (@MainActor (_ retry: Bool) async throws -> String)?
    package var itemIndex = 0
    package var rasterMaxPixelSize = ImageRenderPolicy.prefetchMaxPixelSize
    package var rasterLoad = RasterLoad.navigation
    package var rasterAllowsProgressivePreview = false
    package var rasterSourceGeometryOverride: ImageSourceGeometry?
    package var autoplayAnimations = true
    package var autoplayVideos = false
    package var svgOpening: SVGOpeningRequest?
    package var svgScriptPolicy = SVGScriptPolicy.isolated
    package var textAllowsEditing = true
    package var textViewMode = TextDocumentViewMode.automatic
    package var draftStore: OneViewDraftStore?
    package var textPresentation: TextPresentationController?
    package var textViewportMemory = TextDocumentViewportMemory()
    package var reuseMatchingTextDocument = false
    package var sessionFailure: SessionFailure?

    package init() {}
}

/// The sole interactive family switch. It resolves the file, prepares the
/// exact format-native source, creates its native engine, and returns one
/// candidate whose first-frame proof and commit have bounded ownership.
@MainActor
package final class PresentationCandidateFactory {
    typealias BuildOverride = @MainActor (
        ImageAsset,
        PresentationCandidateOptions
    ) async throws -> PresentationCandidate

    private let resolver: PresentationResolver
    private let sourceRepository: PresentationSourceRepository
    private let rasterPipeline: RasterPipeline
    private var svgWebEnvironment: SVGWebEnvironment?
    private lazy var textWebEnvironment = TextDocumentWebEnvironment()
    private let buildOverride: BuildOverride?

    package convenience init(
        resolver: PresentationResolver,
        sourceRepository: PresentationSourceRepository,
        rasterPipeline: RasterPipeline
    ) {
        self.init(
            resolver: resolver,
            sourceRepository: sourceRepository,
            rasterPipeline: rasterPipeline,
            buildOverride: nil
        )
    }

    init(
        resolver: PresentationResolver = PresentationResolver(),
        sourceRepository: PresentationSourceRepository = .shared,
        rasterPipeline: RasterPipeline = RasterPipeline(),
        buildOverride: BuildOverride? = nil
    ) {
        self.resolver = resolver
        self.sourceRepository = sourceRepository
        self.rasterPipeline = rasterPipeline
        self.buildOverride = buildOverride
    }

    private var svgEnvironment: SVGWebEnvironment {
        if let svgWebEnvironment { return svgWebEnvironment }
        let environment = SVGWebEnvironment(memoryBudget: sourceRepository.resourceBudget)
        svgWebEnvironment = environment
        return environment
    }

    package func beginSVGOpening(
        _ url: URL, backing: CGFloat, available: CGSize, minimum: CGSize
    ) -> SVGOpeningRequest? {
        guard buildOverride == nil, url.isFileURL, url.pathExtension.lowercased() == "svg" else { return nil }
        return SVGOpeningRequest(
            url: url.standardizedFileURL, resolver: resolver, repository: sourceRepository,
            backing: backing, available: available, minimum: minimum
        )
    }

    @discardableResult
    package func anticipateSVG(scriptPolicy: SVGScriptPolicy) async -> UUID? {
        guard buildOverride == nil else { return nil }
        return await svgEnvironment.anticipateFirstPage(scriptPolicy: scriptPolicy)
    }

    package func cancelSVGPreparation(_ reservation: UUID) {
        svgWebEnvironment?.cancelReservation(reservation)
    }

    package func makeCandidate(
        for asset: ImageAsset,
        options: PresentationCandidateOptions
    ) async throws -> PresentationCandidate {
        if let buildOverride {
            return try await buildOverride(asset, options)
        }

        if let result = try await options.svgOpening?.value(for: asset.url) {
            return try await makeSVGCandidate(for: asset, options: options, source: result.source, opening: result)
        }
        let (plan, drawing) = try await Self.resolve(asset.url, using: resolver, sources: sourceRepository)
        try Task.checkCancellation()
        if plan != .svg { svgWebEnvironment?.endSequence() }
        switch plan {
        case .raster:
            return try await makeRasterCandidate(for: asset, options: options)
        case .pdf:
            return try await makePDFCandidate(for: asset, options: options)
        case .svg:
            guard let drawing else { throw PresentationPreparationError.unreadable }
            return try await makeSVGCandidate(for: asset, options: options, source: drawing)
        case .video:
            return try await makeVideoCandidate(for: asset, options: options)
        case let .text(format):
            return try await makeTextCandidate(
                for: asset,
                format: format,
                options: options
            )
        case .systemPreview:
            return try await makeSystemPreviewCandidate(for: asset, options: options)
        }
    }
}

private extension PresentationCandidateFactory {
    /// Keep the format probe and SVG read off the main actor in one trip.
    /// A pending AppKit transaction must not delay starting the file read.
    static func resolve(
        _ url: URL, using resolver: isolated PresentationResolver, sources: PresentationSourceRepository
    ) async throws -> (PresentationPlan, SVGPreparedSource?) {
        let plan = try await resolver.resolve(url)
        try Task.checkCancellation()
        guard plan == .svg else { return (plan, nil) }
        return try await (plan, sources.takeSVG(url))
    }

    func makePDFCandidate(
        for asset: ImageAsset,
        options: PresentationCandidateOptions
    ) async throws -> PresentationCandidate {
        var password: String?
        var retry = false
        while true {
            try Task.checkCancellation()
            do {
                let source = try await sourceRepository.takePDF(asset.url, password: password)
                try Task.checkCancellation()
                let controller = try await PDFPresentationController.load(
                    source, pageIndex: options.itemIndex, password: password
                )
                return PresentationCandidate(
                    asset: asset,
                    presentation: .pdf(controller),
                    preparation: { try await controller.prepare() },
                    commit: { controller.activate() }
                )
            } catch PresentationPreparationError.passwordProtected {
                guard let request = options.requestPDFPassword
                else { throw PresentationPreparationError.passwordProtected }
                password = try await request(retry)
                retry = true
            }
        }
    }

    func makeSVGCandidate(
        for asset: ImageAsset,
        options: PresentationCandidateOptions,
        source: SVGPreparedSource,
        opening: SVGOpeningRequest.Result? = nil
    ) async throws -> PresentationCandidate {
        let environment = svgEnvironment
        let vector = source.vector.map {
            SVGVectorSurface(source: $0, budget: sourceRepository.resourceBudget, opening: opening)
        }
        let openingImage: CGImage? = if source.usesOpeningImage {
            await SVGOpeningImageCache.shared.image(for: SVGOpeningImage.cacheKey(for: source))
        } else {
            nil
        }
        try Task.checkCancellation()
        let controller = SVGPresentationController(
            source: source,
            autoplay: options.autoplayAnimations,
            scriptPolicy: options.svgScriptPolicy,
            webEnvironment: environment,
            openingImage: openingImage,
            vectorSurface: vector
        )
        let sessionFailure = options.sessionFailure
        controller.onSessionFailure { [weak controller] error in
            guard let controller else { return }
            sessionFailure?(.svg(controller), error)
        }
        return PresentationCandidate(
            asset: asset,
            presentation: .svg(controller),
            preparation: { try await controller.prepare() }
        )
    }

    func makeVideoCandidate(
        for asset: ImageAsset,
        options: PresentationCandidateOptions
    ) async throws -> PresentationCandidate {
        let source = try await sourceRepository.takeVideo(asset.url)
        try Task.checkCancellation()
        let controller = VideoPlaybackController.load(source)
        return PresentationCandidate(
            asset: asset,
            presentation: .video(controller),
            preparation: { try await controller.prepare() },
            commit: {
                if options.autoplayVideos { controller.play() }
            }
        )
    }

    func makeSystemPreviewCandidate(
        for asset: ImageAsset,
        options: PresentationCandidateOptions
    ) async throws -> PresentationCandidate {
        let source = try await sourceRepository.takeSystemPreview(asset.url)
        try Task.checkCancellation()
        let controller = SystemPreviewController(
            url: asset.url,
            autoplay: options.autoplayVideos,
            sourceGeometry: source.sourceGeometry,
            sourceFingerprint: source.sourceFingerprint,
            warmFrame: source.warmFrame
        )
        return PresentationCandidate(
            asset: asset,
            presentation: .systemPreview(controller),
            preparation: { try await controller.prepare() },
            commit: { controller.commit() }
        )
    }

    func makeRasterCandidate(
        for asset: ImageAsset,
        options: PresentationCandidateOptions
    ) async throws -> PresentationCandidate {
        let decoded = try await decodeRaster(for: asset, options: options)
        try Task.checkCancellation()
        let exactDecode = stabilizeRasterGeometry(decoded, options: options)
        let playback = RasterPlaybackSession(
            autoplay: exactDecode.isAnimated && options.autoplayAnimations
        )
        if exactDecode.isAnimated { playback.accept(exactDecode.frame) }
        let presentation = PreparedPresentation.raster(RasterPresentation(
            decode: exactDecode,
            playbackSession: playback
        ))
        return PresentationCandidate(
            prepared: asset,
            presentation: presentation
        )
    }

    func decodeRaster(
        for asset: ImageAsset,
        options: PresentationCandidateOptions
    ) async throws -> RasterDecode {
        switch options.rasterLoad {
        case .navigation:
            if let cached = await navigationRasterPreview(for: asset, options: options) {
                return cached
            }
            return try await rasterPipeline.decode(
                asset,
                frameIndex: options.itemIndex,
                maxPixelSize: options.rasterMaxPixelSize
            )
        case .reload:
            return try await rasterPipeline.reload(
                asset,
                frameIndex: options.itemIndex,
                maxPixelSize: options.rasterMaxPixelSize
            )
        }
    }

    func navigationRasterPreview(
        for asset: ImageAsset,
        options: PresentationCandidateOptions
    ) async -> RasterDecode? {
        guard options.rasterAllowsProgressivePreview else { return nil }
        return await cachedRasterCandidate(for: asset, options: options)
    }

    func cachedRasterCandidate(
        for asset: ImageAsset,
        options: PresentationCandidateOptions
    ) async -> RasterDecode? {
        if let exact = await rasterPipeline.cachedDecoded(
            asset,
            frameIndex: options.itemIndex,
            satisfying: options.rasterMaxPixelSize
        ) {
            return exact
        }
        return await rasterPipeline.cachedPreview(
            asset,
            frameIndex: options.itemIndex
        )
    }

    func stabilizeRasterGeometry(
        _ decoded: RasterDecode,
        options: PresentationCandidateOptions
    ) -> RasterDecode {
        guard let geometry = options.rasterSourceGeometryOverride,
              decoded.sourceGeometry.isInferred
        else { return decoded }
        return decoded.replacingSourceGeometry(geometry)
    }

    func makeTextCandidate(
        for asset: ImageAsset,
        format: TextDocumentFormat,
        options: PresentationCandidateOptions
    ) async throws -> PresentationCandidate {
        if let reused = reusedTextCandidate(for: asset, options: options) {
            return reused
        }
        let loaded: TextDocumentLoader.LoadedDocument
        do {
            loaded = try await sourceRepository.takeText(asset.url, format: format)
        } catch {
            guard isTextDecodingFailure(error) else { throw error }
            return try await makeSystemPreviewCandidate(for: asset, options: options)
        }
        try Task.checkCancellation()
        return loadedTextCandidate(
            loaded,
            for: asset,
            options: options
        )
    }

    func reusedTextCandidate(
        for asset: ImageAsset,
        options: PresentationCandidateOptions
    ) -> PresentationCandidate? {
        guard options.reuseMatchingTextDocument,
              let controller = options.textPresentation,
              controller.document?.url.standardizedFileURL == asset.url.standardizedFileURL
        else { return nil }
        installTextFailureHandler(on: controller, options: options)
        return PresentationCandidate(
            prepared: asset,
            presentation: .text(controller),
            mountsPendingSurface: false,
            commit: {
                controller.endEditTransition(
                    allowsEditing: options.textAllowsEditing
                )
                controller.update(
                    allowsEditing: options.textAllowsEditing,
                    behavior: .staging
                )
            },
            discard: {}
        )
    }

    func loadedTextCandidate(
        _ loaded: TextDocumentLoader.LoadedDocument,
        for asset: ImageAsset,
        options: PresentationCandidateOptions
    ) -> PresentationCandidate {
        let document = EditableTextDocument(
            url: asset.url,
            format: loaded.format,
            source: loaded.source,
            fileSnapshot: loaded.fileSnapshot,
            draftStore: options.draftStore
        )
        let reusesController = options.textPresentation != nil
        let controller = options.textPresentation ?? TextPresentationController(
            viewportMemory: options.textViewportMemory,
            webEnvironment: textWebEnvironment
        )
        installTextFailureHandler(on: controller, options: options)
        return PresentationCandidate(
            asset: asset,
            presentation: .text(controller),
            mountsPendingSurface: !reusesController,
            preparation: {
                try await controller.prepareReplacement(
                    document,
                    allowsEditing: options.textAllowsEditing,
                    viewMode: options.textViewMode
                )
            },
            commitPreparation: {
                try await controller.acknowledgePreparedReplacement(document)
            },
            commit: {
                try controller.completePreparedReplacement(document)
                controller.update(
                    allowsEditing: options.textAllowsEditing,
                    behavior: .staging
                )
            },
            discard: {
                await controller.discardPreparedReplacement()
                if !reusesController { controller.invalidate() }
            }
        )
    }

    func installTextFailureHandler(
        on controller: TextPresentationController,
        options: PresentationCandidateOptions
    ) {
        let sessionFailure = options.sessionFailure
        controller.onSessionFailure { [weak controller] error in
            guard let controller else { return }
            sessionFailure?(.text(controller), error)
        }
    }
}

private func isTextDecodingFailure(_ error: Error) -> Bool {
    let error = error as NSError
    return error.domain == NSCocoaErrorDomain
        && error.code == CocoaError.fileReadInapplicableStringEncoding.rawValue
}
