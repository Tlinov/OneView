import AppKit
import Foundation
@testable import OneView
import PDFKit
import Testing

extension NativePresentationBenchmarkTests {
    @MainActor
    @Test("PDF cold opening and rendered input honor the existing flagship budgets")
    func recordsPDFReadingPerformance() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_MODE"] == "pdf" else { return }
        let budgets = ReleasePerformanceBudgets.shared.manifest
        let fixture = PDFPresentationIntegrationTests()
        let url = try fixture.makeDocument()
        let corpus = try readingCorpus(from: url)
        defer { for file in corpus {
            try? FileManager.default.removeItem(at: file)
        } }
        var cold: [Double] = []
        let host = PDFPresentationTestWindow.shared.host
        for index in 0 ..< budgets.pdf.coldSamples {
            let file = corpus[index % corpus.count]
            let start = DispatchTime.now().uptimeNanoseconds
            // New source and PDFDocument each time: no presentation/repository cache.
            let source = try await PDFPreparedSource.load(file)
            let presentation = try await PDFPresentationController.load(source, pageIndex: 0)
            host.mount(.pdf(presentation))
            try await presentation.prepare()
            let page = try #require(presentation.document.page(at: 0))
            _ = try await fixture.renderedMark(presentation.canvasView.pdfView, page: page)
            cold.append(elapsed(since: start))
            presentation.invalidate()
        }
        let source = try await PDFPreparedSource.load(url)
        let presentation = try await PDFPresentationController.load(source, pageIndex: 0)
        host.mount(.pdf(presentation))
        defer { presentation.invalidate() }
        try await presentation.prepare()
        let samples = try await samplePDFInput(presentation, fixture: fixture)
        let response = samples.response
        let anchorErrors = samples.anchorErrors
        let period = samples.period
        let coldMetric = NativePresentationBenchmarkMetric(cold)
        let inputMetric = NativePresentationBenchmarkMetric(response)
        let p99 = response.sorted()[Int(ceil(Double(response.count) * 0.99)) - 1]
        let maximumAnchorError = anchorErrors.max() ?? .infinity
        let receipt = try PDFReadingBenchmarkReceipt(
            identity: .current(corpusHash: BenchmarkCorpusIdentity.hash(files: corpus)),
            operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
            displayPeriodMilliseconds: period, corpusPageCounts: [2, 20, 50],
            cold: coldMetric, renderedResponse: inputMetric, responseP99Milliseconds: p99,
            maximumAnchorErrorPhysicalPixels: maximumAnchorError
        )
        let outputPath = try #require(environment["ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_PARTIAL_DIRECTORY"])
        let directory = URL(fileURLWithPath: outputPath)
        let output = directory.deletingLastPathComponent().appendingPathComponent("pdf-reading-latest.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: output, options: .atomic)
        print("PDF reading receipt: \(output.path)")
        print("Cold p95: \(coldMetric.p95Milliseconds) ms; input p95/p99: \(inputMetric.p95Milliseconds)/\(p99) ms")
        #expect(coldMetric.p95Milliseconds <= budgets.pdf.coldP95Milliseconds)
        #expect(inputMetric.p95Milliseconds <= period * budgets.interaction.responseP95DisplayPeriods)
        #expect(p99 <= period * budgets.interaction.responseP99DisplayPeriods)
        #expect(maximumAnchorError <= budgets.interaction.maximumAnchorErrorPhysicalPixels)
    }

    @MainActor
    private func readingCorpus(from source: URL) throws -> [URL] {
        var files = [source]
        for pageCount in [20, 50] {
            let document = try #require(PDFDocument(url: source))
            let template = try #require(document.page(at: 1))
            while document.pageCount < pageCount {
                let page = try #require(template.copy() as? PDFPage)
                document.insert(page, at: document.pageCount)
            }
            let output = source.deletingLastPathComponent()
                .appendingPathComponent("ordinary-\(pageCount)-\(UUID()).pdf")
            #expect(document.write(to: output))
            files.append(output)
        }
        return files
    }

    private struct PDFInputSamples {
        let response: [Double]
        let anchorErrors: [Double]
        let period: Double
    }

