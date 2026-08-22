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
}
