import AppKit
import Foundation
@testable import OneView
import Testing

@Suite(
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_NATIVE_PRESENTATION_BENCHMARK"] == "1")
)
struct NativePresentationBenchmarkTests {
    @MainActor
    @Test("Warm native presentations reach their first exact frame within budget")
    func recordsWarmFirstFramePerformance() async throws {
        let environment = ProcessInfo.processInfo.environment
        let mode = try #require(environment["ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_MODE"])
        let budgets = ReleasePerformanceBudgets.shared.manifest.nativePresentation
        let output = URL(fileURLWithPath: environment["ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_OUTPUT"]
            ?? FileManager.default.currentDirectoryPath + "/Build/Benchmarks/native-presentations-latest.json")
        let partialDirectory = try URL(fileURLWithPath: #require(
            environment["ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_PARTIAL_DIRECTORY"]
        ))
        if mode == "aggregate" {
            try aggregateReceipts(in: partialDirectory, output: output)
            return
        }
        let family = try #require(NativePresentationFamily(rawValue: mode))
        try await record(
            family,
            budgets: budgets,
            partialDirectory: partialDirectory
        )
    }

    private func aggregateReceipts(in directory: URL, output: URL) throws {
        let partials = try NativePresentationFamily.allCases.map { family in
            try NativeBenchmarkFamilyReceipt.read(
                from: directory.appendingPathComponent("\(family.rawValue).json")
            )
        }
        let receipt = try NativePresentationBenchmarkReceipt.aggregate(
            partials,
            generatedAt: ISO8601DateFormatter().string(from: Date())
        )
        try receipt.write(to: output)
        print("Receipt: \(output.path)")
    }

    @MainActor
    private func record(
        _ family: NativePresentationFamily,
        budgets: NativePresentationReleaseBudget,
        partialDirectory: URL
    ) async throws {
        let corpus = try NativePresentationBenchmarkCorpus()
        defer { corpus.remove() }
        let resourceBudget = PresentationMemoryBudget(
            maximumRetainedBytes: 128 * 1024 * 1024,
            maximumTransientBytes: 1024 * 1024 * 1024
        )
        let repository = PresentationSourceRepository(resourceBudget: resourceBudget)
        let svgWebEnvironment = SVGWebEnvironment(memoryBudget: resourceBudget)
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 720, height: 520)
        )
        let window = NSWindow(
            contentRect: host.bounds,
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        NativeEvidenceApplication.present(window)
        defer {
            host.mount(nil)
            window.orderOut(nil)
        }
        let context = NativePresentationBenchmarkContext(
            corpus: corpus,
            repository: repository,
            svgWebEnvironment: svgWebEnvironment,
            host: host
        )

        let metric = try await measureFamily(
            family,
            sampleCount: budgets.samplesPerFamily,
            context: context
        )

        let receipt = try NativeBenchmarkFamilyReceipt(
            identity: .current(corpusHash: BenchmarkCorpusIdentity.hash(files: [
                corpus.pdf,
                corpus.svg,
                corpus.video,
                corpus.systemPreview,
            ])),
            environment: NativePresentationBenchmarkEnvironment(
                generatedAt: ISO8601DateFormatter().string(from: Date()),
                hardwareModel: BenchmarkEnvironmentProbe.hardwareModel,
                operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString
            ),
            family: family,
            metric: metric,
            budgets: budgets
        )
        let partialOutput = partialDirectory.appendingPathComponent("\(family.rawValue).json")
        try receipt.write(to: partialOutput)

        print("Partial receipt: \(partialOutput.path)")
    }

    @MainActor
    private func measureFamily(
        _ family: NativePresentationFamily,
        sampleCount: Int,
        context: NativePresentationBenchmarkContext
    ) async throws -> NativePresentationBenchmarkMetric {
        do {
            _ = try await measure(family, context: context)
            var samples: [Double] = []
            for _ in 0 ..< sampleCount {
                try await samples.append(measure(family, context: context))
            }
            let metric = NativePresentationBenchmarkMetric(samples)
            print("  \(family.rawValue) warm first frame p95: \(metric.p95Milliseconds) ms")
            print("    samples: \(metric.samplesMilliseconds)")
            return metric
        } catch {
            throw NativePresentationBenchmarkError.preparation(
                family: family,
                cause: error.localizedDescription
            )
        }
    }

    @MainActor
    private func measure(
        _ family: NativePresentationFamily,
        context: NativePresentationBenchmarkContext
    ) async throws -> Double {
        switch family {
        case .pdf:
            try await measurePDF(
                context.corpus.pdf,
                repository: context.repository,
                host: context.host
            )
        case .svg:
            try await measureSVG(
                context.corpus.svg,
                repository: context.repository,
                webEnvironment: context.svgWebEnvironment,
                host: context.host
            )
        case .video:
            try await measureVideo(
                context.corpus.video,
                repository: context.repository,
                host: context.host
            )
        case .systemPreview:
            try await measureSystemPreview(
                context.corpus.systemPreview,
                repository: context.repository,
                host: context.host
            )
        }
    }

    @MainActor
    private func measurePDF(
        _ url: URL,
        repository: PresentationSourceRepository,
        host: PresentationPreparationHostView
    ) async throws -> Double {
        await repository.prefetch(ImageAsset(url: url), plan: .pdf)
        let started = DispatchTime.now().uptimeNanoseconds
        let source = try await repository.takePDF(url)
        let presentation = try await PDFPresentationController.load(source, pageIndex: 0)
        host.mount(.pdf(presentation))
        defer { presentation.invalidate() }
        try await presentation.prepare()
        return Self.milliseconds(since: started)
    }

    @MainActor
    private func measureSVG(
        _ url: URL,
        repository: PresentationSourceRepository,
        webEnvironment: SVGWebEnvironment,
        host: PresentationPreparationHostView
    ) async throws -> Double {
        await repository.prefetch(ImageAsset(url: url), plan: .svg)
        let started = DispatchTime.now().uptimeNanoseconds
        let document = try await repository.takeSVG(url)
        let presentation = SVGPresentationController(
            source: document,
            autoplay: false,
            webEnvironment: webEnvironment
        )
        host.mount(.svg(presentation))
        defer { presentation.invalidate() }
        try await presentation.prepare()
        return Self.milliseconds(since: started)
    }

    @MainActor
    private func measureVideo(
        _ url: URL,
        repository: PresentationSourceRepository,
        host: PresentationPreparationHostView
    ) async throws -> Double {
        await repository.prefetch(ImageAsset(url: url), plan: .video)
        let started = DispatchTime.now().uptimeNanoseconds
        let source = try await repository.takeVideo(url)
        let presentation = VideoPlaybackController.load(source)
        host.mount(.video(presentation))
        defer { presentation.invalidate() }
        try await presentation.prepare()
        return Self.milliseconds(since: started)
    }

    @MainActor
    private func measureSystemPreview(
        _ url: URL,
        repository: PresentationSourceRepository,
        host: PresentationPreparationHostView
    ) async throws -> Double {
        await repository.prefetch(
            ImageAsset(url: url),
            plan: .systemPreview
        )
        let started = DispatchTime.now().uptimeNanoseconds
        let source = try await repository.takeSystemPreview(url)
        let presentation = SystemPreviewController(
            url: url,
            autoplay: false,
            sourceGeometry: source.sourceGeometry,
            sourceFingerprint: source.sourceFingerprint,
            warmFrame: source.warmFrame
        )
        host.mount(.systemPreview(presentation))
        defer { presentation.invalidate() }
        try await presentation.prepare()
        return Self.milliseconds(since: started)
    }

    private static func milliseconds(since started: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
    }
}

