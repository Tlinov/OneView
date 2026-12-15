import Foundation
@testable import OneView
import Testing

@Suite(
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_TEXT_BENCHMARK"] == "1")
)
struct TextDocumentBenchmarkTests {
    @MainActor
    @Test("Real WKWebView unified text editor benchmark receipt")
    func recordsUnifiedTextEditorPerformance() async throws {
        let environment = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let counts = Self.sampleCounts()
        let corpus = Self.corpus()
        let baselineResidentBytes = try await Self.measureBaselineResidentBytes()
        var samples = try await TextBenchmarkSamples(swiftEdits: TextEditMeasurements.measure(corpus.plain8MiB))
        try await measureViewport(counts.viewport, corpus: corpus, samples: &samples)
        try await measureInput(counts.input, corpus: corpus, samples: &samples)
        try await measureWarm(counts.warmSwitch, corpus: corpus, samples: &samples)
        try await measureLanguageWarm(counts.languageWarm, corpus: corpus, samples: &samples)
        try await measureLanguageCold(counts.languageCold, corpus: corpus, samples: &samples)
        try await measureCold(counts.coldRuntime, corpus: corpus, samples: &samples)
        let bundleAnalysis = try Self.bundleAnalysis(root: root)
        let receipt = try Self.makeReceipt(
            counts: counts,
            corpus: corpus,
            samples: samples,
            bundleAnalysis: bundleAnalysis,
            baselineResidentBytes: baselineResidentBytes
        )
        Self.report(receipt)
        let output = URL(fileURLWithPath: environment["ONEVIEW_TEXT_BENCHMARK_OUTPUT"]
            ?? root.appendingPathComponent("Build/Benchmarks/text-document-latest.json").path)
        try receipt.write(to: output)
        print("OneView text benchmark receipt: \(output.path)")
    }

    private static func report(_ receipt: TextDocumentBenchmarkReceipt) {
        print("OneView text benchmark:")
        for (name, metric) in [
            ("cold", receipt.coldRuntime),
            ("warm", receipt.warmSwitch),
            ("language-cold", receipt.languageCold),
            ("language-warm", receipt.languageWarm),
            ("input-100KB", receipt.input100KB),
            ("input-1MB", receipt.input1MB),
            ("edit-8MiB-first", receipt.swiftEdits8MiB.first),
            ("edit-8MiB-start", receipt.swiftEdits8MiB.start),
            ("edit-8MiB-middle", receipt.swiftEdits8MiB.middle),
            ("edit-8MiB-end", receipt.swiftEdits8MiB.end),
            ("viewport", receipt.warmViewport),
        ] {
            print("  \(name) p95: \(metric.p95Milliseconds) ms")
        }
    }

    private static func sampleCounts() -> TextDocumentBenchmarkSampleCounts {
        TextDocumentBenchmarkSampleCounts(
            coldRuntime: envInt("ONEVIEW_TEXT_BENCHMARK_COLD_SAMPLES", default: 10),
            warmSwitch: envInt("ONEVIEW_TEXT_BENCHMARK_WARM_SAMPLES", default: 20),
            languageCold: envInt("ONEVIEW_TEXT_BENCHMARK_LANGUAGE_COLD_SAMPLES", default: 10),
            languageWarm: envInt("ONEVIEW_TEXT_BENCHMARK_LANGUAGE_WARM_SAMPLES", default: 20),
            input: envInt("ONEVIEW_TEXT_BENCHMARK_INPUT_SAMPLES", default: 50),
            viewport: envInt("ONEVIEW_TEXT_BENCHMARK_VIEWPORT_SAMPLES", default: 50)
        )
    }

    private static func corpus() -> TextBenchmarkCorpus {
        TextBenchmarkCorpus(
            markdown100KB: documentSource(minimumUTF8Bytes: 100 * 1024, markdown: true),
            plain100KB: documentSource(minimumUTF8Bytes: 100 * 1024, markdown: false),
            plain1MB: documentSource(minimumUTF8Bytes: 1024 * 1024, markdown: false),
            plain8MiB: documentSource(minimumUTF8Bytes: 8 * 1024 * 1024, markdown: false),
            json: jsonSource(itemCount: 4000)
        )
    }

