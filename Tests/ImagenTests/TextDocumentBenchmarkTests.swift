import Darwin
import Foundation
@testable import Imagen
import Testing

@Suite(
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["IMAGEN_TEXT_BENCHMARK"] == "1")
)
struct TextDocumentBenchmarkTests {
    @MainActor
    @Test("Real WKWebView unified text editor benchmark receipt")
    func recordsUnifiedTextEditorPerformance() async throws {
        let environment = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let counts = Self.sampleCounts()
        let corpus = Self.corpus()
        var samples = TextBenchmarkSamples()
        try await measureCold(counts.coldRuntime, corpus: corpus, samples: &samples)
        try await measureWarm(counts.warmSwitch, corpus: corpus, samples: &samples)
        try await measureLanguageCold(counts.languageCold, corpus: corpus, samples: &samples)
        try await measureLanguageWarm(counts.languageWarm, corpus: corpus, samples: &samples)
        try await measureInput(counts.input, corpus: corpus, samples: &samples)
        try await measureViewport(counts.viewport, corpus: corpus, samples: &samples)
        let bundleAnalysis = try Self.bundleAnalysis(root: root)
        let receipt = Self.makeReceipt(
            environment: environment,
            counts: counts,
            samples: samples,
            bundleAnalysis: bundleAnalysis
        )
        let output = URL(fileURLWithPath: environment["IMAGEN_TEXT_BENCHMARK_OUTPUT"]
            ?? root.appendingPathComponent("Build/Benchmarks/text-document-latest.json").path)
        try receipt.write(to: output)
        print("Imagen text benchmark receipt: \(output.path)")
    }

    private static func sampleCounts() -> TextDocumentBenchmarkSampleCounts {
        TextDocumentBenchmarkSampleCounts(
            coldRuntime: envInt("IMAGEN_TEXT_BENCHMARK_COLD_SAMPLES", default: 10),
            warmSwitch: envInt("IMAGEN_TEXT_BENCHMARK_WARM_SAMPLES", default: 20),
            languageCold: envInt("IMAGEN_TEXT_BENCHMARK_LANGUAGE_COLD_SAMPLES", default: 10),
            languageWarm: envInt("IMAGEN_TEXT_BENCHMARK_LANGUAGE_WARM_SAMPLES", default: 20),
            input: envInt("IMAGEN_TEXT_BENCHMARK_INPUT_SAMPLES", default: 50),
            viewport: envInt("IMAGEN_TEXT_BENCHMARK_VIEWPORT_SAMPLES", default: 50)
        )
    }

    private static func corpus() -> TextBenchmarkCorpus {
        TextBenchmarkCorpus(
            markdown100KB: documentSource(minimumUTF8Bytes: 100 * 1024, markdown: true),
            plain100KB: documentSource(minimumUTF8Bytes: 100 * 1024, markdown: false),
            plain1MB: documentSource(minimumUTF8Bytes: 1024 * 1024, markdown: false),
            json: jsonSource(itemCount: 4000)
        )
    }

    @MainActor
    private func measureCold(
        _ count: Int,
        corpus: TextBenchmarkCorpus,
        samples: inout TextBenchmarkSamples
    ) async throws {
        for sample in 0 ..< count {
            let host = WebViewBenchmarkHost()
            try await samples.cold.append(host.loadShellAndUpdate(
                corpus.markdown100KB + "\n<!-- cold \(sample) -->",
                profile: .markdown,
                revision: 1
            ))
            record(host, peak: &samples.peakResidentBytes)
            host.close()
        }
    }

