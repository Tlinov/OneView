@testable import OneView
import Testing

@MainActor
struct EmbeddingSnapshotGateTests {
    @Test func queuedCancellationCompletesBeforeEitherActiveLeaseIsReleased() async throws {
        let gate = EmbeddingSnapshotGate(limit: 2)
        try await gate.acquire()
        try await gate.acquire()

        let started = EmbeddingGateTestSignal()
        let queued = Task { @MainActor in
            started.signal()
            try await gate.acquire()
            gate.release()
        }
        await started.wait()
        queued.cancel()

        let result = await queued.result
        if case let .failure(error) = result {
            #expect(error is CancellationError)
        } else {
            Issue.record("A cancelled queued renderer unexpectedly acquired a WebKit slot")
        }

        gate.release()
        gate.release()
        try await gate.acquire()
        try await gate.acquire()
        gate.release()
        gate.release()
    }

    @Test func cancellationImmediatelyAfterGrantReturnsTheGrantedSlot() async throws {
        let gate = EmbeddingSnapshotGate(limit: 2)
        try await gate.acquire()
        try await gate.acquire()

        let started = EmbeddingGateTestSignal()
        let queued = Task { @MainActor in
            started.signal()
            try await gate.acquire()
            gate.release()
        }
        await started.wait()

        gate.release()
        queued.cancel()
        let result = await queued.result
        if case let .failure(error) = result {
            #expect(error is CancellationError)
        } else {
            Issue.record("A post-grant cancellation unexpectedly kept its WebKit slot")
        }

        gate.release()
        try await gate.acquire()
        try await gate.acquire()
        gate.release()
        gate.release()
    }
}

@MainActor
private final class EmbeddingGateTestSignal {
    private var isSignaled = false
    private var continuation: CheckedContinuation<Void, Never>?

    func signal() {
        isSignaled = true
        continuation?.resume()
        continuation = nil
    }

    func wait() async {
        guard !isSignaled else { return }
        await withCheckedContinuation { continuation = $0 }
    }
}
