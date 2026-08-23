import Foundation

struct RasterDecodeRequest {
    let url: URL
    let frameIndex: Int
    let maxPixelSize: Int
    let priority: TaskPriority
    let expectedFingerprint: String

    init(
        url: URL,
        frameIndex: Int,
        maxPixelSize: Int,
        priority: TaskPriority,
        expectedFingerprint: String? = nil
    ) {
        self.url = url
        self.frameIndex = frameIndex
        self.maxPixelSize = maxPixelSize
        self.priority = priority
        self.expectedFingerprint = expectedFingerprint
            ?? FileContentFingerprint.make(for: url)
    }
}

protocol RasterDecoder: Sendable {
    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode
    func decode(_ request: RasterDecodeRequest) async throws -> RasterDecode
}

extension RasterDecoder {
    func decode(_ request: RasterDecodeRequest) async throws -> RasterDecode {
        try await decode(
            request.url,
            frameIndex: request.frameIndex,
            maxPixelSize: request.maxPixelSize
        )
    }
}
