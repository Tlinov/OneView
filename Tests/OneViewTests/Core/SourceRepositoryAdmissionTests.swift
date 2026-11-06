import Foundation
@testable import OneView
import Testing

struct SourceRepositoryAdmissionTests {
    @Test func memoryBudgetAdmitsVisibleSourceAheadOfWaitingPrefetch() async throws {
        let directory = try temporaryTextDirectory(fileCount: 3)
        defer { try? FileManager.default.removeItem(at: directory) }
        let neighbor = directory.appendingPathComponent("1.txt")
        let visible = directory.appendingPathComponent("2.txt")
        let harness = await makeBlockedRepository()
        let neighborPrefetch = Task {
            await harness.repository.prefetch(
                ImageAsset(url: neighbor),
                plan: .text(.source(.plain))
            )
        }
        let visibleLoad = Task {
            try await harness.repository.takeText(visible, format: .source(.plain))
        }
        try await waitUntil {
            await harness.budget.snapshot().waitingReservations == 2
        }

        try await harness.releaseBlocker()
        _ = try await visibleLoad.value
        _ = await neighborPrefetch.value

        #expect(await harness.loader.startedNames == ["2.txt", "1.txt"])
    }

    @Test func visibleTakeRestartsTheSameWaitingSourceAtVisiblePriority() async throws {
        let directory = try temporaryTextDirectory(fileCount: 1)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("0.txt")
        let harness = await makeBlockedRepository()
        let prefetch = Task {
            await harness.repository.prefetch(
                ImageAsset(url: url),
                plan: .text(.source(.plain))
            )
        }
        try await waitUntil {
            await harness.budget.snapshot().waitingReservations == 1
        }

        let visible = Task {
            try await harness.repository.takeText(url, format: .source(.plain))
        }
        try await waitUntil {
            let priorities = await harness.loader.requestedPriorities
            let waitingReservations = await harness.budget.snapshot().waitingReservations
            return priorities == [.prefetch, .visible] && waitingReservations == 1
        }
        await harness.budget.handleMemoryPressure()
        _ = await prefetch.value
        try await harness.releaseBlocker()

        let document = try await visible.value
        #expect(document.source == "prepared")
        #expect(await harness.loader.startedNames == ["0.txt"])
        #expect(await harness.budget.snapshot().waitingReservations == 0)
    }

    @Test func cancelledWaitingPrefetchNeverStartsAfterCapacityReturns() async throws {
        let directory = try temporaryTextDirectory(fileCount: 1)
        defer { try? FileManager.default.removeItem(at: directory) }
        let obsolete = directory.appendingPathComponent("0.txt")
        let harness = await makeBlockedRepository()
        let prefetch = Task {
            await harness.repository.prefetch(
                ImageAsset(url: obsolete),
                plan: .text(.source(.plain))
            )
        }
        try await waitUntil {
            await harness.budget.snapshot().waitingReservations == 1
        }

        prefetch.cancel()
        _ = await prefetch.value
        try await waitUntil {
            await harness.budget.snapshot().waitingReservations == 0
        }
        try await harness.releaseBlocker()
        try await Task.sleep(for: .milliseconds(20))

        #expect(await harness.loader.startedNames.isEmpty)
    }

    @Test func memoryPressureRemovesWaitingPrefetchWithoutStartingItLater() async throws {
        let directory = try temporaryTextDirectory(fileCount: 1)
        defer { try? FileManager.default.removeItem(at: directory) }
        let obsolete = directory.appendingPathComponent("0.txt")
        let harness = await makeBlockedRepository()
        let prefetch = Task {
            await harness.repository.prefetch(
                ImageAsset(url: obsolete),
                plan: .text(.source(.plain))
            )
        }
        try await waitUntil {
            await harness.budget.snapshot().waitingReservations == 1
        }

        await harness.budget.handleMemoryPressure()
        _ = await prefetch.value
        try await harness.releaseBlocker()
        try await Task.sleep(for: .milliseconds(20))

        #expect(await harness.loader.startedNames.isEmpty)
        _ = try await harness.repository.takeText(obsolete, format: .source(.plain))
        #expect(await harness.loader.startedNames == ["0.txt"])
    }

    private func makeBlockedRepository() async -> SourceAdmissionHarness {
        let budget = PresentationMemoryBudget(
            maximumRetainedBytes: 1024 * 1024,
            maximumTransientBytes: 8
        )
        let gate = SourceReservationGate()
        let blocker = Task {
            try await budget.withReservation(cost: 8, priority: .visible) {
                await gate.markStarted()
                await gate.waitForRelease()
            }
        }
        await gate.waitUntilStarted()
        let loader = BudgetedTextSourceLoader(memoryBudget: budget)
        return SourceAdmissionHarness(
            budget: budget,
            gate: gate,
            blocker: blocker,
            loader: loader,
            repository: PresentationSourceRepository(
                textDocumentLoader: loader.load,
                resourceBudget: budget
            )
        )
    }

    private func temporaryTextDirectory(fileCount: Int) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-source-admission-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for index in 0 ..< fileCount {
            try Data("source \(index)".utf8).write(
                to: directory.appendingPathComponent("\(index).txt")
            )
        }
        return directory
    }

    private func waitUntil(
        timeout: Duration = .seconds(1),
        _ condition: @escaping @Sendable () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while await !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await condition())
    }
}

private struct SourceAdmissionHarness {
    let budget: PresentationMemoryBudget
    let gate: SourceReservationGate
    let blocker: Task<Void, Error>
    let loader: BudgetedTextSourceLoader
    let repository: PresentationSourceRepository

    func releaseBlocker() async throws {
        await gate.release()
        try await blocker.value
    }
}

private actor BudgetedTextSourceLoader {
    private(set) var startedNames: [String] = []
    private(set) var requestedPriorities: [PresentationMemoryBudget.WorkPriority] = []
    private let memoryBudget: PresentationMemoryBudget

    init(memoryBudget: PresentationMemoryBudget) {
        self.memoryBudget = memoryBudget
    }

    func load(_ url: URL) async throws -> TextDocumentLoader.LoadedDocument {
        let priority = PresentationMemoryBudget.WorkPriority(taskPriority: Task.currentPriority)
        requestedPriorities.append(priority)
        return try await memoryBudget.withReservation(
            cost: 8,
            priority: priority
        ) {
            await self.recordStart(url)
            return admissionLoadedTextDocument(url)
        }
    }

    private func recordStart(_ url: URL) {
        startedNames.append(url.lastPathComponent)
    }
}

private actor SourceReservationGate {
    private var started = false
    private var startedWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var released = false

    func markStarted() {
        started = true
        startedWaiters.forEach { $0.resume() }
        startedWaiters.removeAll()
    }

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { continuation in
            startedWaiters.append(continuation)
        }
    }

    func waitForRelease() async {
        if released { return }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func release() {
        released = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters.removeAll()
    }
}

private func admissionLoadedTextDocument(_ url: URL) -> TextDocumentLoader.LoadedDocument {
    TextDocumentLoader.LoadedDocument(
        format: .source(.plain),
        source: "prepared",
        fileSnapshot: .init(
            encoding: .utf8(hasBOM: false),
            snapshot: StableFileContentSnapshot(
                url: url, data: Data("prepared".utf8),
                fingerprint: FileContentFingerprint.make(for: url)
            )
        )
    )
}
