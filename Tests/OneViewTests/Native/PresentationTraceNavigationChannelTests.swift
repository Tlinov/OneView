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
    @Test(.requiresDesktop) func measurementRequiresAnExposedDrawAndLosingExposureInvalidatesTheScope() async throws {
        let files = try makeTraceRasterFiles()
        defer { try? FileManager.default.removeItem(at: files.directory) }
        let transport = TraceTestTransport()
        let channel = try #require(PresentationTraceNavigationChannel(
            namespace: UUID().uuidString.lowercased(),
            transport: transport
        ))
        let viewer = makeTraceViewer(files: files)
        try channel.start(viewer: viewer)
        let delegate = OneViewApplicationDelegate(viewer: viewer, presentationTraceChannel: channel)
        let window = try launchTraceViewer(delegate: delegate, files: [files.first])
        defer {
            channel.stop()
            window.close()
        }

        #expect(transport.send(command: .beginMeasurement).responses.map(\.acknowledgement) == [
            .unavailable,
        ])
        // The coordinator orders the window on the turn after mount. Forcing
        // focus earlier lets that queued order undo the later orderOut.
        try await traceWaitUntil {
            viewer.traceReadyAssetURL == files.first && viewer.pendingCandidate == nil && window.isVisible
        }
        try await NativeTestApplication.withInputFocus(in: window) {
            let ready = transport.send(command: .ready)
            try await traceWaitUntil { ready.responses.count == 1 }
            expectMountedRaster(ready)
            #expect(transport.send(command: .beginMeasurement).responses.map(\.acknowledgement) == [.applied])
            #expect(transport.send(command: .beginMeasurement).responses.map(\.acknowledgement) == [.busy])
            #expect(transport.send(command: .endMeasurement).responses.map(\.acknowledgement) == [.applied])
            #expect(transport.send(command: .endMeasurement).responses.map(\.acknowledgement) == [.unavailable])
            #expect(transport.send(command: .beginMeasurement).responses.map(\.acknowledgement) == [.applied])
            window.orderOut(nil)
            try await traceWaitUntil { !window.isVisible && !window.occlusionState.contains(.visible) }
            #expect(transport.send(command: .endMeasurement).responses.map(\.acknowledgement) == [.unavailable])
            #expect(transport.send(command: .beginMeasurement).responses.map(\.acknowledgement) == [.unavailable])
        }
    }

    @MainActor
    @Test(.requiresDesktop)
    func hiddenAcceptedMountWaitsForExposureAndNativeDrawAndRetriesShareOneResponse() async throws {
        let files = try makeTraceRasterFiles()
        defer { try? FileManager.default.removeItem(at: files.directory) }
        let transport = TraceTestTransport()
        let channel = try #require(PresentationTraceNavigationChannel(
            namespace: UUID().uuidString.lowercased(), transport: transport
        ))
        let viewer = makeTraceViewer(files: files)
        try channel.start(viewer: viewer)
        let delegate = OneViewApplicationDelegate(viewer: viewer, presentationTraceChannel: channel)
        let window = try launchTraceViewer(delegate: delegate, files: [files.first])
        defer {
            channel.stop()
            window.close()
        }
        try await traceWaitUntil {
            viewer.traceReadyAssetURL == files.first
                && viewer.pendingCandidate == nil
                && traceImageView(in: window.contentView)?.assetURL == files.first
                && window.isVisible
        }
        window.orderOut(nil)
        // Wait for WindowServer to finish hiding the accepted surface before
        // reordering it. A yield alone can coalesce the two occlusion changes.
        try await traceWaitUntil { !window.isVisible && !window.occlusionState.contains(.visible) }
        let paint = TraceNativePaintView(frame: CGRect(x: 0, y: 0, width: 12, height: 12))
        window.contentView?.addSubview(paint)
        paint.needsDisplay = true
        let requestID = UUID()
        let first = transport.send(command: .ready, requestID: requestID)
        let retry = transport.send(command: .ready, requestID: requestID)
        await Task.yield()
        #expect(first.responses.isEmpty)
        #expect(retry.responses.isEmpty)
        // AppKit may prepaint an ordered-out window; that is not exposure.
        #expect(!window.isVisible)
        try await NativeTestApplication.withInputFocus(in: window) {
            try await traceWaitUntil { first.responses.count == 1 && retry.responses.count == 1 }
            #expect(window.occlusionState.contains(.visible))
            #expect(window.isKeyWindow && NSApp.isActive)
            expectMountedRaster(first)
            #expect(retry.responses == first.responses)
            #expect(paint.drawCount > 0)
            #expect(transport.send(command: .ready, requestID: requestID).responses == first.responses)
        }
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
    @Test(.requiresDesktop) func delayedRasterNavigationRepliesOnlyAfterTheExactSurfaceMount() async throws {
        let files = try makeTraceRasterFiles()
        let directory = files.directory
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstURL = files.first
        let secondURL = files.second

        let gate = TraceRasterDecodeGate()
        let viewer = makeTraceViewer(files: files, gate: gate)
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

        try await NativeTestApplication.withInputFocus(in: window) {
            try await traceWaitUntil {
                viewer.traceReadyAssetURL == firstURL
                    && traceImageView(in: window.contentView)?.assetURL == firstURL
                    && viewer.pendingCandidate == nil
            }
            let ready = transport.send(command: .ready)
            try await traceWaitUntil { ready.responses.count == 1 }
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
}

@MainActor
private func expectMountedRaster(_ collector: TraceResponseCollector) {
    #expect(collector.responses.map(\.acknowledgement) == [.mounted])
    #expect(collector.responses.map(\.family) == [.raster])
}