    @MainActor
    private func samplePDFInput(
        _ presentation: PDFPresentationController,
        fixture: PDFPresentationIntegrationTests
    ) async throws -> PDFInputSamples {
        let budgets = ReleasePerformanceBudgets.shared.manifest
        let view = presentation.canvasView.pdfView
        let page = try #require(presentation.document.page(at: 0))
        presentation.setScale(3)
        let landmark = CGPoint(x: 188, y: 98)
        let anchor = CGPoint(x: 300, y: 200)
        presentation.positionDocument(point: landmark, on: page, at: anchor)
        let initial = try await fixture.renderedMark(view, page: page)
        let displayClock = PDFDisplayFrameClock(view: view)
        defer { displayClock.stop() }
        var response: [Double] = []
        var anchorErrors: [Double] = []
        for index in 0 ..< budgets.interaction.minimumEvents {
            let start = CACurrentMediaTime()
            if index % 4 < 2 {
                presentation.zoom(by: index.isMultiple(of: 2) ? 1.025 : 1 / 1.025, at: anchor)
            } else {
                let scroll = try #require(view.nativeScrollView)
                let before = scroll.contentView.bounds.origin
                let nativeEvent = try #require(CGEvent(
                    scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                    wheel1: index.isMultiple(of: 2) ? 12 : -12, wheel2: 0, wheel3: 0
                ))
                nativeEvent.flags = []
                let event = try #require(NSEvent(cgEvent: nativeEvent))
                #expect(view.routeScroll(event))
                scroll.scrollWheel(with: event)
                #expect(scroll.contentView.bounds.origin != before)
            }
            view.displayIfNeeded()
            CATransaction.flush()
            let result = try await displayedPDFResponse(view, page: page, clock: displayClock, after: start)
            let rendered = result.mark
            response.append((result.timestamp - start) * 1000)
            if index % 4 < 2 {
                anchorErrors.append(max(
                    abs(rendered.center.x - initial.center.x),
                    abs(rendered.center.y - initial.center.y)
                ))
            }
        }
        let period = 1000 / Double(view.window?.screen?.maximumFramesPerSecond ?? 60)
        return PDFInputSamples(response: response, anchorErrors: anchorErrors, period: period)
    }

    private struct PDFDisplayedResponse {
        let timestamp: CFTimeInterval
        let mark: PDFRenderedSurfaceProbe.Mark
    }

    @MainActor
    private func displayedPDFResponse(
        _ view: PDFView, page: PDFPage, clock: PDFDisplayFrameClock, after start: CFTimeInterval
    ) async throws -> PDFDisplayedResponse {
        let rectangle = view.convert(CGRect(x: 180, y: 90, width: 16, height: 16), from: page)
        let backing = view.window?.backingScaleFactor ?? 1
        let expected = CGRect(
            x: rectangle.minX * backing,
            y: (view.bounds.height - rectangle.maxY) * backing,
            width: rectangle.width * backing,
            height: rectangle.height * backing
        )
        var timestamp = start
        while timestamp - start < 1 {
            timestamp = await clock.frame(after: timestamp)
            guard let image = PDFRenderedSurfaceProbe.snapshot(view, page: page, presented: true),
                  let mark = PDFRenderedSurfaceProbe.landmark(.magenta, in: image) else { continue }
            let errors = [
                abs(mark.bounds.width - expected.width), abs(mark.bounds.height - expected.height),
                abs(mark.center.x - expected.midX), abs(mark.center.y - expected.midY),
            ]
            if errors.allSatisfy({ $0 <= 1 }) {
                return PDFDisplayedResponse(timestamp: timestamp, mark: mark)
            }
        }
        throw PresentationPreparationError.timedOut
    }

    private func elapsed(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }
}

private struct PDFReadingBenchmarkReceipt: Codable {
    let identity: ReleasePerformanceReceiptIdentity
    let operatingSystem: String
    let displayPeriodMilliseconds: Double
    let corpusPageCounts: [Int]
    let cold: NativePresentationBenchmarkMetric
    let renderedResponse: NativePresentationBenchmarkMetric
    let responseP99Milliseconds: Double
    let maximumAnchorErrorPhysicalPixels: Double
}
