import Foundation
import OneView

extension ViewerModel {
    func commit(
        _ nextState: State,
        for asset: ImageAsset,
        epoch: UInt64,
        refinementDemand: Int? = nil
    ) {
        guard isCurrent(asset: asset, epoch: epoch) else { return }
        publishReplacementFailure(nil)

        let retainsCurrentPresentation: Bool = if case let .presented(
            _, currentPresentation
        ) = state, case let .presented(_, nextPresentation) = nextState {
            currentPresentation.sharesLifecycleOwner(with: nextPresentation)
        } else {
            false
        }
        let signposter = PresentationInstrumentation.signposter
        let commitInterval = retainsCurrentPresentation ? nil : signposter.beginInterval(
            "CommitPresentation",
            id: signposter.makeSignpostID()
        )
        let updateInterval = retainsCurrentPresentation ? signposter.beginInterval(
            "UpdatePresentation",
            id: signposter.makeSignpostID()
        ) : nil
        defer {
            if let commitInterval { signposter.endInterval("CommitPresentation", commitInterval) }
            if let updateInterval { signposter.endInterval("UpdatePresentation", updateInterval) }
        }

        let previousState = state
        let nextIsPresented = if case .presented = nextState { true } else { false }
        let candidateNeedsMountHandoff = presentationMountReceiptsRequired
            && pendingCandidate?.state == .committed
            && !retainsCurrentPresentation
            && nextIsPresented
        if candidateNeedsMountHandoff {
            publishPresentationHandoff(PresentationHandoff(
                assetID: asset.id,
                presentationSessionID: asset.presentationSessionID,
                previousState: previousState,
                stateToDisplayInterval: signposter.beginInterval(
                    "StateToDisplayPresentation",
                    id: signposter.makeSignpostID()
                ),
                refinementDemand: refinementDemand
            ))
            publishState(nextState)
            finishPendingLoad(of: asset)
            return
        }

        publishState(nextState)
        if let pendingCandidate {
            publishPendingCandidate(nil)
            if pendingCandidate.state != .committed { presentationRetirement.retire(pendingCandidate) }
        }
        invalidatePreviousPresentation(previousState, retainedByNext: retainsCurrentPresentation)
        finishPendingLoad(of: asset)
        if !retainsCurrentPresentation, nextIsPresented { consumePendingNavigationHeaderHintIfNeeded() }
        if let refinementDemand { requestRender(maxPixelSize: refinementDemand) }
    }

    @discardableResult
    func presentationDidMount(
        asset: ImageAsset,
        presentation: PreparedPresentation
    ) -> Bool {
        guard let handoff = presentationHandoff,
              handoff.assetID == asset.id,
              handoff.presentationSessionID == asset.presentationSessionID,
              case let .presented(visibleAsset, visiblePresentation) = state,
              visibleAsset.presentationSessionID == asset.presentationSessionID,
              visiblePresentation.sharesLifecycleOwner(with: presentation)
        else { return false }

        PresentationInstrumentation.measure("MountPresentation") {
            PresentationInstrumentation.signposter.endInterval(
                "StateToDisplayPresentation",
                handoff.stateToDisplayInterval
            )
            publishPresentationHandoff(nil)
            publishPendingCandidate(nil)
            if case let .presented(_, retiringPresentation) = handoff.previousState {
                if !retiringPresentation.sharesLifecycleOwner(with: presentation) {
                    presentationRetirement.retireAfterDisplayHandoff(retiringPresentation)
                }
            }
            if let refinementDemand = handoff.refinementDemand {
                requestRender(maxPixelSize: refinementDemand)
            }
        }
        openingOrigin = nil
        consumePendingNavigationHeaderHintIfNeeded()
        return true
    }

    func requirePresentationMountReceipts() {
        presentationMountReceiptsRequired = true
    }

    private func invalidatePreviousPresentation(
        _ previousState: State,
        retainedByNext: Bool
    ) {
        openingOrigin = nil
        guard !retainedByNext,
              case let .presented(_, presentation) = previousState
        else { return }
        presentation.invalidate()
    }

    func cancelUnconsumedPresentationHandoff() {
        guard let handoff = presentationHandoff else { return }
        let interruptedState = state
        publishPresentationHandoff(nil)
        PresentationInstrumentation.signposter.endInterval(
            "StateToDisplayPresentation",
            handoff.stateToDisplayInterval
        )
        publishState(handoff.previousState)
        publishPendingCandidate(nil)
        if case let .presented(_, interruptedPresentation) = interruptedState {
            interruptedPresentation.invalidate()
        }
    }

    /// Retires an unaccepted successor after its visible predecessor was
    /// removed from disk, then advances directly to the chosen replacement.
    func beginFileRemovalCleanup(replacingStateWith replacementState: State) -> Task<Void, Never> {
        operationEpoch &+= 1
        let interruptedLoad = loadingTask
        loadingTask = nil
        interruptedLoad?.cancel()

        let candidate = pendingCandidate
        let candidateRetirement: Task<Void, Never>? = if let candidate, candidate.state != .committed {
            presentationRetirement.retire(candidate)
        } else {
            nil
        }

        var interruptedPresentation: PreparedPresentation?
        if let handoff = presentationHandoff {
            PresentationInstrumentation.signposter.endInterval(
                "StateToDisplayPresentation",
                handoff.stateToDisplayInterval
            )
            if case let .presented(_, presentation) = state {
                interruptedPresentation = presentation
            }
            // Publish the honest replacement while accepted A still owns the
            // handoff, then release that handoff. Synchronous observers move
            // directly from A to the replacement in this MainActor turn.
            publishState(replacementState)
            publishPresentationHandoff(nil)
        } else {
            publishState(replacementState)
        }

        publishPendingCandidate(nil)
        publishPendingAsset(nil)
        publishReplacementFailure(nil)
        inFlightImageRequest = nil
        let presentationToInvalidate = interruptedPresentation

        return Task { @MainActor [presentationRetirement] in
            if let interruptedLoad { await interruptedLoad.value }
            if let candidateRetirement { await candidateRetirement.value }
            await presentationRetirement.wait()
            presentationToInvalidate?.invalidate()
        }
    }
}
