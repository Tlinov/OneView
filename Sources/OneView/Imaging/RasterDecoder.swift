import Foundation

struct RasterDecodeRequest {
    let url: URL
    let frameIndex: Int
    let maxPixelSize: Int
    let priority: TaskPriority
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

enum PresentationPreparationError: LocalizedError, Equatable {
    case unreadable
    case unsupported
    case renderingFailed
    case timedOut
    case passwordProtected

    var errorDescription: String? {
        switch self {
        case .unreadable: "Не удалось прочитать файл."
        case .unsupported: "Формат не поддерживается системными декодерами macOS."
        case .renderingFailed: "Не удалось подготовить изображение к показу."
        case .timedOut: "Системный декодер не ответил вовремя."
        case .passwordProtected: "PDF защищён паролем."
        }
    }
}
