import Foundation

package struct RasterDecodeRequest {
    package let url: URL
    package let frameIndex: Int
    package let maxPixelSize: Int
    package let priority: TaskPriority
    package let isPreview: Bool
    package let expectedFingerprint: String

    package init(
        url: URL,
        frameIndex: Int,
        maxPixelSize: Int,
        priority: TaskPriority,
        expectedFingerprint: String? = nil,
        isPreview: Bool = false
    ) {
        self.url = url
        self.frameIndex = frameIndex
        self.maxPixelSize = maxPixelSize
        self.priority = priority
        self.isPreview = isPreview
        self.expectedFingerprint = expectedFingerprint
            ?? FileContentFingerprint.make(for: url)
    }
}

package protocol RasterDecoder: Sendable {
    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> RasterDecode
    func decode(_ request: RasterDecodeRequest) async throws -> RasterDecode
}

package extension RasterDecoder {
    func decode(_ request: RasterDecodeRequest) async throws -> RasterDecode {
        try await decode(
            request.url,
            frameIndex: request.frameIndex,
            maxPixelSize: request.maxPixelSize
        )
    }
}
