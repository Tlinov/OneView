import CoreGraphics
import Foundation

/// A bounded, passive raster that an embedding surface can display without
/// taking ownership of OneView's viewer window or playback lifecycle.
public struct OneViewPreviewFrame: @unchecked Sendable {
    public enum Kind: String, Sendable {
        case image
        case video
        case text
        case markdown
        case mermaid
    }

    public let image: CGImage
    public let sourceSize: CGSize
    public let formatName: String
    public let kind: Kind
    public let pageOrFrameCount: Int

    public var pixelSize: CGSize {
        CGSize(width: image.width, height: image.height)
    }

    init(
        image: CGImage,
        sourceSize: CGSize,
        formatName: String,
        kind: Kind,
        pageOrFrameCount: Int = 1
    ) {
        self.image = image
        self.sourceSize = sourceSize
        self.formatName = formatName
        self.kind = kind
        self.pageOrFrameCount = pageOrFrameCount
    }
}

public enum OneViewPreviewError: LocalizedError, Sendable {
    case unsupported
    case renderingFailed

    public var errorDescription: String? {
        switch self {
        case .unsupported:
            "Формат не поддерживается OneView."
        case .renderingFailed:
            "Не удалось подготовить встроенное представление файла."
        }
    }
}
