import Foundation
@preconcurrency import WebKit

protocol URLSchemeLoadConsumer: AnyObject, Sendable {
    func didReceive(_ response: URLResponse)
    func didReceive(_ data: Data)
    func didFinish()
    func didFailWithError(_ error: Error)
}

final class WebKitURLSchemeLoadConsumer: URLSchemeLoadConsumer, @unchecked Sendable {
    weak var task: WKURLSchemeTask?

    init(task: WKURLSchemeTask) {
        self.task = task
    }

    func didReceive(_ response: URLResponse) {
        task?.didReceive(response)
    }

    func didReceive(_ data: Data) {
        task?.didReceive(data)
    }

    func didFinish() {
        task?.didFinish()
    }

    func didFailWithError(_ error: Error) {
        task?.didFailWithError(error)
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
        lock.withLock {
            guard state == .active else { return false }
            callback(consumer)
            return true
        }
    }

    private func complete(_ callback: (any URLSchemeLoadConsumer) -> Void) -> Bool {
        lock.withLock {
            guard state == .active else { return false }
            state = .completed
            callback(consumer)
            return true
        }
    }
}
