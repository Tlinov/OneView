import Foundation
import OneView

extension ViewerModel {
    /// Identity of the file whose native surface has actually been accepted.
    /// During a mount handoff the published lifecycle state already belongs to
    /// B, while this context deliberately continues to describe visible A.
    struct VisibleFileContext {
        let asset: ImageAsset
        let browsingSessionID: UUID
        let catalogIndex: Int?
        let catalogCount: Int

        var position: Int? {
            catalogIndex.map { $0 + 1 }
        }

        var allowsMutation: Bool {
            catalogIndex != nil
        }
    }

    var visibleFileState: State {
        presentationHandoff?.previousState ?? state
    }

    var visibleFileContext: VisibleFileContext? {
        visibleFileContext(state: state, presentationHandoff: presentationHandoff)
    }

    func visibleFileContext(
        state: State,
        presentationHandoff: PresentationHandoff?
    ) -> VisibleFileContext? {
        guard let asset = fileAsset(in: presentationHandoff?.previousState ?? state) else {
            return nil
        }
        return VisibleFileContext(
            asset: asset,
            browsingSessionID: browsingSessionID,
            catalogIndex: visiblePosition(for: asset),
            catalogCount: catalog.count
        )
    }

    func rememberAcceptedEntry(_ entry: FileEntryIdentity?, for asset: ImageAsset) {
        let previous = fileAsset(in: visibleFileState)?.presentationSessionID
        acceptedEntries = acceptedEntries.filter { $0.key == previous }
        acceptedEntries[asset.presentationSessionID] = entry
    }

    private func visiblePosition(for asset: ImageAsset) -> Int? {
        if selectedAsset?.presentationSessionID == asset.presentationSessionID { return selectedIndex }
        if let positionLookup, positionLookup.id == asset.presentationSessionID,
           positionLookup.url == asset.url { return positionLookup.index }
        let index = catalogIndex(matching: asset, in: catalog)
        positionLookup = CatalogPosition(id: asset.presentationSessionID, url: asset.url, index: index)
        return index
    }

    func fileMutationTarget(for asset: ImageAsset) -> FileMutationTarget? {
        guard let context = visibleFileContext,
              context.allowsMutation,
              context.asset.presentationSessionID == asset.presentationSessionID,
              context.asset.url.standardizedFileURL == asset.url.standardizedFileURL
        else { return nil }
        var target = FileMutationTarget(
            asset: context.asset,
            browsingSessionID: context.browsingSessionID,
            entry: acceptedEntries[asset.presentationSessionID]
        )
        if case let .presented(_, .pdf(pdf)) = visibleFileState {
            target.pdfFingerprint = pdf.acceptedFileFingerprint
        }
        return target
    }

    func canManageFile(_ asset: ImageAsset) -> Bool {
        fileMutationTarget(for: asset) != nil
    }

    func visibleTextPresentation(for target: FileMutationTarget) -> TextPresentationController? {
        textPresentation(matching: target, in: visibleFileState)
    }

    func prepareForFileMutation(_ target: FileMutationTarget) async -> Bool {
        if case let .presented(_, .pdf(pdf)) = visibleFileState { pdf.saveReadingPosition() }
        guard let presentation = textPresentation(matching: target, in: visibleFileState) else {
            return true
        }
        return await presentation.prepareForFileMutation()
    }

    func prepareForFileMutation(_ asset: ImageAsset) async -> Bool {
        guard let target = fileMutationTarget(for: asset) else { return false }
        return await prepareForFileMutation(target)
    }

    @discardableResult
    func accept(_ mutation: FileMutation) -> Bool {
        switch mutation {
        case let .moved(target, destinationURL):
            acceptMovedFile(target, to: destinationURL)
        case let .removed(target):
            acceptRemovedFile(target)
        }
    }

    @discardableResult
    func acceptMovedFile(_ asset: ImageAsset, to destinationURL: URL) -> Bool {
        guard let target = fileMutationTarget(for: asset) else { return false }
        return accept(.moved(target, destinationURL: destinationURL))
    }

    @discardableResult
    func acceptRemovedFile(_ asset: ImageAsset) -> Bool {
        guard let target = fileMutationTarget(for: asset) else { return false }
        return accept(.removed(target))
    }
}

private extension ViewerModel {
    func acceptMovedFile(_ target: FileMutationTarget, to destinationURL: URL) -> Bool {
        let destinationURL = destinationURL.standardizedFileURL
        pageMemory.rename(from: target.sourceURL, to: destinationURL)
        textDocumentViewportMemory.rename(from: target.sourceURL, to: destinationURL)

        guard browsingSessionID == target.browsingSessionID,
              let targetIndex = catalogIndex(matching: target.asset, in: catalog)
        else { return false }

        let movedAsset = target.asset.moved(to: destinationURL)
        // The rollback snapshot must include filesystem mutations which already succeeded.
        if var origin = openingOrigin, let oldIndex = catalogIndex(matching: target.asset, in: origin.catalog) {
            origin.catalog[oldIndex] = movedAsset
            openingOrigin = origin
        }
        var nextCatalog = catalog
        nextCatalog[targetIndex] = movedAsset
        publishCatalog(nextCatalog)

        if var handoff = presentationHandoff, state(handoff.previousState, matches: target) {
            handoff.previousState = moving(handoff.previousState, to: movedAsset)
            publishPresentationHandoff(handoff)
        } else if state(state, matches: target) {
            publishState(moving(state, to: movedAsset))
            resumeMovedRasterIfNeeded(movedAsset)
        }
        return true
    }