    @MainActor
    private func measureWarm(
        _ count: Int,
        corpus: TextBenchmarkCorpus,
        samples: inout TextBenchmarkSamples
    ) async throws {
        let host = WebViewBenchmarkHost()
        defer { host.close() }
        _ = try await host.loadShellAndUpdate(corpus.markdown100KB, profile: .markdown, revision: 1)
        for sample in 0 ..< count {
            let profile: TextDocumentPresentationProfile = sample.isMultiple(of: 2)
                ? .source(.plain)
                : .markdown
            let source = profile == .markdown
                ? corpus.markdown100KB + "\n<!-- warm \(sample) -->"
                : corpus.plain100KB + "\nwarm \(sample)"
            let state = try await host.update(source, profile: profile, revision: sample + 2)
            samples.warm.append(state.elapsedMilliseconds)
        }
        record(host, peak: &samples.peakResidentBytes)
    }

    @MainActor
    private func measureLanguageCold(
        _ count: Int,
        corpus: TextBenchmarkCorpus,
        samples: inout TextBenchmarkSamples
    ) async throws {
        for sample in 0 ..< count {
            let host = WebViewBenchmarkHost()
            _ = try await host.loadShellAndUpdate(corpus.plain100KB, profile: .source(.plain), revision: 1)
            let state = try await host.update(
                corpus.json + "\n",
                profile: .source(.json),
                revision: sample + 2
            )
            #expect(state.loadedLanguages == ["json"])
            samples.languageCold.append(state.elapsedMilliseconds)
            record(host, peak: &samples.peakResidentBytes)
            host.close()
        }
    }

    @MainActor
    private func measureLanguageWarm(
        _ count: Int,
        corpus: TextBenchmarkCorpus,
        samples: inout TextBenchmarkSamples
    ) async throws {
        let host = WebViewBenchmarkHost()
        defer { host.close() }
        _ = try await host.loadShellAndUpdate(corpus.plain100KB, profile: .source(.plain), revision: 1)
        _ = try await host.update(corpus.json, profile: .source(.json), revision: 2)
        for sample in 0 ..< count {
            let state = try await host.update(
                corpus.json + "\n \(sample)",
                profile: .source(.json),
                revision: sample + 3
            )
            #expect(state.loadedLanguages == ["json"])
            samples.languageWarm.append(state.elapsedMilliseconds)
        }
        record(host, peak: &samples.peakResidentBytes)
    }

    @MainActor
    private func measureInput(
        _ count: Int,
        corpus: TextBenchmarkCorpus,
        samples: inout TextBenchmarkSamples
    ) async throws {
        let host = WebViewBenchmarkHost()
        defer { host.close() }
        _ = try await host.loadShellAndUpdate(corpus.plain100KB, profile: .source(.plain), revision: 1)
        try await host.setEditingEnabled(true)
        for _ in 0 ..< count {
            try await samples.input100KB.append(host.insertText("x"))
        }
        _ = try await host.update(corpus.plain1MB, profile: .source(.plain), revision: 10000)
        for _ in 0 ..< count {
            try await samples.input1MB.append(host.insertText("x"))
        }
        record(host, peak: &samples.peakResidentBytes)
    }

    @MainActor
    private func measureViewport(
        _ count: Int,
        corpus: TextBenchmarkCorpus,
        samples: inout TextBenchmarkSamples
    ) async throws {
        let host = WebViewBenchmarkHost()
        defer { host.close() }
        _ = try await host.loadShellAndUpdate(corpus.markdown100KB, profile: .markdown, revision: 1)
        try await host.prepareViewportBenchmark()
        for sample in 0 ..< count {
            let factor: CGFloat = sample.isMultiple(of: 2) ? 1.01 : 1 / 1.01
            try await samples.viewport.append(host.zoomDocument(by: factor))
        }
        record(host, peak: &samples.peakResidentBytes)
    }
}

