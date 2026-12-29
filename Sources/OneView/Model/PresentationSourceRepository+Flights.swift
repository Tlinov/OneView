import Foundation

extension PresentationSourceRepository {
    func prefetchWithinManagedWork(
        _ asset: ImageAsset,
        plan: PresentationPlan,
        workToken: PresentationMemoryBudget.WorkToken
    ) async -> PresentationPrefetchOutcome {
        do {
            let loaded = try await load(
                asset.url,
                plan: plan,
                priority: .utility,
                workToken: workToken
            )
            try Task.checkCancellation()
            guard cache[loaded.key]?.loaded.admissionID == loaded.admissionID else {
                return .failed
            }
            return .admitted
        } catch is CancellationError {
            return .cancelled
        } catch {
            return Task.isCancelled ? .cancelled : .failed
        }
    }

    func completeLoad(
        _ result: Result<SourceArtifact, Error>,
        key: SourceKey,
        flightID: UUID
    ) async {
        guard let flight = flights[key], flight.id == flightID else { return }
        let resolved: Result<LoadedSource, Error>
        switch result {
        case let .success(artifact):
            let canonicalKey = SourceKey(
                fingerprint: artifact.sourceFingerprint,
                family: key.family,
                url: key.url
            )
            let admissionID = UUID()
            let loaded = LoadedSource(
                key: canonicalKey,
                admissionID: admissionID,
                artifact: artifact
            )
            if case let .video(source) = artifact {
                await retainOpaqueVideoIfLeased(
                    loaded,
                    source: source,
                    workToken: flight.workToken
                )
            } else if let workToken = flight.workToken, let measuredByteCost = artifact.measuredByteCost {
                await retainMeasuredSource(
                    loaded,
                    byteCost: measuredByteCost,
                    workToken: workToken
                )
            }
            resolved = .success(loaded)
        case let .failure(error):
            resolved = .failure(error)
        }

        if flights[key]?.id == flightID {
            flights[key] = nil
        }
        await flight.pendingLoad.resolve(resolved)
    }

    func cancelFlightIfUnobserved(_ key: SourceKey, flightID: UUID) async {
        guard let flight = flights[key], flight.id == flightID,
              await !flight.pendingLoad.hasWaiters
        else { return }
        guard let current = flights[key], current.id == flightID else { return }
        current.task.cancel()
        flights[key] = nil
        await current.pendingLoad.resolve(.failure(CancellationError()))
    }
}
