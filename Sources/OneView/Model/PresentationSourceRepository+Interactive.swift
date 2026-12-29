import Foundation

extension PresentationSourceRepository {
    /// Replaces the sole opaque-video lease with the neighbor controller's
    /// current two targets. Revisions make rapid target changes monotonic even
    /// when their actor hops complete out of order.
    func reconcileVideoNeighborTargets(_ lease: VideoNeighborTargetLease) async {
        let targets = Set(lease.targets.map(\.standardizedFileURL))
        guard targets.count <= 2 else {
            assertionFailure("Neighbor video retention accepts at most two targets")
            return
        }
        let isStaleRevision = videoNeighborLease?.ownerID == lease.ownerID
            && (videoNeighborLease?.revision ?? 0) >= lease.revision
        if isStaleRevision { return }
        let retiresAnotherOwner = lease.retiresOwner
            && videoNeighborLease?.ownerID != lease.ownerID
        if retiresAnotherOwner { return }

        await ensurePressureReleaseRegistered()
        videoNeighborLease = VideoNeighborTargetLease(
            ownerID: lease.ownerID,
            revision: lease.revision,
            targets: targets
        )
        await retireOpaqueVideoSources(outside: targets)
        await cancelOpaqueVideoPrefetchFlights(outside: targets)
    }

    @discardableResult
    func prefetch(
        _ asset: ImageAsset,
        plan: PresentationPlan,
        workToken: PresentationMemoryBudget.WorkToken? = nil
    ) async -> PresentationPrefetchOutcome {
        guard Family(plan) != nil else { return .failed }
        if let workToken {
            return await prefetchWithinManagedWork(
                asset,
                plan: plan,
                workToken: workToken
            )
        }
        do {
            return try await resourceBudget.withManagedWork(priority: .prefetch) { token in
                await self.prefetchWithinManagedWork(
                    asset,
                    plan: plan,
                    workToken: token
                )
            }
        } catch is CancellationError {
            return .cancelled
        } catch {
            return Task.isCancelled ? .cancelled : .failed
        }
    }

    func takePDF(_ url: URL, password: String? = nil) async throws -> PDFPreparedSource {
        if let password {
            // An unlocked source belongs only to this opening, never the neighbor cache.
            return try await PDFPreparedSource.load(url, password: password, memoryBudget: resourceBudget)
        }
        guard case let .pdf(metadata) = try await take(url, plan: .pdf) else {
            throw PresentationPreparationError.unsupported
        }
        return try PDFPreparedSource(
            url: url,
            metadata: metadata,
            memoryBudget: resourceBudget
        )
    }

    func needsSVGDocument(_ url: URL, fingerprint: String) -> Bool {
        let key = SourceKey(fingerprint: fingerprint, family: .svg, url: url)
        guard case let .svg(source)? = cache[key]?.loaded.artifact else { return false }
        return source.vector == nil
    }

    func takeSVG(_ url: URL) async throws -> SVGPreparedSource {
        guard case let .svg(document) = try await take(url, plan: .svg) else {
            throw PresentationPreparationError.unsupported
        }
        return document
    }

    func takeVideo(_ url: URL) async throws -> VideoPreparedSource {
        for attempt in 0 ..< 2 {
            guard case let .video(source) = try await take(url, plan: .video) else {
                throw PresentationPreparationError.unsupported
            }
            do {
                return try source.makePreparedSource(for: url)
            } catch PresentationPreparationError.sourceChangedDuringPreparation where attempt == 0 {
                continue
            }
        }
        throw PresentationPreparationError.sourceChangedDuringPreparation
    }

    func takeText(
        _ url: URL,
        format: TextDocumentFormat
    ) async throws -> TextDocumentLoader.LoadedDocument {
        guard case let .text(document) = try await take(url, plan: .text(format)) else {
            throw PresentationPreparationError.unsupported
        }
        return document
    }

    func takeSystemPreview(_ url: URL) async throws -> SystemPreviewSource {
        guard case let .systemPreview(source) = try await take(url, plan: .systemPreview) else {
            throw PresentationPreparationError.unsupported
        }
        return source
    }

    func take(_ url: URL, plan: PresentationPlan) async throws -> SourceArtifact {
        let loaded = try await load(
            url,
            plan: plan,
            priority: .userInitiated,
            workToken: nil
        )
        if let cached = cache[loaded.key], cached.loaded.admissionID == loaded.admissionID {
            cache[loaded.key] = nil
            if case let .measured(artifactID) = cached.retention {
                await resourceBudget.removeArtifact(artifactID)
            }
        }
        return loaded.artifact
    }

    func load(
        _ url: URL,
        plan: PresentationPlan,
        priority: TaskPriority,
        workToken: PresentationMemoryBudget.WorkToken?
    ) async throws -> LoadedSource {
        guard let family = Family(plan) else { throw PresentationPreparationError.unsupported }
        let url = url.standardizedFileURL
        let key = SourceKey(
            fingerprint: FileContentFingerprint.make(for: url),
            family: family,
            url: url
        )
        if family == .video { retireStaleOpaqueVideoSource(for: url, keeping: key) }
        if let cached = cache[key] {
            if case let .measured(artifactID) = cached.retention {
                await resourceBudget.touch(artifactID)
            }
            return cached.loaded
        }
        if var flight = flights[key] {
            if priority > flight.priority {
                // The visible consumer joins the physical read, even if the
                // original neighbor stops holding its own lease.
                flight.priority = priority
                flight.workToken = nil
                flight.demand.promote()
                flight.task.escalatePriority(to: priority)
                flights[key] = flight
                await resourceBudget.promoteReservations(for: flight.demand)
            }
            do {
                return try await flight.pendingLoad.value()
            } catch is CancellationError where workToken == nil && !Task.isCancelled {
                // Pressure or lease eviction may have won the race to cancel
                // this particular speculative flight before the promotion.
                guard flight.demand.isVisible else { throw CancellationError() }
                return try await load(url, plan: plan, priority: priority, workToken: nil)
            }
        }

        return try await startLoad(url, key: key, plan: plan, priority: priority, workToken: workToken)
    }

    private func startLoad(
        _ url: URL,
        key: SourceKey,
        plan: PresentationPlan,
        priority: TaskPriority,
        workToken: PresentationMemoryBudget.WorkToken?
    ) async throws -> LoadedSource {
        let flightID = UUID()
        let pendingLoad = PendingSourceLoad<LoadedSource> { [weak self] in
            await self?.cancelFlightIfUnobserved(key, flightID: flightID)
        }
        let dependencies = PreparationDependencies(
            textDocumentLoader: textDocumentLoader,
            videoSourceLoader: videoSourceLoader,
            systemPreviewSourceLoader: systemPreviewSourceLoader,
            resourceBudget: resourceBudget
        )
        let demand = SourceDemand()
        let task = Task(priority: priority) { [self] in
            let result: Result<SourceArtifact, Error>
            do {
                result = try await SourceDemand.$current.withValue(demand) {
                    try await .success(Self.prepare(
                        url, plan: plan, priority: priority, dependencies: dependencies
                    ))
                }
            } catch {
                result = .failure(error)
            }
            await completeLoad(result, key: key, flightID: flightID)
        }
        flights[key] = SourceFlight(
            id: flightID,
            url: url,
            pendingLoad: pendingLoad,
            task: task,
            demand: demand,
            priority: priority,
            workToken: workToken
        )
        return try await pendingLoad.value()
    }
}
