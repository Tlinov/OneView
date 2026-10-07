import AppKit
import CoreGraphics
import Darwin
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

@Suite(.serialized)
struct PresentationTraceNavigationChannelTests {
    @Test func launchContractRequiresOneCapabilityNamespaceAndExplicitFiles() throws {
        let namespace = "e8ae8d45-82ab-44f4-900d-d994ac91ed4d"
        let configuration = try PresentationTraceLaunchConfiguration.parse(arguments: [
            PresentationTraceWireProtocol.channelArgument,
            namespace,
            PresentationTraceWireProtocol.fileArgument,
            "/tmp/first.png",
            PresentationTraceWireProtocol.fileArgument,
            "/tmp/second.png",
        ])
        let parsed = try #require(configuration)

        #expect(parsed.namespace == namespace)
        #expect(parsed.files.map(\.path) == ["/tmp/first.png", "/tmp/second.png"])
        #expect(try PresentationTraceLaunchConfiguration.parse(arguments: []) == nil)
        #expect(throws: PresentationTraceLaunchError.self) {
            try PresentationTraceLaunchConfiguration.parse(arguments: [
                PresentationTraceWireProtocol.channelArgument,
                "shared",
                PresentationTraceWireProtocol.fileArgument,
                "/tmp/first.png",
            ])
        }
        #expect(throws: PresentationTraceLaunchError.self) {
            try PresentationTraceLaunchConfiguration.parse(arguments: [
                PresentationTraceWireProtocol.fileArgument,
                "/tmp/first.png",
            ])
        }
    }

    @MainActor
    @Test func namedPipeTransportDeliversARealCrossQueueResponse() async throws {
        let namespace = UUID().uuidString.lowercased()
        let transport = NamedPipePresentationTraceTransport()
        var deliveredRequests = 0
        try transport.start(namespace: namespace) { payload, responseSink in
            guard let request = PresentationTraceWireProtocol.decodeRequest(payload) else { return }
            deliveredRequests += 1
            responseSink.send(PresentationTraceWireProtocol.encode(.init(
                requestID: request.id,
                acknowledgement: .applied
            )))
        }
        defer { transport.stop() }
        let request = PresentationTraceWireProtocol.Request(id: UUID(), command: .pause)
        let requestPayload = PresentationTraceWireProtocol.encode(request)

        let responsePayload = try await Task.detached {
            let endpoints = try PresentationTraceNamedPipe.openClient(namespace: namespace)
            defer {
                Darwin.close(endpoints.commands)
                Darwin.close(endpoints.acknowledgements)
            }
            try PresentationTraceNamedPipe.writeLine(requestPayload, to: endpoints.commands)
            guard try PresentationTraceNamedPipe.waitUntilReadable(
                endpoints.acknowledgements,
                timeoutMilliseconds: 5000
            ) else {
                throw PresentationPreparationError.timedOut
            }
            return try PresentationTraceNamedPipe.readLine(from: endpoints.acknowledgements)
        }.value
        let response = try #require(PresentationTraceWireProtocol.decodeResponse(responsePayload))

        #expect(response.requestID == request.id)
        #expect(response.acknowledgement == .applied)
        #expect(deliveredRequests == 1)
    }

    @MainActor
    @Test func measurementCommandsOwnOneExactProfilingScope() throws {
        let transport = TraceTestTransport()
        let channel = try #require(PresentationTraceNavigationChannel(
            namespace: UUID().uuidString.lowercased(),
            transport: transport
        ))
        let viewer = ViewerModel()
        try channel.start(viewer: viewer)
        defer { channel.stop() }

        #expect(transport.send(command: .beginMeasurement).responses.map(\.acknowledgement) == [
            .applied,
        ])
        #expect(transport.send(command: .beginMeasurement).responses.map(\.acknowledgement) == [
            .busy,
        ])
        #expect(transport.send(command: .endMeasurement).responses.map(\.acknowledgement) == [
            .applied,
        ])
        #expect(transport.send(command: .endMeasurement).responses.map(\.acknowledgement) == [
            .unavailable,
        ])
    }

    @MainActor
    @Test func readyRepliesWhenColdOpeningFailsInsteadOfWaitingForAMount() async throws {
        let files = try makeTraceRasterFiles()
        defer { try? FileManager.default.removeItem(at: files.directory) }
        let factory = PresentationCandidateFactory(buildOverride: { _, _ in
            throw PresentationPreparationError.unreadable
        })
        let viewer = ViewerModel(candidateFactory: factory)
        let transport = TraceTestTransport()
        let channel = try #require(PresentationTraceNavigationChannel(
            namespace: UUID().uuidString.lowercased(),
            transport: transport
        ))
        try channel.start(viewer: viewer)
        defer { channel.stop() }
        let requestID = UUID()
        let response = transport.send(command: .ready, requestID: requestID)
        #expect(response.responses.isEmpty)

        viewer.open(files.first)
        try await traceWaitUntil { response.responses.count == 1 }
        #expect(response.responses.map(\.acknowledgement) == [.unavailable])
        #expect(response.responses.first?.requestID == requestID)
        #expect(transport.send(command: .ready, requestID: requestID).responses == response.responses)
        #expect(transport.send(command: .ready).responses.map(\.acknowledgement) == [.unavailable])
    }

    @MainActor
    @Test func readyRepliesWhenColdOpeningIsCancelledWithoutChangingTheEmptySurface() async throws {
        let files = try makeTraceRasterFiles()
        defer { try? FileManager.default.removeItem(at: files.directory) }
        let gate = TraceRasterDecodeGate()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: TraceRasterDecoder(delayedURL: files.first, gate: gate)),
            presentationResolver: presentationResolverFixture(.raster)
        )
        let transport = TraceTestTransport()
        let channel = try #require(PresentationTraceNavigationChannel(
            namespace: UUID().uuidString.lowercased(),
            transport: transport
        ))
        try channel.start(viewer: viewer)
        defer { channel.stop() }
        viewer.open(files.first)
        await gate.waitUntilStarted()
        let response = transport.send(command: .ready)
        #expect(response.responses.isEmpty)

        viewer.cancelOpening()
        await gate.release()
        try await traceWaitUntil { response.responses.count == 1 }
        #expect(response.responses.map(\.acknowledgement) == [.unavailable])
        #expect(viewer.pendingAsset == nil)
        #expect(viewer.pendingCandidate == nil)
        if case .empty = viewer.state {} else { Issue.record("Cancelled cold opening changed the empty surface") }
    }

    @MainActor
    @Test func delayedRasterNavigationRepliesOnlyAfterTheExactSurfaceMount() async throws {
        let files = try makeTraceRasterFiles()
        let directory = files.directory
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = files.first
        let secondURL = files.second

        let gate = TraceRasterDecodeGate()
        let viewer = ViewerModel(
            pipeline: RasterPipeline(decoder: TraceRasterDecoder(
                delayedURL: secondURL,
                gate: gate
            )),
            presentationResolver: presentationResolverFixture(.raster)
        )
        let transport = TraceTestTransport()
        let namespace = "b83a52f1-ee3a-49a7-b301-a5e0fd189f35"
        let channel = try #require(PresentationTraceNavigationChannel(
            namespace: namespace,
            transport: transport
        ))
        let delegate = OneViewApplicationDelegate(
            viewer: viewer,
            presentationTraceChannel: channel
        )
        try channel.start(viewer: viewer)
        let window = try launchTraceViewer(
            delegate: delegate,
            files: [firstURL, secondURL]
        )
        defer {
            channel.stop()
            window.orderOut(nil)
            window.close()
        }

        try await traceWaitUntil {
            viewer.traceReadyAssetURL == firstURL
                && traceImageView(in: window.contentView)?.assetURL == firstURL
                && viewer.pendingCandidate == nil
        }
        let ready = transport.send(command: .ready)
        expectMountedRaster(ready)

        let requestID = UUID()
        let firstResponse = transport.send(command: .next, requestID: requestID)
        await gate.waitUntilStarted()
        try await Task.sleep(for: .milliseconds(250))
        let retriedResponse = transport.send(command: .next, requestID: requestID)

        #expect(firstResponse.responses.isEmpty)
        #expect(retriedResponse.responses.isEmpty)
        #expect(viewer.traceReadyAssetURL == firstURL)

        await gate.release()
        try await traceWaitUntil {
            viewer.traceReadyAssetURL == secondURL
                && traceImageView(in: window.contentView)?.assetURL == secondURL
                && viewer.pendingCandidate == nil
                && firstResponse.responses.count == 1
                && retriedResponse.responses.count == 1
        }
        expectMountedRaster(firstResponse)
        expectMountedRaster(retriedResponse)
        #expect(firstResponse.responses.first?.requestID == requestID)
        #expect(retriedResponse.responses.first?.requestID == requestID)
    }
}

