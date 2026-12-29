import AppKit
@testable import OneView
import OneViewTestSupport
import Testing
@preconcurrency import WebKit

extension SVGWebEnvironmentTests {
    private static let drawing = """
    <defs>
      <linearGradient id="sky"><stop stop-color="#113355"/><stop offset="1" stop-color="#557799"/></linearGradient>
      <filter id="soft"><feGaussianBlur stdDeviation="1"/></filter>
    </defs>
    <rect width="120" height="80" fill="url(#sky)"/>
    <circle cx="60" cy="40" r="30" fill="#ff0000" filter="url(#soft)"/>
    <text x="60" y="24" font-family="-apple-system" font-size="12" text-anchor="middle" fill="white">Field</text>
    """

    @Test func factoryRendersSourceAtDisplayDensityAndOpensOriginalDocumentOnlyWhenRequested() async throws {
        let file = try vectorFixture(Self.drawing)
        defer { try? FileManager.default.removeItem(at: file) }
        let factory = PresentationCandidateFactory()
        let candidate = try await factory.makeCandidate(for: ImageAsset(url: file), options: .init())
        guard case let .svg(svg)? = candidate.presentation else {
            Issue.record("SVG candidate missing")
            return
        }
        let host = Host(svg)
        defer { host.close() }
        let canvas = svg.canvasView
        #expect(canvas.installedView == nil)
        try await candidate.prepare()
        _ = try await candidate.commit()
        svg.revealFullDetail()
        let frame = try #require(canvas.nativeImage)
        #expect(frame.width == Int(120 * host.window.backingScaleFactor))
        #expect(frame.height == Int(80 * host.window.backingScaleFactor))
        #expect(canvas.installedView == nil)
        let imageView = try #require(canvas.subviews.first { $0 !== canvas.inputSurface })
        #expect(imageView.layer?.contents as AnyObject? === frame)
        #expect(imageView.layer?.contentsScale == host.window.backingScaleFactor)
        #expect(!svg.isPlaying)
        #expect(try pixel(frame) == [255, 0, 0, 255])
        let content = try await svg.evaluateInSVGDocument("document.querySelector('text').textContent")
        #expect(content as? String == "Field")
        #expect(canvas.nativeImage == nil)
        #expect(imageView.superview == nil)
        #expect(imageView.layer?.contents == nil)
        #expect(canvas.installedView?.url == svg.resourceHandler.sourceURL)
        #expect(canvas.installedView?.alphaValue == 1)
    }

