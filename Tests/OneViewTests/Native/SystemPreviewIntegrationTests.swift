import AppKit
import Foundation
@testable import OneView
import Testing

struct SystemPreviewIntegrationTests {
    @MainActor
    @Test func firstFramePollingHasOneInjectedBoundedOutcome() async {
        let url = URL(fileURLWithPath: "/tmp/oneview-system-preview-timeout.data")
        var observedTimeout: Duration?
        var invocationCount = 0
        let presentation = SystemPreviewController(
            url: url,
            autoplay: false,
            firstFrameReadiness: { _, _, timeout in
                invocationCount += 1
                observedTimeout = timeout
                throw PresentationPreparationError.timedOut
            }
        )
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 640, height: 420)
        )
        host.mount(.systemPreview(presentation))
        defer { presentation.invalidate() }

        await #expect(throws: PresentationPreparationError.timedOut) {
            try await presentation.prepare()
        }
        #expect(observedTimeout == .seconds(2))
        #expect(invocationCount == 1)
    }

    @MainActor
    @Test func sourceReplacementAtTheFirstFrameBoundaryCannotCommitMixedPreview() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-system-source-\(UUID().uuidString).data")
        try Data("original".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let presentation = SystemPreviewController(
            url: url,
            autoplay: false,
            firstFrameReadiness: { _, _, _ in
                try Data("replacement".utf8).write(to: url, options: .atomic)
            }
        )
        defer { presentation.invalidate() }
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 640, height: 420)
        )
        host.mount(.systemPreview(presentation))

        await #expect(
            throws: PresentationPreparationError.sourceChangedDuringPreparation
        ) {
            try await presentation.prepare()
        }
    }

    @MainActor
    @Test func warmSystemFrameCommitsBeforeTheLiveQuickLookReveal() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-system-warm-\(UUID().uuidString).rtf")
        try Data("{\\rtf1 exact warm frame}".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var readinessCalls = 0
        let warmFrame = try makeWarmFrame()
        let presentation = SystemPreviewController(
            url: url,
            autoplay: false,
            sourceGeometry: warmFrame.sourceGeometry,
            warmFrame: warmFrame,
            firstFrameReadiness: { _, _, timeout in
                readinessCalls += 1
                #expect(timeout == .seconds(2))
            }
        )
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 640, height: 420)
        )
        let window = NSWindow(
            contentRect: host.bounds,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        NativeTestApplication.order(window)
        host.mount(.systemPreview(presentation))
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }

        try await presentation.prepare()
        #expect(presentation.canvasView.hasWarmFrame)
        #expect(readinessCalls == 0)

        presentation.commit()
        try await waitUntil {
            readinessCalls == 1 && !presentation.canvasView.hasWarmFrame
        }
    }

    @MainActor
    @Test func renameRestartsWarmRevealAndReleasesItsCover() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).rtf")
        let moved = url.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).rtf")
        try Data("{\\rtf1 live preview}".utf8).write(to: url)
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: moved)
        }
        var receipts: [SystemPreviewLoadingReceipt] = []
        let warm = try makeWarmFrame()
        let presentation = SystemPreviewController(
            url: url, autoplay: false, sourceGeometry: warm.sourceGeometry, warmFrame: warm,
            firstFrameReadiness: { _, receipt, timeout in
                receipts.append(receipt)
                if receipts.count == 1 { try? await Task.sleep(for: timeout) }
            }
        )
        let host = PresentationPreparationHostView(frame: CGRect(x: 0, y: 0, width: 640, height: 420))
        let window = NSWindow(contentRect: host.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        NativeTestApplication.order(window)
        host.mount(.systemPreview(presentation))
        defer {
            presentation.invalidate()
            window.orderOut(nil)
        }
        let canvas = presentation.canvasView
        weak var cover: NSView?
        cover = canvas.subviews.first { $0 is NSImageView }
        try #require(cover != nil)
        try await presentation.prepare()
        presentation.commit()
        try await waitUntil { receipts.count == 1 }
        try FileManager.default.moveItem(at: url, to: moved)
        presentation.move(to: moved)
        try await waitUntil { receipts.count == 2 && !canvas.hasWarmFrame && cover == nil }
        try #require(receipts.count == 2)
        #expect(!canvas.matches(receipts[0]))
        #expect(canvas.matches(receipts[1]))
        #expect(receipts[1].url == moved.standardizedFileURL)
    }

    @Test func readinessRequiresTwoStableNonBaselineFrames() {
        let baseline = sample(fill: 0)
        let contentA = sample(fill: 80)
        let contentB = sample(fill: 160)
        var policy = StableNativeFramePolicy(baseline: baseline)

        let acceptsBaseline = policy.accepts(baseline)
        let acceptsFirstA = policy.accepts(contentA)
        let acceptsB = policy.accepts(contentB)
        let acceptsSecondA = policy.accepts(contentA)
        let acceptsStableA = policy.accepts(contentA)
        #expect(!acceptsBaseline)
        #expect(!acceptsFirstA)
        #expect(!acceptsB)
        #expect(!acceptsSecondA)
        #expect(acceptsStableA)
    }

    @Test func sampleNeedsBothEnoughChangedBytesAndEnoughTotalDifference() {
        let baseline = sample(fill: 0)
        func changed(_ bytes: [UInt8]) -> NativeFrameSample {
            let padding = Array(repeating: UInt8(0), count: 16 - bytes.count)
            return NativeFrameSample(pixelsWide: 2, pixelsHigh: 2, bytes: Data(bytes + padding))
        }
        #expect(!changed([255]).isMeaningfullyDifferent(from: baseline))
        #expect(!changed(Array(repeating: 7, count: 9)).isMeaningfullyDifferent(from: baseline))
        #expect(!changed([64, 4, 4, 4, 4, 4, 4, 3]).isMeaningfullyDifferent(from: baseline))
        #expect(changed(Array(repeating: 8, count: 8)).isMeaningfullyDifferent(from: baseline))
    }

    @Test func stableUniformContentDiffersFromTheBlankBaseline() {
        let baseline = sample(fill: 0)
        let white = sample(fill: 255)
        var policy = StableNativeFramePolicy(baseline: baseline)

        let acceptsFirstWhite = policy.accepts(white)
        let acceptsStableWhite = policy.accepts(white)
        #expect(white.isMeaningfullyDifferent(from: baseline))
        #expect(!acceptsFirstWhite)
        #expect(acceptsStableWhite)
    }

    @Test func unknownQuickLookDocumentResolvesToTheSystemPresentation() async throws {
        let fixture = try makeWebLocation()
        defer { fixture.cleanUp() }

        #expect(try await PresentationResolver().resolve(fixture.url) == .systemPreview)
    }

    @MainActor
    @Test func systemPresentationMountsOneClosableQuickLookView() async throws {
        let fixture = try makeWebLocation()
        defer { fixture.cleanUp() }
        let presentation = SystemPreviewController(url: fixture.url, autoplay: false)
        let host = PresentationPreparationHostView(frame: CGRect(x: 0, y: 0, width: 640, height: 420))
        let window = NSWindow(
            contentRect: host.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        NativeTestApplication.order(window)
        defer {
            presentation.invalidate()
            #expect(presentation.canvasView.superview == nil)
            window.orderOut(nil)
        }

        host.mount(.systemPreview(presentation))
        try await presentation.prepare()

        #expect(host.subviews.count == 1)
        #expect(host.subviews.first === presentation.canvasView)
        #expect(presentation.canvasView.previewView.previewItem != nil)
        presentation.canvasView.frame.size = CGSize(width: 800, height: 560)
        #expect(presentation.canvasView.previewView.frame == presentation.canvasView.bounds)
    }

    private func makeWebLocation() throws -> SystemPreviewFixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-system-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("OneView.webloc")
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["URL": "https://example.com"],
            format: .xml,
            options: 0
        )
        try data.write(to: url)
        return SystemPreviewFixture(directory: directory, url: url)
    }

    private func sample(fill: UInt8) -> NativeFrameSample {
        NativeFrameSample(
            pixelsWide: 2,
            pixelsHigh: 2,
            bytes: Data(repeating: fill, count: 16)
        )
    }

    private func makeWarmFrame() throws -> PassivePreviewArtifact {
        let context = try #require(CGContext(
            data: nil,
            width: 16,
            height: 10,
            bitsPerComponent: 8,
            bytesPerRow: 64,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(NSColor.systemTeal.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 10))
        let image = try #require(context.makeImage())
        return PassivePreviewArtifact(
            image: image,
            sourceGeometry: .inferredPoints(CGSize(width: 16, height: 10)),
            formatName: "RTF",
            itemIndex: 0,
            itemCount: 1
        )
    }

    @MainActor
    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }
}

private struct SystemPreviewFixture {
    let directory: URL
    let url: URL

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}
