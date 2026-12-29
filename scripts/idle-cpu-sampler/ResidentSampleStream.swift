import Foundation

final class ResidentSampleBuffer: @unchecked Sendable {
    private struct State {
        var samples: [PresentationResidentSample] = []
        var isFinished = false
        var failure: PresentationProcessSamplerError?
    }

    private let lock = NSLock()
    private let available = DispatchSemaphore(value: 0)
    private var state = State()

    func append(_ sample: PresentationResidentSample) {
        lock.withLock { state.samples.append(sample) }
        available.signal()
    }

    func finish() {
        lock.withLock { state.isFinished = true }
        available.signal()
    }

    func recordWriteFailure() {
        lock.withLock { state.failure = .invalidArguments }
        available.signal()
    }

    func checkWriteFailure() throws {
        if let failure = lock.withLock({ state.failure }) {
            throw failure
        }
    }

    func nextBatch() -> [PresentationResidentSample]? {
        while true {
            available.wait()
            let result = lock.withLock { () -> [PresentationResidentSample]? in
                if !state.samples.isEmpty {
                    let samples = state.samples
                    state.samples.removeAll(keepingCapacity: true)
                    return samples
                }
                return state.isFinished || state.failure != nil ? nil : []
            }
            guard let result else { return nil }
            if !result.isEmpty { return result }
        }
    }
}

final class ResidentSampleWriter {
    private let encoder: JSONEncoder
    private let handle: FileHandle

    init(outputPath: String) throws {
        encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let handle = FileHandle(forWritingAtPath: outputPath) ?? {
            FileManager.default.createFile(atPath: outputPath, contents: nil)
            return FileHandle(forWritingAtPath: outputPath)
        }()
        guard let handle else { throw PresentationProcessSamplerError.invalidArguments }
        self.handle = handle
        try handle.seekToEnd()
    }

    func append(_ sample: PresentationResidentSample) throws {
        try append([sample])
    }

    func append(_ samples: [PresentationResidentSample]) throws {
        var payload = Data()
        for sample in samples {
            try payload.append(encoder.encode(sample))
            payload.append(0x0A)
        }
        try handle.write(contentsOf: payload)
    }

    func close() throws {
        try handle.close()
    }
}

func startResidentSampleWriter(
    buffer: ResidentSampleBuffer,
    outputPath: String,
    boundaryMarksPath: String,
    boundaryOutputPath: String,
    expectedCount: Int
) -> DispatchGroup {
    let group = DispatchGroup()
    group.enter()
    DispatchQueue(
        label: "oneview.presentation-resident-writer",
        qos: .utility
    ).async {
        defer { group.leave() }
        do {
            let writer = try ResidentSampleWriter(outputPath: outputPath)
            defer { try? writer.close() }
            // The writer already owns these samples. Keep one ordered list
            // until the final acknowledgement instead of decoding JSONL at
            // every mount or doing any file I/O on the sampling thread.
            var collected: [PresentationResidentSample] = []
            while let samples = buffer.nextBatch() {
                try writer.append(samples)
                collected.append(contentsOf: samples)
            }
            let marks = try String(contentsOfFile: boundaryMarksPath, encoding: .utf8)
            let boundaries = try residentBoundaries(in: collected, marks: marks, expectedCount: expectedCount)
            let output = try ResidentSampleWriter(outputPath: boundaryOutputPath)
            try output.append(boundaries)
            try output.close()
        } catch {
            buffer.recordWriteFailure()
        }
    }
    return group
}

func residentBoundaries(
    in samples: [PresentationResidentSample],
    marks: String,
    expectedCount: Int
) throws -> [PresentationResidentSample] {
    guard marks.hasSuffix("\n") else { throw PresentationProcessSamplerError.invalidArguments }
    let lines = marks.dropLast().split(separator: "\n", omittingEmptySubsequences: false)
    guard lines.count == expectedCount else { throw PresentationProcessSamplerError.invalidArguments }
    var cursor = 0
    var previous: UInt64 = 0
    return try lines.map { line in
        guard let timestamp = UInt64(line), timestamp > previous else {
            throw PresentationProcessSamplerError.invalidArguments
        }
        while cursor < samples.count, samples[cursor].uptimeNanoseconds < timestamp {
            cursor += 1
        }
        guard cursor < samples.count,
              samples[cursor].uptimeNanoseconds - timestamp <= 2_000_000_000
        else { throw PresentationProcessSamplerError.invalidArguments }
        previous = samples[cursor].uptimeNanoseconds
        return samples[cursor]
    }
}
