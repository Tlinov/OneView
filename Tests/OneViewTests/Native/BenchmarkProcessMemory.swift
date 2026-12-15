import Darwin
import Foundation
import Synchronization

enum BenchmarkProcessMemory {
    static var currentResidentBytes: UInt64 {
        var info = proc_taskinfo()
        let expectedSize = Int32(MemoryLayout<proc_taskinfo>.size)
        let actualSize = proc_pidinfo(
            getpid(),
            PROC_PIDTASKINFO,
            0,
            &info,
            expectedSize
        )
        return actualSize == expectedSize ? info.pti_resident_size : 0
    }

    static func measurePeak<Value>(
        samplingInterval: Duration = .milliseconds(1),
        operation: () async throws -> Value
    ) async throws -> (value: Value, memory: BenchmarkResidentMemory) {
        let sampler = BenchmarkResidentMemorySampler(baseline: currentResidentBytes)
        let samplingTask = Task.detached(priority: .userInitiated) {
            while sampler.sample() {
                try? await Task.sleep(for: samplingInterval)
            }
        }

        do {
            let value = try await operation()
            let memory = sampler.stop()
            samplingTask.cancel()
            _ = await samplingTask.value
            return (value, memory)
        } catch {
            _ = sampler.stop()
            samplingTask.cancel()
            _ = await samplingTask.value
            throw error
        }
    }
}

private final class BenchmarkResidentMemorySampler: Sendable {
    private struct Sample {
        var peak: UInt64
        var isSampling = true
    }

    private let baseline: UInt64
    private let state: Mutex<Sample>

    init(baseline: UInt64) {
        self.baseline = baseline
        state = Mutex(Sample(peak: baseline))
    }

    func sample() -> Bool {
        let residentBytes = BenchmarkProcessMemory.currentResidentBytes
        return state.withLock {
            guard $0.isSampling else { return false }
            $0.peak = max($0.peak, residentBytes)
            return true
        }
    }

    func stop() -> BenchmarkResidentMemory {
        let residentBytes = BenchmarkProcessMemory.currentResidentBytes
        return state.withLock {
            $0.isSampling = false
            return BenchmarkResidentMemory(
                baselineResidentBytes: baseline,
                observedPeakResidentBytes: max($0.peak, residentBytes)
            )
        }
    }
}
