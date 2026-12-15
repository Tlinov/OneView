import Foundation
@testable import OneView
import Testing

struct BenchmarkReceiptTests {
    @Test func residentMemoryReceiptReportsBaselinePeakAndIncrease() throws {
        let memory = BenchmarkResidentMemory(
            baselineResidentBytes: 100,
            observedPeakResidentBytes: 175
        )

        #expect(memory.baselineResidentBytes == 100)
        #expect(memory.peakResidentBytes == 175)
        #expect(memory.peakIncreaseBytes == 75)

        let data = try JSONEncoder().encode(memory)
        let payload = try #require(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        #expect((payload["baselineResidentBytes"] as? NSNumber)?.uint64Value == 100)
        #expect((payload["peakResidentBytes"] as? NSNumber)?.uint64Value == 175)
        #expect((payload["peakIncreaseBytes"] as? NSNumber)?.uint64Value == 75)
    }

    @Test func scopedSamplerUsesCurrentRSSAndPreservesItsInvariant() async throws {
        let measured = try await BenchmarkProcessMemory.measurePeak {
            var bytes = Data(repeating: 0, count: 4 * 1024 * 1024)
            bytes.withUnsafeMutableBytes { buffer in
                _ = buffer.initializeMemory(as: UInt8.self, repeating: 1)
            }
            try await Task.sleep(for: .milliseconds(5))
            return bytes.count
        }

        #expect(measured.value == 4 * 1024 * 1024)
        #expect(measured.memory.baselineResidentBytes > 0)
        #expect(measured.memory.peakResidentBytes >= measured.memory.baselineResidentBytes)
        #expect(
            measured.memory.peakIncreaseBytes
                == measured.memory.peakResidentBytes - measured.memory.baselineResidentBytes
        )
    }

    @Test func rasterReceiptEnforcesEveryApprovedTierAndFolderGate() throws {
        let passing = try receipt()
        try passing.validate()

        let slowViewport = try receipt(viewportCold: 1201)
        #expect(throws: BenchmarkValidationError.cold(
            tier: .viewport,
            milliseconds: 1201
        )) {
            try slowViewport.validate()
        }

        let slowDetail = try receipt(detailCold: 1501)
        #expect(throws: BenchmarkValidationError.cold(
            tier: .detail,
            milliseconds: 1501
        )) {
            try slowDetail.validate()
        }

        let oversizedDetail = try receipt(detailPeak: 769 * 1024 * 1024)
        #expect(throws: BenchmarkValidationError.residentIncrease(
            tier: .detail,
            bytes: 769 * 1024 * 1024 - 100
        )) {
            try oversizedDetail.validate()
        }

        let slowCache = try receipt(cache: 1.01)
        #expect(throws: BenchmarkValidationError.cache(milliseconds: 1.01)) {
            try slowCache.validate()
        }

        let slowFolder = try receipt(folder: 251)
        #expect(throws: BenchmarkValidationError.folder(milliseconds: 251)) {
            try slowFolder.validate()
        }
    }

    @Test func rasterReceiptBindsRequestedEffectiveAndActualTiers() throws {
        let reducedDetail = try receipt(detailEffective: 50)
        #expect(throws: BenchmarkValidationError.effectiveDimension(
            tier: .detail,
            expected: 100,
            actual: 50
        )) {
            try reducedDetail.validate()
        }

        let workingSetCappedDetail = try receipt(
            detailSource: 10000,
            detailRaster: 3461,
            detailEffective: 3461
        )
        try workingSetCappedDetail.validate()

        let oversizedRaster = try receipt(
            detailSource: 100,
            detailRaster: 101,
            detailEffective: 101
        )
        #expect(throws: BenchmarkValidationError.rasterDimension(
            tier: .detail,
            maximum: 100,
            actual: 101
        )) {
            try oversizedRaster.validate()
        }
    }

    @Test func rasterReceiptRejectsEmptyOrTamperedEvidence() throws {
        let passing = try receipt()
        let missingDetail = BenchmarkReceipt(
            identity: passing.identity,
            environment: passing.environment,
            rasterBudget: passing.rasterBudget,
            folderBudget: passing.folderBudget,
            corpus: passing.corpus,
            decodes: passing.decodes.filter { $0.tier == .viewport },
            folder: passing.folder
        )

        #expect(throws: BenchmarkValidationError.missingTier(.detail)) {
            try missingDetail.validate()
        }

        let emptySamples = DecodeBenchmarkMeasurement(
            file: "fixture.png",
            tier: .viewport,
            frameIndex: 0,
            frameCount: 1,
            requestedMaxPixelSize: passing.rasterBudget.viewportPixelDimension,
            effectiveMaxPixelSize: 100,
            sourceWidth: 100,
            sourceHeight: 100,
            rasterWidth: 100,
            rasterHeight: 100,
            rasterBytes: 40000,
            pipelineCold: BenchmarkMillisecondsMetric([]),
            cacheHit: BenchmarkMillisecondsMetric([0.5]),
            coldResidentMemory: .init(
                baselineResidentBytes: 100,
                observedPeakResidentBytes: 200
            )
        )
        let invalidMetric = BenchmarkReceipt(
            identity: passing.identity,
            environment: passing.environment,
            rasterBudget: passing.rasterBudget,
            folderBudget: passing.folderBudget,
            corpus: passing.corpus,
            decodes: [emptySamples] + passing.decodes.filter { $0.tier == .detail },
            folder: passing.folder
        )
        #expect(throws: BenchmarkValidationError.invalidMetric) {
            try invalidMetric.validate()
        }

        let sparse = try receipt(coldSamples: 19)
        #expect(throws: BenchmarkValidationError.insufficientColdSamples(
            tier: .viewport,
            actual: 19
        )) {
            try sparse.validate()
        }
    }

    @Test func timingLimitsUseRawSamplesAndRejectPartialSeries() throws {
        let overBudget = try receipt(cache: 1.001)
        #expect(throws: BenchmarkValidationError.cache(milliseconds: 1.001)) {
            try overBudget.validate()
        }
        let partial = BenchmarkMillisecondsMetric(Array(repeating: 0.1, count: 19))
        #expect(throws: BenchmarkValidationError.invalidMetric) {
            try partial.validate()
        }
        let full = try receipt()
        let short = try receipt(coldSamples: 19)
        let mixed = BenchmarkReceipt(
            identity: full.identity, environment: full.environment,
            rasterBudget: full.rasterBudget, folderBudget: full.folderBudget, corpus: full.corpus,
            decodes: full.decodes + short.decodes, folder: full.folder
        )
        #expect(throws: BenchmarkValidationError.insufficientColdSamples(tier: .viewport, actual: 19)) {
            try mixed.validate()
        }
    }

    @Test func rasterReceiptRecalculatesResidentIncrease() throws {
        let passing = try receipt()
        let encoded = try JSONEncoder().encode(passing)
        var payload = try #require(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        var decodes = try #require(payload["decodes"] as? [[String: Any]])
        var memory = try #require(decodes[0]["coldResidentMemory"] as? [String: Any])
        memory["peakIncreaseBytes"] = 1
        decodes[0]["coldResidentMemory"] = memory
        payload["decodes"] = decodes
        let tampered = try JSONDecoder().decode(
            BenchmarkReceipt.self,
            from: JSONSerialization.data(withJSONObject: payload)
        )

        #expect(throws: BenchmarkValidationError.invalidResidentMemory) {
            try tampered.validate()
        }
    }

    private func receipt(
        viewportCold: Double = 1199,
        detailCold: Double = 1499,
        detailPeak: UInt64 = 700 * 1024 * 1024,
        cache: Double = 0.9,
        folder: Double = 249,
        coldSamples: Int = 20,
        detailSource: Int = 100,
        detailRaster: Int = 100,
        detailEffective: Int = 100
    ) throws -> BenchmarkReceipt {
        let approved = ReleasePerformanceBudgets.shared.manifest
        return try BenchmarkReceipt(
            identity: .current(corpusHash: BenchmarkCorpusIdentity.hash(["raster"])),
            environment: .init(
                generatedAt: "fixture",
                hardwareModel: "fixture",
                operatingSystem: "macOS",
                processorCount: 1,
                physicalMemoryBytes: 1024
            ),
            rasterBudget: approved.raster,
            folderBudget: approved.folder,
            corpus: [
                .init(
                    name: "fixture.png",
                    origin: "fixture",
                    bytes: 1,
                    sha256: String(repeating: "a", count: 64)
                ),
            ],
            decodes: [
                measurement(
                    tier: .viewport,
                    dimension: approved.raster.viewportPixelDimension,
                    values: MeasurementValues(
                        cold: viewportCold,
                        cache: cache,
                        peak: 500 * 1024 * 1024,
                        coldSamples: coldSamples
                    )
                ),
                measurement(
                    tier: .detail,
                    dimension: approved.raster.detailPixelDimension,
                    sourceDimension: detailSource,
                    rasterDimension: detailRaster,
                    effectiveDimension: detailEffective,
                    values: MeasurementValues(
                        cold: detailCold,
                        cache: cache,
                        peak: detailPeak,
                        coldSamples: coldSamples
                    )
                ),
            ],
            folder: .init(
                expectedFiles: approved.folder.fileCount,
                discoveredFiles: approved.folder.fileCount,
                discovery: .init(Array(repeating: folder, count: 20))
            )
        )
    }

    private func measurement(
        tier: RasterBenchmarkTier,
        dimension: Int,
        sourceDimension: Int = 100,
        rasterDimension: Int = 100,
        effectiveDimension: Int = 100,
        values: MeasurementValues
    ) -> DecodeBenchmarkMeasurement {
        DecodeBenchmarkMeasurement(
            file: "fixture.png",
            tier: tier,
            frameIndex: 0,
            frameCount: 1,
            requestedMaxPixelSize: dimension,
            effectiveMaxPixelSize: effectiveDimension,
            sourceWidth: sourceDimension,
            sourceHeight: sourceDimension,
            rasterWidth: rasterDimension,
            rasterHeight: rasterDimension,
            rasterBytes: 40000,
            pipelineCold: .init(Array(
                repeating: values.cold,
                count: values.coldSamples
            )),
            cacheHit: .init(Array(repeating: values.cache, count: 25)),
            coldResidentMemory: .init(
                baselineResidentBytes: 100,
                observedPeakResidentBytes: values.peak
            )
        )
    }
}

private struct MeasurementValues {
    let cold: Double
    let cache: Double
    let peak: UInt64
    let coldSamples: Int
}