    @MainActor
    private static func measureBaselineResidentBytes() async throws -> UInt64 {
        let host = WebViewBenchmarkHost()
        defer { host.close() }
        try await host.loadShell()
        return host.residentBytes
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
        let host = TextInputBenchmark()
        defer { host.close() }
        samples.input100KB = try await host.type(count, into: corpus.plain100KB)
        samples.input1MB = try await host.type(count, into: corpus.plain1MB)
        samples.peakResidentBytes = max(samples.peakResidentBytes, host.residentBytes)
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
        counts: TextDocumentBenchmarkSampleCounts,
        corpus: TextBenchmarkCorpus,
        samples: TextBenchmarkSamples,
        bundleAnalysis: BundleAnalysis,
        baselineResidentBytes: UInt64
    ) throws -> TextDocumentBenchmarkReceipt {
        let input100Metric = TextDocumentBenchmarkMetric(samples.input100KB)
        let input1MBMetric = TextDocumentBenchmarkMetric(samples.input1MB)
        let viewportMetric = TextDocumentBenchmarkMetric(samples.viewport)
        return try TextDocumentBenchmarkReceipt(
            identity: .current(corpusHash: BenchmarkCorpusIdentity.hash([
                corpus.markdown100KB,
                corpus.plain100KB,
                corpus.plain1MB,
                corpus.plain8MiB,
                corpus.json,
            ])),
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
            hardwareModel: BenchmarkEnvironmentProbe.hardwareModel,
            sampleCounts: counts,
            coldRuntime: TextDocumentBenchmarkMetric(samples.cold),
            warmSwitch: TextDocumentBenchmarkMetric(samples.warm),
            languageCold: TextDocumentBenchmarkMetric(samples.languageCold),
            languageWarm: TextDocumentBenchmarkMetric(samples.languageWarm),
            input100KB: input100Metric,
            input1MB: input1MBMetric,
            swiftEdits8MiB: samples.swiftEdits,
            warmViewport: viewportMetric,
            peakResidentBytes: samples.peakResidentBytes,
            baselineResidentBytes: baselineResidentBytes,
            bundleSizes: bundleAnalysis.sizes,
            loadedResources: bundleAnalysis.loadedResources,
            releaseBudgets: ReleasePerformanceBudgets.shared.manifest.text
        )
    }

    @MainActor
    private func record(_ host: WebViewBenchmarkHost, peak: inout UInt64) {
        peak = max(peak, host.residentBytes)
    }

    private static func bundleAnalysis(root: URL) throws -> BundleAnalysis {
        let rendererRoot = root.appendingPathComponent("Sources/OneView/Resources/DocumentRenderer")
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
            ? "## Раздел\nАбзац **OneView** с кириллицей и 世界.\n\n"
            : "Строка OneView с кириллицей и 世界.\n"
        let count = max(1, minimumUTF8Bytes / line.utf8.count + 1)
        return String(repeating: line, count: count)
    }

    private static func jsonSource(itemCount: Int) -> String {
        let values = (0 ..< itemCount).map(String.init).joined(separator: ",")
        return "{\"name\":\"OneView\",\"items\":[\(values)]}"
    }

    private static func envInt(_ key: String, default defaultValue: Int) -> Int {
        guard let raw = ProcessInfo.processInfo.environment[key],
              let value = Int(raw), value > 0
        else { return defaultValue }
        return value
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
    let plain8MiB: String
    let json: String
}

private struct TextBenchmarkSamples {
    let swiftEdits: TextEditMeasurements
    var cold: [Double] = []
    var warm: [Double] = []
    var languageCold: [Double] = []
    var languageWarm: [Double] = []
    var input100KB: [Double] = []
    var input1MB: [Double] = []
    var viewport: [Double] = []
    var peakResidentBytes: UInt64 = 0
}
