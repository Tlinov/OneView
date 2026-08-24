import AppKit
import Foundation
@testable import OneView
import Testing
import WebKit

@Suite(
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["ONEVIEW_DIAGRAM_BENCHMARK"] == "1")
)
struct DiagramRendererBenchmarkTests {
    @MainActor
    @Test("Real WKWebView diagram renderer benchmark receipt")
    func recordsOfficialBaselineAndHybridDiagramPerformance() async throws {
        let environment = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let sampleCounts = DiagramBenchmarkSampleCounts(
            cold: Self.envInt("ONEVIEW_DIAGRAM_BENCHMARK_COLD_SAMPLES", default: 20),
            warm: Self.envInt("ONEVIEW_DIAGRAM_BENCHMARK_WARM_SAMPLES", default: 20),
            cacheHit: Self.envInt("ONEVIEW_DIAGRAM_BENCHMARK_CACHE_SAMPLES", default: 50)
        )

        let officialLane = DiagramBenchmarkLane(
            name: "official-flowchart-fallback",
            expectedEngine: "official",
            source: Self.officialFlowchart
        )
        let hybridLane = DiagramBenchmarkLane(
            name: "hybrid-beautiful-flowchart",
            expectedEngine: "beautiful",
            source: Self.hybridFlowchart
        )
        switch try Self.requestedLane(environment) {
        case .official:
            let official = try await measureLane(officialLane, sampleCounts: sampleCounts)
            let output = try Self.requiredURL("ONEVIEW_DIAGRAM_BENCHMARK_LANE_OUTPUT", environment: environment)
            try official.write(to: output)
            try Self.expectBenchmark(official, engine: "official")
            print("OneView diagram benchmark lane:")
            print(Self.summary(name: "official", benchmark: official))
        case .hybrid:
            let hybrid = try await measureLane(hybridLane, sampleCounts: sampleCounts)
            let officialInput = try Self.requiredURL(
                "ONEVIEW_DIAGRAM_BENCHMARK_OFFICIAL_INPUT",
                environment: environment
            )
            let official = try DiagramRendererLaneBenchmark.read(from: officialInput)
            let output = URL(fileURLWithPath: environment["ONEVIEW_DIAGRAM_BENCHMARK_OUTPUT"]
                ?? root.appendingPathComponent("Build/Benchmarks/diagram-renderer-latest.json").path)
            let corpusHash = BenchmarkCorpusIdentity.hash([
                Self.officialFlowchart(0),
                Self.hybridFlowchart(0),
            ])
            print("OneView diagram benchmark:")
            print(Self.summary(name: "official", benchmark: official))
            print(Self.summary(name: "hybrid", benchmark: hybrid))
            let receipt = try DiagramBenchmarkReceipt(
                identity: .current(corpusHash: corpusHash),
                environment: .current(sampleCounts: sampleCounts),
                budgets: ReleasePerformanceBudgets.shared.manifest.diagram,
                bundleSizes: bundleSizes(root: root),
                officialBaseline: official,
                hybrid: hybrid
            )
            try receipt.write(to: output)
            try Self.expectBenchmark(official, engine: "official")
            try Self.expectBenchmark(hybrid, engine: "beautiful")
            print("Receipt: \(output.path)")
        }
    }

    @MainActor
    private func measureLane(
        _ lane: DiagramBenchmarkLane,
        sampleCounts: DiagramBenchmarkSampleCounts
    ) async throws -> DiagramRendererLaneBenchmark {
        var measurement = DiagramBenchmarkMeasurement()

        do {
            let host = WebViewBenchmarkHost()
            defer { host.close() }
            _ = try await host.loadShellAndRender(lane.source(10000), revision: 1)
            for sample in 0 ..< sampleCounts.warm {
                let state = try await host.render(lane.source(20000 + sample), revision: 2 + sample)
                try Self.requireEngines(state.engines, expected: lane.expectedEngine, lane: lane.name)
                measurement.recordWarm(state, residentBytes: host.residentBytes)
            }

            let cacheSource = lane.source(30000)
            _ = try await host.render(cacheSource, revision: 100_000)
            for sample in 0 ..< sampleCounts.cacheHit {
                let state = try await host.render(cacheSource, revision: 100_001 + sample)
                try Self.requireEngines(state.engines, expected: lane.expectedEngine, lane: lane.name)
                measurement.recordCacheHit(state, residentBytes: host.residentBytes)
            }

            let finalState = try await host.inspect()
            measurement.recordFinal(finalState, residentBytes: host.residentBytes)
        }

        for sample in 0 ..< sampleCounts.cold {
            let host = WebViewBenchmarkHost()
            defer { host.close() }
            let elapsed = try await host.loadShellAndRender(lane.source(sample), revision: 1)
            let state = try await host.inspect()
            try Self.requireEngines(state.engines, expected: lane.expectedEngine, lane: lane.name)
            measurement.recordCold(elapsed, state: state, residentBytes: host.residentBytes)
        }

        return measurement.benchmark(for: lane)
    }

