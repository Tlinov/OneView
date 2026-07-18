import Foundation

protocol ImageDecoder: Sendable {
    func decode(_ url: URL, frameIndex: Int, maxPixelSize: Int) async throws -> DecodedImage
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
