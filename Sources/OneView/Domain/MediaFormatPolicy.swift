import Foundation

enum MediaKind: Equatable {
    case image
    case video
    case text(TextDocumentFormat)
}

enum MediaFormatPolicy {
    static let explicitImageExtensions = SupportedFormatsCatalog.extensions(
        in: [.images, .pdf]
    )
    static let explicitVideoExtensions = SupportedFormatsCatalog.extensions(in: [.video])

    static func accepts(_ url: URL) -> Bool {
        kind(for: url) != nil
    }

    static func kind(for url: URL) -> MediaKind? {
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return nil }

        guard let definition = SupportedFormatsCatalog.definition(for: ext) else {
            return nil
        }
        return switch definition.category {
        case .images, .pdf:
            .image
        case .video:
            .video
        case .text:
            TextDocumentFormat.detectExplicit(filenameExtension: ext).map(MediaKind.text)
        }
    }

    static func category(for url: URL) -> FileCategory? {
        guard let definition = SupportedFormatsCatalog.definition(
            for: url.pathExtension
        ) else { return nil }
        return definition.category
    }
}
