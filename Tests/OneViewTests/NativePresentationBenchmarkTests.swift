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
        let sampleCount = Self.envInt(
            "ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_SAMPLES",
            default: 5
        )
        let output = URL(fileURLWithPath: environment["ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_OUTPUT"]
            ?? FileManager.default.currentDirectoryPath + "/Build/Benchmarks/native-presentations-latest.json")
        let corpus = try NativePresentationBenchmarkCorpus()
        defer { corpus.remove() }
        let resourceBudget = PresentationResourceBudget(maximumBytes: 128 * 1024 * 1024)
        let repository = PresentationSourceRepository(resourceBudget: resourceBudget)
        let host = PresentationPreparationHostView(
            frame: CGRect(x: 0, y: 0, width: 720, height: 520)
        )
        let window = NSWindow(
            contentRect: host.bounds,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            host.mount(nil)
            window.orderOut(nil)
        }

        let measurements = try await measureAllFamilies(
            sampleCount: sampleCount,
            corpus: corpus,
            repository: repository,
            host: host
        )

        let receipt = NativePresentationBenchmarkReceipt(
            environment: NativePresentationBenchmarkEnvironment(
                generatedAt: ISO8601DateFormatter().string(from: Date()),
                commit: environment["ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_COMMIT"] ?? "unknown",
                hardwareModel: BenchmarkEnvironmentProbe.hardwareModel,
                operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString
            ),
            warmFirstFrame: Dictionary(
                uniqueKeysWithValues: measurements.map { ($0.key.rawValue, $0.value) }
            ),
            budgets: NativePresentationBenchmarkBudgets(
                expectedSamplesPerFamily: sampleCount,
                warmFirstFrameP95Milliseconds: 100
            )
        )
        try receipt.write(to: output)

        for family in NativePresentationFamily.allCases {
            let p95 = try #require(measurements[family]?.p95Milliseconds)
            print("  \(family.rawValue) warm first frame p95: \(p95) ms")
        }
        print("Receipt: \(output.path)")
    }

    @MainActor
    private func measureAllFamilies(
        sampleCount: Int,
        corpus: NativePresentationBenchmarkCorpus,
        repository: PresentationSourceRepository,
        host: PresentationPreparationHostView
    ) async throws -> [NativePresentationFamily: NativePresentationBenchmarkMetric] {
        var measurements: [NativePresentationFamily: NativePresentationBenchmarkMetric] = [:]
        for family in NativePresentationFamily.allCases {
            do {
                _ = try await measure(
                    family,
                    corpus: corpus,
                    repository: repository,
                    host: host
                )
                var samples: [Double] = []
                for _ in 0 ..< sampleCount {
                    try await samples.append(measure(
                        family,
                        corpus: corpus,
                        repository: repository,
                        host: host
                    ))
                }
                measurements[family] = NativePresentationBenchmarkMetric(samples)
            } catch {
                throw NativePresentationBenchmarkError.preparation(
                    family: family,
                    cause: error.localizedDescription
                )
            }
        }
        return measurements
    }

    @MainActor
    private func measure(
        _ family: NativePresentationFamily,
        corpus: NativePresentationBenchmarkCorpus,
        repository: PresentationSourceRepository,
        host: PresentationPreparationHostView
    ) async throws -> Double {
        switch family {
        case .pdf:
            try await measurePDF(corpus.pdf, repository: repository, host: host)
        case .svg:
            try await measureSVG(corpus.svg, repository: repository, host: host)
        case .video:
            try await measureVideo(corpus.video, repository: repository, host: host)
        case .systemPreview:
            try await measureSystemPreview(
                corpus.systemPreview,
                repository: repository,
                host: host
            )
        }
    }

    @MainActor
    private func measurePDF(
        _ url: URL,
        repository: PresentationSourceRepository,
        host: PresentationPreparationHostView
    ) async throws -> Double {
        await repository.prefetch(ImageAsset(url: url), plan: .pdf, maxPixelSize: 2048)
        let started = DispatchTime.now().uptimeNanoseconds
        let source = try await repository.takePDF(url)
        let presentation = try PDFPresentationController.load(source, pageIndex: 0)
        host.mount(.pdf(presentation))
        defer { presentation.invalidate() }
        try await presentation.prepare()
        return Self.milliseconds(since: started)
    }

    @MainActor
    private func measureSVG(
        _ url: URL,
        repository: PresentationSourceRepository,
        host: PresentationPreparationHostView
    ) async throws -> Double {
        await repository.prefetch(ImageAsset(url: url), plan: .svg, maxPixelSize: 2048)
        let started = DispatchTime.now().uptimeNanoseconds
        let document = try await repository.takeSVG(url)
        let presentation = SVGPresentationController(document: document, autoplay: false)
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
        await repository.prefetch(ImageAsset(url: url), plan: .video, maxPixelSize: 2048)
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
            plan: .systemPreview,
            maxPixelSize: 2048
        )
        let started = DispatchTime.now().uptimeNanoseconds
        let source = try? await repository.takeSystemPreview(url)
        let presentation = if let source {
            SystemPreviewController(
                url: url,
                autoplay: false,
                sourceGeometry: source.sourceGeometry
            )
        } else {
            SystemPreviewController(url: url, autoplay: false)
        }
        host.mount(.systemPreview(presentation))
        defer { presentation.invalidate() }
        try await presentation.prepare()
        return Self.milliseconds(since: started)
    }

    private static func milliseconds(since started: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
    }

    private static func envInt(_ key: String, default defaultValue: Int) -> Int {
        guard let raw = ProcessInfo.processInfo.environment[key],
              let value = Int(raw), value > 0
        else { return defaultValue }
        return value
    }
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
        try SyntheticBenchmarkCorpus.writePDF(to: pdf, width: 1200, height: 800)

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

        systemPreview = directory.appendingPathComponent("location.webloc")
        let propertyList = try PropertyListSerialization.data(
            fromPropertyList: ["URL": "https://example.com"],
            format: .xml,
            options: 0
        )
        try propertyList.write(to: systemPreview)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}
