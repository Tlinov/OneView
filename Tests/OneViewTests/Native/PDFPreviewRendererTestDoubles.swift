import Foundation
@testable import OneView
@preconcurrency import PDFKit

final class BlockingPDFDocumentLoader: @unchecked Sendable {
    private let lock = NSLock()
    private let firstLoadStarted = DispatchSemaphore(value: 0)
    private let duplicateLoadStarted = DispatchSemaphore(value: 0)
    private let loadRelease = DispatchSemaphore(value: 0)
    private let returnsDocument: Bool
    private var calls = 0

    init(returnsDocument: Bool = true) {
        self.returnsDocument = returnsDocument
    }

    var loadCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func load(_ url: URL) -> PDFDocument? {
        lock.lock()
        calls += 1
        let call = calls
        lock.unlock()

        if call == 1 {
            firstLoadStarted.signal()
        } else {
            duplicateLoadStarted.signal()
        }
        loadRelease.wait()
        return returnsDocument ? PDFDocument(url: url) : nil
    }

    func waitUntilFirstLoadStarts() -> Bool {
        firstLoadStarted.wait(timeout: .now() + 1) == .success
    }

    func waitForDuplicateLoad() -> Bool {
        duplicateLoadStarted.wait(timeout: .now() + 0.2) == .success
    }

    func releaseLoads() {
        loadRelease.signal()
        loadRelease.signal()
    }
}

final class PDFDocumentLoaderProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    var loadCount: Int {
        lock.withLock { calls }
    }

    func load(_ url: URL) -> PDFDocument? {
        lock.withLock { calls += 1 }
        return PDFDocument(url: url)
    }
}

final class BlockingPDFRender: @unchecked Sendable {
    private let lock = NSLock()
    private let held = DispatchSemaphore(value: 0)
    private let releaseSignal = DispatchSemaphore(value: 0)
    private var calls = 0

    var callCount: Int {
        lock.withLock { calls }
    }

    func holdFirstRender() {
        let call = lock.withLock {
            calls += 1
            return calls
        }
        guard call == 1 else { return }
        held.signal()
        releaseSignal.wait()
    }

    func waitUntilHeld() -> Bool {
        held.wait(timeout: .now() + 1) == .success
    }

    func release() {
        releaseSignal.signal()
    }
}

final class PDFRenderStartProbe: @unchecked Sendable {
    private let started = DispatchSemaphore(value: 0)

    func recordStart() {
        started.signal()
    }

    func waitUntilStarted() -> Bool {
        started.wait(timeout: .now() + 1) == .success
    }
}

final class PDFTaskCompletionProbe: @unchecked Sendable {
    private let completed = DispatchSemaphore(value: 0)

    func recordCompletion() {
        completed.signal()
    }

    func waitUntilCompleted() -> Bool {
        completed.wait(timeout: .now() + 1) == .success
    }
}

final class ObservedPDFDocument: PDFDocument {
    private let lifetime: PDFKitExecutorLifetimeProbe

    init?(url: URL, lifetime: PDFKitExecutorLifetimeProbe) {
        self.lifetime = lifetime
        super.init(url: url)
        lifetime.recordCreation()
    }

    deinit {
        lifetime.recordRetirement()
    }
}

final class PDFKitExecutorLifetimeProbe: @unchecked Sendable {
    private let lock = NSLock()
    private let executor: PDFKitRenderingExecutor
    private var creation: Bool?
    private var render: Bool?
    private var retirement: Bool?

    init(executor: PDFKitRenderingExecutor) {
        self.executor = executor
    }

    var creationWasConfined: Bool {
        lock.withLock { creation == true }
    }

    var renderWasConfined: Bool {
        lock.withLock { render == true }
    }

    var retirementWasConfined: Bool {
        lock.withLock { retirement == true }
    }

    var hasRetired: Bool {
        lock.withLock { retirement != nil }
    }

    func recordCreation() {
        lock.withLock { creation = executor.isCurrentExecutor }
    }

    func recordRender() {
        lock.withLock { render = executor.isCurrentExecutor }
    }

    func recordRetirement() {
        lock.withLock { retirement = executor.isCurrentExecutor }
    }
}