private extension TextDocumentBenchmarkTests {
    private static func makeReceipt(
        environment: [String: String],
        counts: TextDocumentBenchmarkSampleCounts,
        samples: TextBenchmarkSamples,
        bundleAnalysis: BundleAnalysis
    ) -> TextDocumentBenchmarkReceipt {
        let input100Metric = TextDocumentBenchmarkMetric(samples.input100KB)
        let input1MBMetric = TextDocumentBenchmarkMetric(samples.input1MB)
        let viewportMetric = TextDocumentBenchmarkMetric(samples.viewport)
        let baselineRSS = environment["IMAGEN_TEXT_BENCHMARK_BASELINE_RSS_BYTES"].flatMap(UInt64.init)
        let rssRatio = baselineRSS.map {
            Double(samples.peakResidentBytes) / Double(max($0, 1))
        } ?? 0
        let budgets = TextDocumentBenchmarkBudgets(
            input100KBP95Milliseconds: 16,
            input1MBP95Milliseconds: 33,
            mainRuntimeBytes: 650 * 1024,
            oneLanguageBytes: 350 * 1024,
            rssRegressionRatio: 1.15,
            warmViewportP95Milliseconds: 16
        )
        #expect(input100Metric.p95Milliseconds <= budgets.input100KBP95Milliseconds)
        #expect(input1MBMetric.p95Milliseconds <= budgets.input1MBP95Milliseconds)
        #expect(viewportMetric.p95Milliseconds <= budgets.warmViewportP95Milliseconds)
        #expect(bundleAnalysis.sizes.baseLoadedBytes <= budgets.mainRuntimeBytes)
        #expect(bundleAnalysis.sizes.jsonIncrementalLoadedBytes <= budgets.oneLanguageBytes)
        if baselineRSS != nil { #expect(rssRatio <= budgets.rssRegressionRatio) }
        return TextDocumentBenchmarkReceipt(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            commit: environment["IMAGEN_TEXT_BENCHMARK_COMMIT"] ?? "unknown",
            operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
            hardwareModel: hardwareModel(),
            sampleCounts: counts,
            coldRuntime: TextDocumentBenchmarkMetric(samples.cold),
            warmSwitch: TextDocumentBenchmarkMetric(samples.warm),
            languageCold: TextDocumentBenchmarkMetric(samples.languageCold),
            languageWarm: TextDocumentBenchmarkMetric(samples.languageWarm),
            input100KB: input100Metric,
            input1MB: input1MBMetric,
            warmViewport: viewportMetric,
            peakResidentBytes: samples.peakResidentBytes,
            baselinePeakResidentBytes: baselineRSS,
            bundleSizes: bundleAnalysis.sizes,
            loadedResources: bundleAnalysis.loadedResources,
            budgets: budgets
        )
    }

    @MainActor
    private func record(_ host: WebViewBenchmarkHost, peak: inout UInt64) {
        peak = max(peak, host.residentBytes)
    }

    private static func bundleAnalysis(root: URL) throws -> BundleAnalysis {
        let rendererRoot = root.appendingPathComponent("Sources/Imagen/Resources/DocumentRenderer")
        let metadataURL = rendererRoot.appendingPathComponent("document-renderer.metadata.json")
        let metadata = try JSONDecoder().decode(
            RendererMetadata.self,
            from: Data(contentsOf: metadataURL)
        )
        var artifacts: [String: RuntimeArtifact] = [:]
        for artifact in metadata.runtime.artifacts {
            guard artifacts.updateValue(artifact, forKey: artifact.artifact) == nil else {
                throw BundleMetadataError.duplicateArtifact(artifact.artifact)
            }
        }
        guard let runtimeEntry = artifacts[metadata.runtime.entry] else {
            throw BundleMetadataError.missingArtifact(metadata.runtime.entry)
        }
        guard let jsonEntry = metadata.runtime.artifacts.first(where: {
            $0.entryPoint?.contains("@codemirror/lang-json") == true
        }) else {
            throw BundleMetadataError.missingJSONEntry
        }
        let baseGraph = try transitiveImports(from: runtimeEntry.artifact, artifacts: artifacts)
        let jsonGraph = try transitiveImports(from: jsonEntry.artifact, artifacts: artifacts)
        let jsonIncrementalGraph = jsonGraph.subtracting(baseGraph)
        let loadedGraph = baseGraph.union(jsonGraph)
        let sizes = try TextDocumentBenchmarkBundleSizes(
            runtimeEntryBytes: runtimeEntry.bytes,
            runtimeArtifactsBytes: metadata.runtime.artifacts.reduce(0) { $0 + $1.bytes },
            baseLoadedBytes: bytes(in: baseGraph, artifacts: artifacts),
            jsonIncrementalLoadedBytes: bytes(in: jsonIncrementalGraph, artifacts: artifacts)
        )
        return BundleAnalysis(sizes: sizes, loadedResources: loadedGraph.sorted())
    }

    private static func transitiveImports(
        from entry: String,
        artifacts: [String: RuntimeArtifact]
    ) throws -> Set<String> {
        var pending = [entry]
        var visited = Set<String>()
        while let name = pending.popLast() {
            guard visited.insert(name).inserted else { continue }
            guard let artifact = artifacts[name] else {
                throw BundleMetadataError.missingArtifact(name)
            }
            pending.append(contentsOf: artifact.imports)
        }
        return visited
    }

    private static func bytes(
        in graph: Set<String>,
        artifacts: [String: RuntimeArtifact]
    ) throws -> Int64 {
        try graph.reduce(0) { total, name in
            guard let artifact = artifacts[name] else {
                throw BundleMetadataError.missingArtifact(name)
            }
            return total + artifact.bytes
        }
    }

    private static func documentSource(minimumUTF8Bytes: Int, markdown: Bool) -> String {
        let line = markdown
            ? "## Раздел\nАбзац **Imagen** с кириллицей и 世界.\n\n"
            : "Строка Imagen с кириллицей и 世界.\n"
        let count = max(1, minimumUTF8Bytes / line.utf8.count + 1)
        return String(repeating: line, count: count)
    }

    private static func jsonSource(itemCount: Int) -> String {
        let values = (0 ..< itemCount).map(String.init).joined(separator: ",")
        return "{\"name\":\"Imagen\",\"items\":[\(values)]}"
    }

    private static func envInt(_ key: String, default defaultValue: Int) -> Int {
        guard let raw = ProcessInfo.processInfo.environment[key],
              let value = Int(raw), value > 0
        else { return defaultValue }
        return value
    }

    private static func hardwareModel() -> String {
        var length = 0
        guard sysctlbyname("hw.model", nil, &length, nil, 0) == 0 else { return "unknown" }
        var bytes = [CChar](repeating: 0, count: length)
        guard sysctlbyname("hw.model", &bytes, &length, nil, 0) == 0 else { return "unknown" }
        return String(
            bytes: bytes.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
            encoding: .utf8
        ) ?? "unknown"
    }

    private struct RendererMetadata: Decodable {
        let runtime: RuntimeMetadata
    }

    private struct RuntimeMetadata: Decodable {
        let entry: String
        let artifacts: [RuntimeArtifact]
    }

    private struct RuntimeArtifact: Decodable {
        let artifact: String
        let bytes: Int64
        let entryPoint: String?
        let imports: [String]
    }

    private struct BundleAnalysis {
        let sizes: TextDocumentBenchmarkBundleSizes
        let loadedResources: [String]
    }

    private enum BundleMetadataError: Error {
        case duplicateArtifact(String)
        case missingArtifact(String)
        case missingJSONEntry
    }
}

private struct TextBenchmarkCorpus {
    let markdown100KB: String
    let plain100KB: String
    let plain1MB: String
    let json: String
}

private struct TextBenchmarkSamples {
    var cold: [Double] = []
    var warm: [Double] = []
    var languageCold: [Double] = []
    var languageWarm: [Double] = []
    var input100KB: [Double] = []
    var input1MB: [Double] = []
    var viewport: [Double] = []
    var peakResidentBytes: UInt64 = 0
}
