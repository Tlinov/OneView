extension ViewerModel {
    func loadTextDocument(
        _ asset: ImageAsset,
        format: TextDocumentFormat,
        epoch: UInt64
    ) {
        loadingTask = Task { [weak self, sourceRepository] in
            do {
                let loaded = try await sourceRepository.takeText(
                    asset.url,
                    format: format
                )
                guard let self, !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else {
                    return
                }
                let existingSurface = currentTextDocument?.presentationSurface
                let document = EditableTextDocument(
                    url: asset.url,
                    format: loaded.format,
                    source: loaded.source,
                    fileSnapshot: loaded.fileSnapshot,
                    presentationSurface: existingSurface ?? TextDocumentPresentationSurface(
                        viewportMemory: textDocumentViewportMemory
                    )
                )
                let presentation = PreparedPresentation.text(document)
                if existingSurface != nil {
                    commit(.presented(asset, presentation), for: asset, epoch: epoch)
                    return
                }
                publishPendingPresentation(presentation)
                await Task.yield()
                do {
                    try await document.presentationSurface.prepare(document)
                } catch {
                    document.presentationSurface.invalidate()
                    throw error
                }
                guard !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else {
                    document.presentationSurface.invalidate()
                    return
                }
                commit(.presented(asset, presentation), for: asset, epoch: epoch)
            } catch {
                guard let self, !Task.isCancelled, isCurrent(asset: asset, epoch: epoch) else {
                    return
                }
                commit(.failed(asset, error.localizedDescription), for: asset, epoch: epoch)
            }
        }
    }

    var requiresTerminationPreparation: Bool {
        guard let document = currentTextDocument else { return false }
        return document.saveState != .saved
    }

    func prepareForTermination() async -> Bool {
        await textDocumentTransitions.prepareForTermination(currentTextDocument)
    }

    var currentTextDocument: EditableTextDocument? {
        guard case let .presented(_, .text(document)) = state else { return nil }
        return document
    }

    func transitionAfterSavingCurrentDocument(
        _ transition: @escaping @MainActor () -> Void
    ) {
        let document = currentTextDocument
        textDocumentTransitions.perform(afterSaving: document) {
            document?.freezeForTransition()
            transition()
        }
    }
}