@MainActor
private func expectMountedRaster(_ collector: TraceResponseCollector) {
    #expect(collector.responses.map(\.acknowledgement) == [.mounted])
    #expect(collector.responses.map(\.family) == [.raster])
}

private struct TraceRasterFiles {
    let directory: URL
    let first: URL
    let second: URL
}

private func makeTraceRasterFiles() throws -> TraceRasterFiles {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("oneview-trace-channel-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let first = directory.appendingPathComponent("01.png")
    let second = directory.appendingPathComponent("02.png")
    try Data([1]).write(to: first)
    try Data([2]).write(to: second)
    return TraceRasterFiles(directory: directory, first: first, second: second)
}

@MainActor
private func launchTraceViewer(
    delegate: OneViewApplicationDelegate,
    files: [URL]
) throws -> NSWindow {
    let application = NSApplication.shared
    let existingWindows = Set(application.windows.map(ObjectIdentifier.init))
    delegate.application(application, open: files)
    delegate.applicationDidFinishLaunching(
        Notification(name: NSApplication.didFinishLaunchingNotification)
    )
    return try #require(application.windows.first {
        !existingWindows.contains(ObjectIdentifier($0))
    })
}

@MainActor
private final class TraceTestTransport: PresentationTraceTransport {
    private var receive: (@MainActor (String, PresentationTraceResponseSink) -> Void)?