    private static func requestedLane(_ environment: [String: String]) throws -> DiagramBenchmarkRequestedLane {
        guard let value = environment["ONEVIEW_DIAGRAM_BENCHMARK_LANE"],
              let lane = DiagramBenchmarkRequestedLane(rawValue: value)
        else {
            throw DiagramBenchmarkError.invalidConfiguration("ONEVIEW_DIAGRAM_BENCHMARK_LANE")
        }
        return lane
    }

    private static func requiredURL(_ key: String, environment: [String: String]) throws -> URL {
        guard let value = environment[key], !value.isEmpty else {
            throw DiagramBenchmarkError.invalidConfiguration(key)
        }
        return URL(fileURLWithPath: value)
    }

    private static func expectBenchmark(
        _ benchmark: DiagramRendererLaneBenchmark,
        engine: String
    ) throws {
        guard benchmark.finalEngines.allSatisfy({ $0 == engine }),
              benchmark.resourceURLs.allSatisfy(isLocalResource)
        else {
            throw DiagramBenchmarkError.invalidReceipt(engine)
        }
    }

    private static func summary(
        name: String,
        benchmark: DiagramRendererLaneBenchmark
    ) -> String {
        "  \(name) cold p95: \(benchmark.coldP95Milliseconds) ms; " +
            "warm p95: \(benchmark.warmP95Milliseconds) ms; " +
            "cache p95: \(benchmark.cacheHitP95Milliseconds) ms"
    }

    private static func officialFlowchart(_ index: Int) -> String {
        """
        ```mermaid
        flowchart TD
          accTitle: Official baseline \(index)
          accDescr: Flowchart forced through the official renderer for benchmark parity.
          A[Official \(index)] --> B{Fallback}
          B -->|Yes| C[Rendered by Mermaid]
          B -->|No| D[Still local]
        ```
        """
    }

    private static func hybridFlowchart(_ index: Int) -> String {
        """
        ```mermaid
        flowchart TD
          A[Hybrid \(index)] --> B{Beautiful}
          B -->|Yes| C[Rendered by worker]
          B -->|No| D[Cached SVG]
        ```
        """
    }

    private static func requireEngines(
        _ engines: [String],
        expected: String,
        lane: String
    ) throws {
        guard !engines.isEmpty, engines.allSatisfy({ $0 == expected }) else {
            throw DiagramBenchmarkError.unexpectedEngine(
                lane: lane,
                expected: expected,
                actual: engines
            )
        }
    }

    private static func isLocalResource(_ value: String) -> Bool {
        !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://")
    }

    private static func envInt(_ key: String, default defaultValue: Int) -> Int {
        guard let raw = ProcessInfo.processInfo.environment[key],
              let value = Int(raw),
              value > 0
        else { return defaultValue }
        return value
    }