@MainActor
private struct NativePresentationBenchmarkContext {
    let corpus: NativePresentationBenchmarkCorpus
    let repository: PresentationSourceRepository
    let svgWebEnvironment: SVGWebEnvironment
    let host: PresentationPreparationHostView
}

private struct NativePresentationBenchmarkCorpus {
    let directory: URL
    let pdf: URL
    let svg: URL
    let video: URL
    let systemPreview: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-native-benchmark-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        pdf = directory.appendingPathComponent("vector-document.pdf")
        let pdfFixture = try #require(Bundle.module.url(
            forResource: "native-benchmark",
            withExtension: "pdf",
            subdirectory: "Fixtures"
        ))
        try FileManager.default.copyItem(at: pdfFixture, to: pdf)

        svg = directory.appendingPathComponent("live-vector.svg")
        try Data(
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="720" height="520" viewBox="0 0 720 520">
              <defs>
                <linearGradient id="paint">
                  <stop stop-color="#64d2ff"/>
                  <stop offset="1" stop-color="#5e5ce6"/>
                </linearGradient>
                <filter id="soft"><feGaussianBlur stdDeviation="3"/></filter>
              </defs>
              <rect width="720" height="520" rx="64" fill="url(#paint)"/>
              <circle cx="360" cy="260" r="96" fill="#ff9f0a" filter="url(#soft)"/>
              <text x="360" y="280" text-anchor="middle"
                    font-family="-apple-system" font-size="48" fill="white">OneView</text>
            </svg>
            """.utf8
        ).write(to: svg)

        video = try #require(Bundle.module.url(
            forResource: "video-playback",
            withExtension: "mov",
            subdirectory: "Fixtures"
        ))

        systemPreview = directory.appendingPathComponent("system-document.rtf")
        let systemPreviewFixture = try #require(Bundle.module.url(
            forResource: "system-preview",
            withExtension: "rtf",
            subdirectory: "Fixtures"
        ))
        try FileManager.default.copyItem(at: systemPreviewFixture, to: systemPreview)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}
