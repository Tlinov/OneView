import UniformTypeIdentifiers

enum MediaKind: Equatable {
    case image
    case video
    case text(TextDocumentFormat)
}

enum MediaFormatPolicy {
    static let explicitImageExtensions = specialistImageExtensions
        .union(standardImageExtensions)
        .union(["pdf"])

    static let explicitVideoExtensions: Set<String> = [
        "3g2", "3gp", "avi", "dv", "f4v", "flv", "m2ts", "m2v", "m4v",
        "mkv", "mov", "mp4", "mpeg", "mpg", "mts", "mxf", "ogv", "qt",
        "rm", "rmvb", "vob", "webm", "wmv",
    ]

    private static let specialistImageExtensions: Set<String> = [
        "3fr", "ari", "arw", "avif", "bay", "cap", "cr2", "cr3", "crw",
        "dcr", "dcs", "dib", "dng", "drf", "eip", "erf", "fff", "gpr",
        "heic", "heif", "iiq", "j2c", "j2k", "jp2", "jpe", "k25", "kdc",
        "mdc", "mef", "mos", "mrw", "nef", "nrw", "orf", "pef", "psb",
        "psd", "ptx", "pxn", "r3d", "raf", "raw", "rw2", "rwl", "rwz",
        "sr2", "srf", "srw", "svg", "tga", "x3f",
    ]

    private static let standardImageExtensions: Set<String> = [
        "bmp", "dds", "exr", "gif", "hdr", "hif", "icns", "ico", "jpeg",
        "jpg", "jxl", "ktx", "mpo", "pbm", "pct", "pgm", "pict", "png",
        "ppm", "sgi", "tif", "tiff", "webp", "xbm",
    ]

    static func accepts(_ url: URL) -> Bool {
        kind(for: url) != nil
    }

    static func kind(for url: URL) -> MediaKind? {
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return nil }

        if let explicitText = TextDocumentFormat.detectExplicit(filenameExtension: ext) {
            return .text(explicitText)
        }

        if explicitVideoExtensions.contains(ext) {
            return .video
        }

        if explicitImageExtensions.contains(ext) {
            return .image
        }

        let type = UTType(filenameExtension: ext)
        if type?.conforms(to: .movie) == true {
            return .video
        }

        if type?.conforms(to: .image) == true {
            return .image
        }

        return TextDocumentFormat.detect(url).map(MediaKind.text)
    }

    static func category(for url: URL) -> FileCategory? {
        guard let kind = kind(for: url) else { return nil }
        if url.pathExtension.lowercased() == "pdf" { return .pdf }
        return switch kind {
        case .image: .images
        case .video: .video
        case .text: .text
        }
    }
}
