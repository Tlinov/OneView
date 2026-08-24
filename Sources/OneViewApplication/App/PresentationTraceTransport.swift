import Darwin
import Foundation
import OneView

@MainActor
protocol PresentationTraceTransport: AnyObject {
    func start(
        namespace: String,
        receive: @escaping @MainActor (String, PresentationTraceResponseSink) -> Void
    ) throws

    func stop()
}

@MainActor
final class PresentationTraceResponseSink {
    private var response: ((String) -> Void)?

    init(response: @escaping (String) -> Void) {
        self.response = response
    }

    func send(_ payload: String) {
        guard let response else { return }
        self.response = nil
        response(payload)
    }
}

@MainActor
final class NamedPipePresentationTraceTransport: PresentationTraceTransport {
    private var source: DispatchSourceRead?
    private var endpointPaths: PresentationTraceNamedPipe.Paths?

    func start(
        namespace: String,
        receive: @escaping @MainActor (String, PresentationTraceResponseSink) -> Void
    ) throws {
        guard source == nil else { return }
        let endpoints = try PresentationTraceNamedPipe.makeEndpoints(namespace: namespace)
        let receiveBox = PresentationTraceReceiveBox(receive: receive)
        let responseWriter = PresentationTraceResponseWriter(
            fileDescriptor: endpoints.acknowledgements
        )
        let endpointOwner = PresentationTraceEndpointOwner(
            commands: endpoints.commands,
            receiveBox: receiveBox,
            responseWriter: responseWriter
        )
        let source = DispatchSource.makeReadSource(
            fileDescriptor: endpoints.commands,
            queue: DispatchQueue.global(qos: .userInitiated)
        )
        source.setEventHandler(handler: endpointOwner.readAvailableCommands)
        source.setCancelHandler(handler: endpointOwner.close)
        self.source = source
        endpointPaths = endpoints.paths
        source.resume()
    }

    func stop() {
        source?.cancel()
        source = nil
        if let endpointPaths {
            unlink(endpointPaths.commands)
            unlink(endpointPaths.acknowledgements)
        }
        endpointPaths = nil
    }
}

private final class PresentationTraceEndpointOwner: Sendable {
    private let commands: Int32
    private let receiveBox: PresentationTraceReceiveBox
    private let responseWriter: PresentationTraceResponseWriter

    init(
        commands: Int32,
        receiveBox: PresentationTraceReceiveBox,
        responseWriter: PresentationTraceResponseWriter
    ) {
        self.commands = commands
        self.receiveBox = receiveBox
        self.responseWriter = responseWriter
    }

    func readAvailableCommands() {
        while (try? PresentationTraceNamedPipe.waitUntilReadable(
            commands,
            timeoutMilliseconds: 0
        )) == true {
            do {
                let payload = try PresentationTraceNamedPipe.readLine(from: commands)
                receiveBox.deliver(payload: payload, responseWriter: responseWriter)
            } catch {
                break
            }
        }
    }

    func close() {
        Darwin.close(commands)
        responseWriter.close()
    }
}

private final class PresentationTraceReceiveBox: Sendable {
    private let receive: @MainActor (String, PresentationTraceResponseSink) -> Void

    init(receive: @escaping @MainActor (String, PresentationTraceResponseSink) -> Void) {
        self.receive = receive
    }

    func deliver(payload: String, responseWriter: PresentationTraceResponseWriter) {
        Task { @MainActor [receive] in
            let sink = PresentationTraceResponseSink { response in
                responseWriter.send(response)
            }
            receive(payload, sink)
        }
    }
}

private final class PresentationTraceResponseWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var fileDescriptor: Int32?

    init(fileDescriptor: Int32) {
        self.fileDescriptor = fileDescriptor
    }

    func send(_ payload: String) {
        lock.withLock {
            guard let fileDescriptor else { return }
            try? PresentationTraceNamedPipe.writeLine(payload, to: fileDescriptor)
        }
    }

    func close() {
        lock.withLock {
            guard let fileDescriptor else { return }
            Darwin.close(fileDescriptor)
            self.fileDescriptor = nil
        }
    }

    deinit {
        close()
    }
}
