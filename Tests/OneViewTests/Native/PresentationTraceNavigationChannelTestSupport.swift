import AppKit
import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

struct TraceRasterFiles {
    let directory: URL
    let first: URL
    let second: URL
}

@MainActor
func makeTraceViewer(files: TraceRasterFiles, gate: TraceRasterDecodeGate = TraceRasterDecodeGate()) -> ViewerModel {
    ViewerModel(
        pipeline: RasterPipeline(decoder: TraceRasterDecoder(delayedURL: files.second, gate: gate)),
        presentationResolver: presentationResolverFixture(.raster)
    )
}

@MainActor
final class TraceNativePaintView: NSView {
    private(set) var drawCount = 0

    override func draw(_ dirtyRect: NSRect) {
        drawCount += 1
        NSColor.systemTeal.setFill()
        dirtyRect.fill()
    }
}

func makeTraceRasterFiles() throws -> TraceRasterFiles {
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
func launchTraceViewer(
    delegate: OneViewApplicationDelegate,
    files: [URL]
) throws -> NSWindow {
    NativeTestApplication.prepareForVisibleEvidence()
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
final class TraceTestTransport: PresentationTraceTransport {
    var receive: (@MainActor (String, PresentationTraceResponseSink) -> Void)?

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
final class TraceResponseCollector {
    var responses: [PresentationTraceWireProtocol.Response] = []
}

actor TraceRasterDecodeGate {
    var started = false
    var released = false
    var startWaiters: [CheckedContinuation<Void, Never>] = []
    var releaseWaiters: [CheckedContinuation<Void, Never>] = []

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

struct TraceRasterDecoder: RasterDecoder {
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
func traceImageView(in view: NSView?) -> CanvasImageView? {
    guard let view else { return nil }
    if let image = view as? CanvasImageView { return image }
    return view.subviews.lazy.compactMap { traceImageView(in: $0) }.first
}

@MainActor
func traceWaitUntil(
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

extension ViewerModel {
    var traceReadyAssetURL: URL? {
        guard case let .presented(asset, .raster) = state else { return nil }
        return asset.url
    }
}
