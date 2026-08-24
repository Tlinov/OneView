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
    outputPath: String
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
            while let samples = buffer.nextBatch() {
                try writer.append(samples)
            }
        } catch {
            buffer.recordWriteFailure()
        }
    }
    return group
}

func appendSample(_ sample: PresentationResidentSample, to outputPath: String) throws {
    let writer = try ResidentSampleWriter(outputPath: outputPath)
    defer { try? writer.close() }
    try writer.append(sample)
}

func residentSamples(at path: String) throws -> [PresentationResidentSample] {
    let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
    guard !data.isEmpty else { return [] }
    let completeData: Data
    if data.last == 0x0A {
        completeData = data
    } else if let lastNewline = data.lastIndex(of: 0x0A) {
        completeData = Data(data[...lastNewline])
    } else {
        return []
    }
    guard let text = String(data: completeData, encoding: .utf8) else {
        throw PresentationProcessSamplerError.invalidArguments
    }
    return try text
        .split(whereSeparator: \.isNewline)
        .map { line in
            try JSONDecoder().decode(
                PresentationResidentSample.self,
                from: Data(line.utf8)
            )
        }
}