    func start(
        namespace _: String,
        receive: @escaping @MainActor (String, PresentationTraceResponseSink) -> Void
    ) throws {
        self.receive = receive
    }

    func stop() {
        receive = nil
    }

    func send(
        command: PresentationTraceWireProtocol.Command,
        requestID: UUID = UUID()
    ) -> TraceResponseCollector {
        let collector = TraceResponseCollector()
        let request = PresentationTraceWireProtocol.Request(id: requestID, command: command)
        receive?(
            PresentationTraceWireProtocol.encode(request),
            PresentationTraceResponseSink { payload in
                if let response = PresentationTraceWireProtocol.decodeResponse(payload) {
                    collector.responses.append(response)
                }
            }
        )
        return collector
    }
}

@MainActor
private final class TraceResponseCollector {
    var responses: [PresentationTraceWireProtocol.Response] = []
}

private actor TraceRasterDecodeGate {
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilStarted() async {
        guard !started else { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func waitUntilReleased() async {
        started = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
        guard !released else { return }
        await withCheckedContinuation { releaseWaiters.append($0) }
    }

    func release() {
        released = true
        releaseWaiters.forEach { $0.resume() }
        releaseWaiters.removeAll()
    }
}

private struct TraceRasterDecoder: RasterDecoder {
    let delayedURL: URL
    let gate: TraceRasterDecodeGate

    func decode(_ url: URL, frameIndex: Int, maxPixelSize _: Int) async throws -> RasterDecode {
        if url.standardizedFileURL == delayedURL.standardizedFileURL {
            await gate.waitUntilReleased()
            try Task.checkCancellation()
        }
        let context = CGContext(
            data: nil,
            width: 640,
            height: 360,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(NSColor.systemTeal.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
        return RasterDecode(
            image: context.makeImage()!,
            sourceGeometry: .pixels(CGSize(width: 640, height: 360)),
            formatName: "TRACE",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil,
            temporalModel: .still
        )
    }
}

@MainActor
private func traceImageView(in view: NSView?) -> CanvasImageView? {
    guard let view else { return nil }
    if let image = view as? CanvasImageView { return image }
    return view.subviews.lazy.compactMap { traceImageView(in: $0) }.first
}

@MainActor
private func traceWaitUntil(
    timeout: Duration = .seconds(5),
    _ condition: @escaping @MainActor () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !condition(), clock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(condition())
}

private extension ViewerModel {
    var traceReadyAssetURL: URL? {
        guard case let .presented(asset, .raster) = state else { return nil }
        return asset.url
    }
}
