import Foundation

/// Serializes native-engine retirement independently of the cancellable load
/// task that requested it. A later request cannot create another pending
/// engine until every earlier candidate has finished rollback and teardown.
@MainActor
package final class PresentationRetirementBarrier {
    private struct Flight {
        let id: UUID
        let task: Task<Void, Never>
    }

    private var tail: Flight?
    private var candidates: [ObjectIdentifier: Flight] = [:]

    package init() {}

    @discardableResult
    package func retire(_ candidate: PresentationCandidate) -> Task<Void, Never> {
        let key = ObjectIdentifier(candidate)
        if let flight = candidates[key] { return flight.task }

        let predecessor = tail?.task
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            if let predecessor { await predecessor.value }
            await candidate.discard()
            self?.finish(key: key, id: id)
        }
        let flight = Flight(id: id, task: task)
        candidates[key] = flight
        tail = flight
        return task
    }

    /// Lets the accepted surface and its chrome finish their display handoff
    /// before tearing down the native engine that has just left the screen.
    /// The retirement remains part of this barrier, so a later load cannot
    /// create another engine until teardown has finished.
    @discardableResult
    package func retireAfterDisplayHandoff(
        _ presentation: PreparedPresentation
    ) -> Task<Void, Never> {
        let predecessor = tail?.task
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            if let predecessor { await predecessor.value }
            try? await Task.sleep(for: .milliseconds(1))
            presentation.invalidate()
            self?.finish(id: id)
        }
        tail = Flight(id: id, task: task)
        return task
    }

    package func wait() async {
        guard let tail else { return }
        await tail.task.value
    }

    private func finish(key: ObjectIdentifier, id: UUID) {
        if candidates[key]?.id == id { candidates[key] = nil }
        finish(id: id)
    }

    private func finish(id: UUID) {
        if tail?.id == id { tail = nil }
    }
}
