import Foundation

protocol ImageDecoder: Sendable {
    var name: String { get }
    func canDecode(_ url: URL) -> Bool
    func decode(_ url: URL, maxPixelSize: Int) async throws -> DecodedImage
}

enum ImageDecodingError: LocalizedError {
    case unreadable
    case unsupported
    case renderingFailed

    var errorDescription: String? {
        switch self {
        case .unreadable: "Не удалось прочитать файл."
        case .unsupported: "Формат не поддерживается системными декодерами macOS."
        case .renderingFailed: "Не удалось подготовить изображение к показу."
        }
    }
}