    func acceptRemovedFile(_ target: FileMutationTarget) -> Bool {
        pageMemory.forget(target.sourceURL)
        PDFReadingPositionStore.shared.forget(target.sourceURL)
        textDocumentViewportMemory.forget(target.sourceURL)

        guard browsingSessionID == target.browsingSessionID,
              let removedIndex = catalogIndex(matching: target.asset, in: catalog)
        else { return false }

        cancelCatalogDiscovery()
        openingOrigin = nil
        let mountedState = visibleFileState
        let targetWasVisible = state(mountedState, matches: target)
        let selectedIntent = selectedAsset
        let knownFailure = replacementFailure

        var nextCatalog = catalog
        nextCatalog.remove(at: removedIndex)
        publishCatalog(nextCatalog)

        let successorIndex: Int? = if let selectedIntent, !asset(selectedIntent, matches: target) {
            catalogIndex(matching: selectedIntent, in: nextCatalog)
        } else if nextCatalog.isEmpty {
            nil
        } else {
            min(removedIndex, nextCatalog.count - 1)
        }
        publishSelectedIndex(successorIndex)

        guard targetWasVisible else { return true }

        let successor = successorIndex.map { nextCatalog[$0] }
        let successorFailure = knownFailure.flatMap { failure in
            catalogIndex(matching: failure.asset, in: nextCatalog) == successorIndex ? failure : nil
        }
        if let successor, let successorFailure {
            let cleanup = beginFileRemovalCleanup(
                replacingStateWith: .failed(successor, successorFailure.message)
            )
            resetFrames()
            finishRemoval(
                cleanup: cleanup,
                retiring: mountedState,
                target: target,
                successor: nil
            )
            return true
        }

        let cleanup = beginFileRemovalCleanup(replacingStateWith: .empty)
        resetFrames()
        if let successor { publishPendingAsset(successor) }
        finishRemoval(
            cleanup: cleanup,
            retiring: mountedState,
            target: target,
            successor: successor
        )
        return true
    }

    func finishRemoval(
        cleanup: Task<Void, Never>,
        retiring mountedState: State,
        target: FileMutationTarget,
        successor: ImageAsset?
    ) {
        Task { @MainActor [weak self] in
            await cleanup.value
            self?.invalidatePresentation(in: mountedState)
            guard let self, let successor,
                  browsingSessionID == target.browsingSessionID,
                  let index = catalog.firstIndex(where: {
                      $0.presentationSessionID == successor.presentationSessionID
                  }),
                  selectedIndex == index
            else { return }
            activateSelection(at: index)
        }
    }

    func moving(_ state: State, to asset: ImageAsset) -> State {
        switch state {
        case let .presented(_, presentation):
            if case let .raster(raster) = presentation {
                return .presented(asset, .raster(movedRaster(raster, to: asset)))
            }
            move(presentation, to: asset.url)
            return .presented(asset, presentation)
        case let .failed(_, message):
            return .failed(asset, message)
        case .empty:
            return .empty
        }
    }

    func move(_ presentation: PreparedPresentation, to url: URL) {
        switch presentation {
        case let .svg(svg):
            svg.move(to: url)
        case let .pdf(pdf):
            pdf.move(to: url)
        case let .text(text):
            text.acceptRenamedURL(url)
        case let .systemPreview(preview):
            preview.move(to: url)
        case let .video(video):
            video.move(to: url)
        case .raster:
            break
        }
    }

    func invalidatePresentation(in state: State) {
        guard case let .presented(_, presentation) = state else { return }
        presentation.invalidate()
    }

    func textPresentation(
        matching target: FileMutationTarget,
        in state: State
    ) -> TextPresentationController? {
        guard self.state(state, matches: target),
              case let .presented(_, .text(presentation)) = state
        else { return nil }
        return presentation
    }

    func state(_ state: State, matches target: FileMutationTarget) -> Bool {
        guard let stateAsset = fileAsset(in: state) else { return false }
        return asset(stateAsset, matches: target)
    }

    func asset(_ asset: ImageAsset, matches target: FileMutationTarget) -> Bool {
        asset.presentationSessionID == target.asset.presentationSessionID
            && asset.url.standardizedFileURL == target.sourceURL
    }

    func fileAsset(in state: State) -> ImageAsset? {
        switch state {
        case let .presented(asset, _), let .failed(asset, _):
            asset
        case .empty:
            nil
        }
    }

    func catalogIndex(matching asset: ImageAsset, in catalog: [ImageAsset]) -> Int? {
        if let exact = catalog.firstIndex(where: {
            $0.presentationSessionID == asset.presentationSessionID
        }) {
            return exact
        }
        // Catalog entries are normalized once at creation. Never standardize
        // every URL on every title, toolbar, or accessibility update.
        let sourceURL = asset.url
        var position: Int?
        for index in catalog.indices where catalog[index].url == sourceURL {
            guard position == nil else { return nil }
            position = index
        }
        return position
    }
}