    private func bundleSizes(root: URL) throws -> DiagramBenchmarkBundleSizes {
        let rendererRoot = root.appendingPathComponent("Sources/OneView/Resources/DocumentRenderer")
        let shell = try TextDocumentHTML.shell()
        return try DiagramBenchmarkBundleSizes(
            officialMermaidBytes: fileSize(rendererRoot.appendingPathComponent("mermaid.min.js")),
            beautifulWorkerBytes: fileSize(rendererRoot.appendingPathComponent("beautiful-mermaid-worker.min.js")),
            controllerBytes: fileSize(rendererRoot.appendingPathComponent("mermaid-diagram-renderer.min.js")),
            textRuntimeEntryBytes: fileSize(rendererRoot.appendingPathComponent("text-document-runtime.min.js")),
            textRuntimeArtifactsBytes: FileManager.default.contentsOfDirectory(
                at: rendererRoot,
                includingPropertiesForKeys: nil
            )
            .filter { $0.lastPathComponent.hasPrefix("text-document-") && $0.pathExtension == "js" }
            .reduce(0) { try $0 + fileSize($1) },
            hybridShellBytes: Int64(shell.utf8.count)
        )
    }

    private func fileSize(_ url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return attributes[.size] as? Int64 ?? 0
    }
}

private struct DiagramBenchmarkLane {
    let name: String
    let expectedEngine: String
    let source: (Int) -> String
}

private enum DiagramBenchmarkRequestedLane: String {
    case official
    case hybrid
}

private struct DiagramBenchmarkMeasurement {
    private var coldSamples: [Double] = []
    private var warmSamples: [Double] = []
    private var cacheSamples: [Double] = []
    private var shellLoads = 0
    private var officialBundleLoads = 0
    private var cacheEntries = 0
    private var cacheHits = 0
    private var cacheMisses = 0
    private var resourceURLs: [String] = []
    private var finalEngines: [String] = []
    private var peakResidentBytes: UInt64 = 0

    mutating func recordCold(_ elapsed: Double, state: DiagramRenderState, residentBytes: UInt64) {
        coldSamples.append(elapsed)
        shellLoads += state.shellLoadCount
        officialBundleLoads += state.officialBundleLoads
        resourceURLs.append(contentsOf: state.resourceURLs)
        finalEngines = state.engines
        recordResidentBytes(residentBytes)
    }

    mutating func recordWarm(_ state: DiagramRenderState, residentBytes: UInt64) {
        warmSamples.append(state.elapsedMilliseconds)
        finalEngines = state.engines
        recordResidentBytes(residentBytes)
    }

    mutating func recordCacheHit(_ state: DiagramRenderState, residentBytes: UInt64) {
        cacheSamples.append(state.elapsedMilliseconds)
        finalEngines = state.engines
        recordResidentBytes(residentBytes)
    }

    mutating func recordFinal(_ state: DiagramRenderState, residentBytes: UInt64) {
        shellLoads += state.shellLoadCount
        officialBundleLoads += state.officialBundleLoads
        cacheEntries = state.cacheEntries
        cacheHits = state.cacheHits
        cacheMisses = state.cacheMisses
        resourceURLs.append(contentsOf: state.resourceURLs)
        recordResidentBytes(residentBytes)
    }

    func benchmark(for lane: DiagramBenchmarkLane) -> DiagramRendererLaneBenchmark {
        DiagramRendererLaneBenchmark(
            name: lane.name,
            expectedEngine: lane.expectedEngine,
            coldRenderMilliseconds: DiagramBenchmarkMath.roundedMilliseconds(coldSamples),
            warmRenderMilliseconds: DiagramBenchmarkMath.roundedMilliseconds(warmSamples),
            cacheHitMilliseconds: DiagramBenchmarkMath.roundedMilliseconds(cacheSamples),
            coldP95Milliseconds: DiagramBenchmarkMath.roundedMilliseconds(DiagramBenchmarkMath.p95(coldSamples)),
            warmP95Milliseconds: DiagramBenchmarkMath.roundedMilliseconds(DiagramBenchmarkMath.p95(warmSamples)),
            cacheHitP95Milliseconds: DiagramBenchmarkMath.roundedMilliseconds(DiagramBenchmarkMath.p95(cacheSamples)),
            peakResidentBytes: peakResidentBytes,
            shellLoads: shellLoads,
            officialBundleLoads: officialBundleLoads,
            finalCacheEntries: cacheEntries,
            finalCacheHits: cacheHits,
            finalCacheMisses: cacheMisses,
            resourceURLs: Array(Set(resourceURLs)).sorted(),
            finalEngines: finalEngines
        )
    }

    private mutating func recordResidentBytes(_ value: UInt64) {
        peakResidentBytes = max(peakResidentBytes, value)
    }
}
