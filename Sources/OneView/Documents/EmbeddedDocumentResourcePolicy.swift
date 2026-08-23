import Foundation
import UniformTypeIdentifiers

/// The physical resources WebKit may embed inside an authored document.
/// This is intentionally separate from `SupportedFormatsCatalog`: opening a
/// file as a OneView presentation and allowing WebKit to consume a subordinate
/// resource are different capabilities.
enum EmbeddedDocumentResourcePolicy {
    case svg
    case textDocument

    func mimeType(forFileName fileName: String) throws -> String {
        let pathExtension = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        guard !pathExtension.isEmpty else { throw URLError(.noPermissionsToReadFile) }

        if let definition = Self.definitions[pathExtension] {
            guard allowedCapabilities.contains(definition.capability) else {
                throw URLError(.noPermissionsToReadFile)
            }
            return definition.mimeType
        }

        guard let type = UTType(filenameExtension: pathExtension),
              !type.isDynamic,
              let capability = Self.capability(for: type),
              allowedCapabilities.contains(capability),
              let mimeType = type.preferredMIMEType
        else { throw URLError(.noPermissionsToReadFile) }
        return mimeType
    }

    func admitsDirectoryComponent(_ component: String) -> Bool {
        let pathExtension = URL(fileURLWithPath: component).pathExtension.lowercased()
        guard !pathExtension.isEmpty else { return true }
        if Self.packageExtensions.contains(pathExtension) { return false }
        return UTType(filenameExtension: pathExtension)?.conforms(to: .package) != true
    }

    private var allowedCapabilities: Set<Capability> {
        switch self {
        case .svg:
            [.image, .stylesheet, .font]
        case .textDocument:
            [.image, .video, .audio, .pdf]
        }
    }

    private static func capability(for type: UTType) -> Capability? {
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .pdf) { return .pdf }
        return nil
    }

    private enum Capability: Hashable {
        case image
        case video
        case audio
        case pdf
        case stylesheet
        case font
    }

    private struct Definition {
        let mimeType: String
        let capability: Capability
    }

    private static let definitions: [String: Definition] = [
        "aac": Definition(mimeType: "audio/aac", capability: .audio),
        "aif": Definition(mimeType: "audio/aiff", capability: .audio),
        "aiff": Definition(mimeType: "audio/aiff", capability: .audio),
        "alac": Definition(mimeType: "audio/alac", capability: .audio),
        "au": Definition(mimeType: "audio/basic", capability: .audio),
        "avif": Definition(mimeType: "image/avif", capability: .image),
        "bmp": Definition(mimeType: "image/bmp", capability: .image),
        "css": Definition(mimeType: "text/css", capability: .stylesheet),
        "flac": Definition(mimeType: "audio/flac", capability: .audio),
        "gif": Definition(mimeType: "image/gif", capability: .image),
        "heic": Definition(mimeType: "image/heic", capability: .image),
        "heif": Definition(mimeType: "image/heif", capability: .image),
        "ico": Definition(mimeType: "image/x-icon", capability: .image),
        "jpeg": Definition(mimeType: "image/jpeg", capability: .image),
        "jpg": Definition(mimeType: "image/jpeg", capability: .image),
        "m4a": Definition(mimeType: "audio/mp4", capability: .audio),
        "m4v": Definition(mimeType: "video/mp4", capability: .video),
        "mov": Definition(mimeType: "video/quicktime", capability: .video),
        "mp3": Definition(mimeType: "audio/mpeg", capability: .audio),
        "mp4": Definition(mimeType: "video/mp4", capability: .video),
        "oga": Definition(mimeType: "audio/ogg", capability: .audio),
        "ogg": Definition(mimeType: "audio/ogg", capability: .audio),
        "ogv": Definition(mimeType: "video/ogg", capability: .video),
        "opus": Definition(mimeType: "audio/ogg", capability: .audio),
        "otf": Definition(mimeType: "font/otf", capability: .font),
        "pdf": Definition(mimeType: "application/pdf", capability: .pdf),
        "png": Definition(mimeType: "image/png", capability: .image),
        "svg": Definition(mimeType: "image/svg+xml", capability: .image),
        "tif": Definition(mimeType: "image/tiff", capability: .image),
        "tiff": Definition(mimeType: "image/tiff", capability: .image),
        "ttf": Definition(mimeType: "font/ttf", capability: .font),
        "wav": Definition(mimeType: "audio/wav", capability: .audio),
        "webm": Definition(mimeType: "video/webm", capability: .video),
        "webp": Definition(mimeType: "image/webp", capability: .image),
        "wma": Definition(mimeType: "audio/x-ms-wma", capability: .audio),
        "woff": Definition(mimeType: "font/woff", capability: .font),
        "woff2": Definition(mimeType: "font/woff2", capability: .font),
    ]

    private static let packageExtensions: Set<String> = [
        "app", "appex", "bundle", "framework", "kext", "mdimporter",
        "plugin", "qlgenerator", "rtfd", "xcodeproj", "xcworkspace",
    ]
}
