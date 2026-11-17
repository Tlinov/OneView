import Foundation
@testable import OneView
import Testing

struct TextDocumentLoadingTests {
    @Test func cancellationStopsTheReaderAndSkipsDecode() async throws {
        let reader = GatedTextDataReader(data: Data("# Stale".utf8))
        let decoder = DecodeSourceProbe()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-cancelled-\(UUID().uuidString).md")
        try Data("# Placeholder".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let task = Task {
            try await TextDocumentLoader.loadDocument(
                url,
                readSource: reader.read,
                decodeText: decoder.decode
            )
        }
        try await waitUntil { await reader.hasStarted }

        task.cancel()
        try await waitUntil { await reader.wasCancelled }
        await reader.release()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(decoder.callCount == 0)
    }

    @Test func binaryGarbageIsRejectedInsteadOfBecomingText() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("oneview-text-binary-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([0x00, 0x01, 0x02, 0x03, 0x7F, 0x80]).write(to: url)

        await #expect(throws: CocoaError.self) {
            try await TextDocumentLoader.loadDocument(url)
        }
    }

    @Test func validUTF8LogsKeepControlSequencesInsteadOfBeingMisclassifiedAsBinary() throws {
        let source = "\u{001B}[31merror\u{001B}[0m\u{000C}next page"

        let decoded = try TextDocumentLoader.decodedText(from: Data(source.utf8))

        #expect(decoded.source == source)
        #expect(decoded.encoding == .utf8(hasBOM: false))
    }

    @Test func cp1251TextRoundTripsThroughItsNativeEncoding() throws {
        let source = "Привет, мир — текст из девяностых\nВторая строка про архив"
        let data = try #require(source.data(using: .windowsCP1251))

        let decoded = try TextDocumentLoader.decodedText(from: data)

        #expect(decoded.source == source)
        #expect(decoded.encoding == .other(.windowsCP1251))
        #expect(try decoded.encoding.encode(decoded.source) == data)
    }

    @Test func westernLegacyTextIsAcceptedWhenItRestoresByteForByte() throws {
        let source = "café — résumé naïve, déjà vu\n"
        let data = try #require(source.data(using: .windowsCP1252))

        let decoded = try TextDocumentLoader.decodedText(from: data)

        #expect(decoded.source == source)
        #expect(try decoded.encoding.encode(decoded.source) == data)
    }

    @Test func printableBytesOutsideEveryCandidateEncodingStayRejected() {
        #expect(throws: CocoaError.self) {
            _ = try TextDocumentLoader.decodedText(from: Data([0x74, 0x65, 0x98, 0x81, 0x0A]))
        }
    }

    private func waitUntil(
        timeout: Duration = .seconds(1),
        _ condition: @escaping @Sendable () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while await !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await condition())
    }
}

private actor GatedTextDataReader {
    private let data: Data
    private var started = false
    private var cancelled = false
    private var released = false
    private var releaseContinuations: [CheckedContinuation<Void, Never>] = []

    init(data: Data) {
        self.data = data
    }

    var hasStarted: Bool {
        started
    }

    var wasCancelled: Bool {
        cancelled
    }

    func read(
        _ url: URL,
        _: Int,
        _: Int
    ) async throws -> StableFileContentRead {
        started = true
        await withTaskCancellationHandler {
            await waitUntilReleased()
        } onCancel: {
            Task { await self.recordCancellation() }
        }
        try Task.checkCancellation()
        return .snapshot(StableFileContentSnapshot(
            url: url,
            data: data,
            fingerprint: FileContentFingerprint.make(for: url)
        ))
    }

    func release() {
        released = true
        releaseContinuations.forEach { $0.resume() }
        releaseContinuations.removeAll()
    }

    private func waitUntilReleased() async {
        guard !released else { return }
        await withCheckedContinuation { continuation in
            releaseContinuations.append(continuation)
        }
    }

    private func recordCancellation() {
        cancelled = true
    }
}

private final class DecodeSourceProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func decode(_ data: Data) throws -> TextDocumentLoader.DecodedText {
        lock.lock()
        count += 1
        lock.unlock()
        return try TextDocumentLoader.decodedText(from: data)
    }
}
