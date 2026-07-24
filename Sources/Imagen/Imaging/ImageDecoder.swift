import Foundation

struct ImageDecodeRequest {
    let url: URL
    let frameIndex: Int
    let maxPixelSize: Int
    let priority: TaskPriority
}

protocol ImageDecoder: Sendable {
    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> DecodedImage
    func decode(_ request: ImageDecodeRequest) async throws -> DecodedImage
}

extension ImageDecoder {
    func decode(_ request: ImageDecodeRequest) async throws -> DecodedImage {
        try await decode(
            request.url,
            frameIndex: request.frameIndex,
            maxPixelSize: request.maxPixelSize
        )
    }
}

enum ImageDecodingError: LocalizedError, Equatable {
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