    @Test func openingCannotSupplyAnotherFileOrAReplacedDrawing() async throws {
        let file = try vectorFixture(Self.drawing)
        defer { try? FileManager.default.removeItem(at: file) }
        let replacement = try vectorFixture("<rect width='120' height='80' fill='blue'/>")
        defer { try? FileManager.default.removeItem(at: replacement) }
        let factory = PresentationCandidateFactory()
        let opening = try #require(factory.beginSVGOpening(
            file, backing: 2, available: CGSize(width: 512, height: 512), minimum: .zero
        ))
        let first = try await opening.value(for: file)
        #expect(first?.image?.width == 240)
        let other = try await opening.value(for: replacement)
        #expect(other == nil)
        try Data(contentsOf: replacement).write(to: file, options: .atomic)
        let stale = try await opening.value(for: file)
        #expect(stale == nil)

        var options = PresentationCandidateOptions()
        options.svgOpening = opening
        let candidate = try await factory.makeCandidate(for: ImageAsset(url: file), options: options)
        guard case let .svg(svg)? = candidate.presentation else {
            Issue.record("Replaced SVG missing")
            return
        }
        let host = Host(svg)
        defer { host.close() }
        try await candidate.prepare()
        _ = try await candidate.commit()
        let image = try #require(svg.canvasView.nativeImage)
        #expect(try pixel(image) == [0, 0, 255, 255])
    }

    @Test func anEarlyReadFailureOnlyBelongsToTheVersionThatFailed() async throws {
        let file = try vectorFixture(Self.drawing)
        defer { try? FileManager.default.removeItem(at: file) }
        let resolver = PresentationResolver { _ in throw PresentationPreparationError.unreadable }
        let factory = PresentationCandidateFactory(resolver: resolver)
        let opening = try #require(factory.beginSVGOpening(
            file, backing: 2, available: CGSize(width: 512, height: 512), minimum: .zero
        ))
        await #expect(throws: PresentationPreparationError.self) {
            _ = try await opening.value(for: file)
        }
        try Data("<svg xmlns='http://www.w3.org/2000/svg' width='300' height='200'/>".utf8)
            .write(to: file, options: .atomic)
        let stale = try await opening.value(for: file)
        #expect(stale == nil)
    }

    @Test func cameraChangesReplaceOnlyTheCurrentFrameAndRetirementNeverCreatesWebKit() async throws {
        let file = try vectorFixture(Self.drawing)
        defer { try? FileManager.default.removeItem(at: file) }
        let source = try SVGPreparedSourceLoader.loadSynchronously(file)
        let environment = SVGWebEnvironment()
        let surface = try SVGVectorSurface(source: #require(source.vector), budget: .shared)
        let svg = SVGPresentationController(
            source: source, autoplay: true, webEnvironment: environment, vectorSurface: surface
        )
        let host = Host(svg)
        defer { host.close() }
        try await svg.prepare()
        let canvas = svg.canvasView
        let first = try #require(canvas.nativeImage)
        for scale: CGFloat in [2, 1, 3, 2] {
            canvas.frame.size = CGSize(width: 120 * scale, height: 80 * scale)
            canvas.imageCanvasSetMagnification(scale, centeredAt: .zero)
        }
        try await svg.prepare()
        let last = try #require(canvas.nativeImage)
        #expect(last !== first)
        #expect(try pixel(first) == [255, 0, 0, 255])
        #expect(last.width == first.width * 2)
        #expect(last.height == first.height * 2)
        #expect(try pixel(last) == [255, 0, 0, 255])
        svg.invalidate()
        canvas.frame.size = CGSize(width: 120, height: 80)
        await Task.yield()
        #expect(canvas.nativeImage == nil)
        #expect(canvas.installedView == nil)
        #expect(try pixel(last) == [255, 0, 0, 255])
        #expect(!environment.containsRoute(for: svg.resourceHandler))
        await #expect(throws: CancellationError.self) { try await svg.prepare() }
    }

    @Test func cancelledStagingCannotCommitAnIndependentFrame() async throws {
        let file = try vectorFixture(Self.drawing)
        defer { try? FileManager.default.removeItem(at: file) }
        let source = try SVGPreparedSourceLoader.loadSynchronously(file)
        let vector = try #require(source.vector)
        let surface = SVGVectorSurface(source: vector, budget: .shared)
        let svg = SVGPresentationController(source: source, autoplay: false, vectorSurface: surface)
        let host = Host(svg)
        defer { host.close() }
        host.view.mount(nil)
        host.view.stageDrawing(svg, viewport: host.view.bounds.size)
        #expect(host.view.stagedCanvas === svg.canvasView)
        host.view.unmount(preserving: nil)

        await #expect(throws: CancellationError.self) { try await svg.prepare() }
        #expect(host.view.stagedCanvas == nil)
        #expect(svg.canvasView.window == nil)
        #expect(svg.canvasView.installedView == nil)
    }

    @Test func aDetachedDrawingCanFallBackOnlyInItsOwnPreparationHost() async throws {
        let file = try vectorFixture(Self.drawing)
        defer { try? FileManager.default.removeItem(at: file) }
        let source = try SVGPreparedSourceLoader.loadSynchronously(file)
        let vector = try #require(source.vector)
        let budget = PresentationMemoryBudget(maximumRetainedBytes: 32, maximumTransientBytes: 256)
        func drawing() -> SVGPresentationController {
            SVGPresentationController(
                source: source, autoplay: false,
                vectorSurface: SVGVectorSurface(source: vector, budget: budget)
            )
        }
        let first = drawing()
        let next = drawing()
        let host = Host(first)
        defer {
            next.invalidate()
            host.close()
        }
        host.view.mount(nil)
        let viewport = host.view.bounds.size
        host.view.stageDrawing(first, viewport: viewport)
        #expect(first.canvasView.window == nil)
        host.view.stageDrawing(next, viewport: viewport)
        await #expect(throws: CancellationError.self) { try await first.prepare() }
        #expect(first.canvasView.installedView == nil)
        #expect(host.view.stagedCanvas === next.canvasView)
        #expect(host.view.subviews.isEmpty)

        try await next.prepare()
        #expect(next.canvasView.window === host.window)
        #expect(next.canvasView.superview === host.view)
        #expect(next.canvasView.preparationHost == nil)
        #expect(next.canvasView.installedView?.url == next.resourceHandler.sourceURL)
        #expect(next.canvasView.nativeImage == nil)
    }

    @Test func unsupportedDrawingAndSmallMemoryBudgetUseWholeOriginal() async throws {
        for item in [Self.drawing, Self.drawing + "<text x='1' y='22' font-size='10'>Literal</text>"] {
            let file = try vectorFixture(item)
            defer { try? FileManager.default.removeItem(at: file) }
            let source = try SVGPreparedSourceLoader.loadSynchronously(file)
            let budget = PresentationMemoryBudget(maximumRetainedBytes: 32, maximumTransientBytes: 256)
            let selectedBudget: PresentationMemoryBudget = item == Self.drawing ? budget : .shared
            let surface = source.vector.map { SVGVectorSurface(source: $0, budget: selectedBudget) }
            let svg = SVGPresentationController(source: source, autoplay: false, vectorSurface: surface)
            let host = Host(svg)
            defer { host.close() }
            try await svg.prepare()
            #expect(svg.canvasView.installedView?.url == svg.resourceHandler.sourceURL)
            #expect(svg.canvasView.nativeImage == nil)
            let count = try await svg.evaluateInSVGDocument("document.querySelectorAll('text').length")
            #expect(count as? Int == (item == Self.drawing ? 1 : 2))
        }
    }

    @Test func aClippedFilterOrUnsupportedPathRejectsTheEntireFrame() async throws {
        for element in [
            "<circle cx='60' cy='40' r='2' fill='blue' filter='url(#soft)'/>",
            "<path d='M1 1 L100 30 A 25 25 0 0 1 50 50 Z'/>",
        ] {
            let file = try vectorFixture(Self.drawing + element)
            defer { try? FileManager.default.removeItem(at: file) }
            let vector = try #require(try SVGPreparedSourceLoader.loadSynchronously(file).vector)
            let image = try await vector.render(size: vector.size, backing: 2, magnification: 1, budget: .shared)
            #expect(image == nil)
        }
    }

    @Test func incompleteDrawingCannotEnterTheNativeRenderer() throws {
        for unsupported in [
            "<rect width='12' height='20' style='fill:red'/>", "<script>void 0</script>",
            "<use href='#abc'/>", "<animate attributeName='x'/>", "<image href='a.svg'/>",
            "<text><![CDATA[Markup]]></text>", "<g opacity='.3'/>", "<mask id='m'/>",
            "<rect id='same'/><rect id='same'/>", "<svg width='23' height='23'/>",
            "<?xml-stylesheet type='text/css' href='a.css'?>",
        ] {
            let url = try vectorFixture(Self.drawing + unsupported)
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(try SVGPreparedSourceLoader.loadSynchronously(url).vector == nil)
        }
    }

    private func pixel(_ surface: IOSurface) throws -> [UInt8] {
        let image = try #require(surfacePixels(surface))
        let data = try #require(image.dataProvider?.data)
        let offset = image.bytesPerRow * (image.height / 2) + (image.width / 2) * 4
        let bytes = try #require(CFDataGetBytePtr(data))
        return Array(UnsafeBufferPointer(start: bytes.advanced(by: offset), count: 4))
    }

    private func vectorFixture(_ item: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("drawing-\(UUID()).svg")
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="120" height="80" viewBox="0 0 120 80">\(item)</svg>
        """
        try Data(svg.utf8).write(to: file)
        return file
    }

    @MainActor private final class Host {
        let window: NSWindow
        let svg: SVGPresentationController
        let view = PresentationPreparationHostView(frame: CGRect(x: 0, y: 0, width: 120, height: 80))

        init(_ svg: SVGPresentationController) {
            self.svg = svg
            window = NSWindow(contentRect: view.bounds, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
            NativeTestApplication.present(window)
            view.mount(.svg(svg))
        }

        func close() {
            view.mount(nil)
            svg.invalidate()
            window.orderOut(nil)
        }
    }
}
