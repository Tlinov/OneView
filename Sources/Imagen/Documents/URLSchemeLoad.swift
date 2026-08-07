import Foundation
@preconcurrency import WebKit

protocol URLSchemeLoadConsumer: AnyObject, Sendable {
    func didReceive(_ response: URLResponse)
    func didReceive(_ data: Data)
    func didFinish()
    func didFailWithError(_ error: Error)
    func cancel()
}

extension URLSchemeLoadConsumer {
    func cancel() {}
}

final class WebKitURLSchemeLoadConsumer: URLSchemeLoadConsumer, @unchecked Sendable {
    private let lock = NSLock()
    private weak var task: WKURLSchemeTask?

    init(task: WKURLSchemeTask) {
        self.task = task
    }

    func didReceive(_ response: URLResponse) {
        deliver { $0.didReceive(response) }
    }

    func didReceive(_ data: Data) {
        deliver { $0.didReceive(data) }
    }

    func didFinish() {
        complete { $0.didFinish() }
    }

    func didFailWithError(_ error: Error) {
        complete { $0.didFailWithError(error) }
    }

    func cancel() {
        lock.withLock { task = nil }
    }

    private func deliver(_ body: @escaping @MainActor (WKURLSchemeTask) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let task = self?.lock.withLock({ self?.task }) else { return }
            body(task)
        }
    }

    private func complete(_ body: @escaping @MainActor (WKURLSchemeTask) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  let task = lock.withLock({ () -> WKURLSchemeTask? in
                      defer { self.task = nil }
                      return self.task
                  })
            else { return }
            body(task)
        }
    }
}

final class URLSchemeLoad: @unchecked Sendable {
    private enum State {
        case active
        case cancelled
        case completed
    }

    let request: URLRequest
    private let consumer: any URLSchemeLoadConsumer
    private let lock = NSRecursiveLock()
    private var state = State.active

    init(request: URLRequest, consumer: any URLSchemeLoadConsumer) {
        self.request = request
        self.consumer = consumer
    }

    var isCancelled: Bool {
        lock.withLock { state != .active }
    }

    func cancel() {
        lock.withLock {
            if state == .active {
                state = .cancelled
            }
        }
        consumer.cancel()
    }

    @discardableResult
    func receive(_ response: URLResponse) -> Bool {
        deliver { $0.didReceive(response) }
    }

    @discardableResult
    func receive(_ data: Data) -> Bool {
        deliver { $0.didReceive(data) }
    }

    @discardableResult
    func finish() -> Bool {
        complete { $0.didFinish() }
    }

    @discardableResult
    func fail(with error: Error) -> Bool {
        complete { $0.didFailWithError(error) }
    }

    private func deliver(_ callback: (any URLSchemeLoadConsumer) -> Void) -> Bool {
        guard lock.withLock({ state == .active }) else { return false }
        callback(consumer)
        return true
    }

    private func complete(_ callback: (any URLSchemeLoadConsumer) -> Void) -> Bool {
        let shouldComplete = lock.withLock {
            guard state == .active else { return false }
            state = .completed
            return true
        }
        guard shouldComplete else { return false }
        callback(consumer)
        return true
    }
}
