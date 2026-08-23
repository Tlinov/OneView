import Foundation

extension PresentationSourceRepository {
    func retainMeasuredSource(
        _ loaded: LoadedSource,
        byteCost: Int,
        workToken: PresentationMemoryBudget.WorkToken?
    ) async {
        let artifactID = PresentationMemoryBudget.ArtifactID(
            owner: resourceOwnerID,
            key: "\(loaded.key.fingerprint)|\(loaded.key.family.rawValue)|\(loaded.admissionID.uuidString)"
        )
        if let replaced = cache.updateValue(CachedSource(
            loaded: loaded,
            retention: .measured(artifactID)
        ), forKey: loaded.key) {
            await releaseCacheRetention(replaced.retention)
        }
        let admitted = await resourceBudget.admitArtifact(
            artifactID,
            cost: byteCost,
            retention: .neighbor,
            workToken: workToken
        ) { [weak self, admissionID = loaded.admissionID] in
            await self?.evictFromBudget(loaded.key, admissionID: admissionID)
        }
        if !admitted {
            evictFromBudget(loaded.key, admissionID: loaded.admissionID)
        }
    }

    func retainOpaqueVideoIfLeased(
        _ loaded: LoadedSource,
        source: VideoWarmSource,
        workToken: PresentationMemoryBudget.WorkToken?
    ) async {
        guard let workToken,
              await resourceBudget.permitsRetainedPublication(for: workToken),
              videoNeighborLease?.targets.contains(source.url) == true
        else { return }

        retireStaleOpaqueVideoSource(for: source.url, keeping: loaded.key)
        guard videoNeighborLease?.targets.contains(source.url) == true else { return }
        if let replaced = cache.updateValue(CachedSource(
            loaded: loaded,
            retention: .opaqueVideo
        ), forKey: loaded.key) {
            await releaseCacheRetention(replaced.retention)
        }
    }

    func ensurePressureReleaseRegistered() async {
        guard !pressureReleaseRegistered else { return }
        pressureReleaseRegistered = true
        await resourceBudget.registerPressureRelease(owner: resourceOwnerID) { [weak self] in
            await self?.releaseOpaqueVideoSourcesForPressure()
        }
    }

    func releaseOpaqueVideoSourcesForPressure() async {
        await retireOpaqueVideoSources(outside: [])
        await cancelOpaqueVideoPrefetchFlights(outside: [])
    }

    func retireOpaqueVideoSources(outside targets: Set<URL>) async {
        let obsolete = cache.compactMap { key, cached -> SourceKey? in
            guard case let .video(source) = cached.loaded.artifact,
                  !targets.contains(source.url)
            else { return nil }
            return key
        }
        for key in obsolete {
            guard let cached = cache.removeValue(forKey: key) else { continue }
            await releaseCacheRetention(cached.retention)
        }
    }

    func retireStaleOpaqueVideoSource(for url: URL, keeping key: SourceKey) {
        let staleKeys = cache.compactMap { candidateKey, cached -> SourceKey? in
            guard candidateKey != key,
                  case let .video(source) = cached.loaded.artifact,
                  source.url == url
            else { return nil }
            return candidateKey
        }
        for staleKey in staleKeys {
            cache[staleKey] = nil
        }
    }

    func cancelOpaqueVideoPrefetchFlights(outside targets: Set<URL>) async {
        let obsolete = flights.filter { key, flight in
            key.family == .video
                && flight.workToken != nil
                && !targets.contains(flight.url)
        }
        for (key, flight) in obsolete {
            guard flights[key]?.id == flight.id else { continue }
            flight.task.cancel()
            flights[key] = nil
            await flight.pendingLoad.resolve(.failure(CancellationError()))
        }
    }

    func releaseCacheRetention(_ retention: CacheRetention) async {
        guard case let .measured(artifactID) = retention else { return }
        await resourceBudget.removeArtifact(artifactID)
    }

    func evictFromBudget(_ key: SourceKey, admissionID: UUID) {
        guard cache[key]?.loaded.admissionID == admissionID else { return }
        cache[key] = nil
    }
}
