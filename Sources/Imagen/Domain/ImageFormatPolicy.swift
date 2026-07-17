import UniformTypeIdentifiers

enum ImageFormatPolicy {
    private static let additionalExtensions: Set<String> = [
        "3fr", "ari", "arw", "avif", "bay", "cap", "cr2", "cr3", "crw",
        "dcr", "dcs", "dib", "dng", "drf", "eip", "erf", "fff", "gpr",
        "heic", "heif", "iiq", "j2c", "j2k", "jp2", "jpe", "k25", "kdc",
        "mdc", "mef", "mos", "mrw", "nef", "nrw", "orf", "pef", "psb",
        "psd", "ptx", "pxn", "r3d", "raf", "raw", "rw2", "rwl", "rwz",
        "sr2", "srf", "srw", "svg", "tga", "x3f",
    ]

    static func accepts(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return false }

        if additionalExtensions.contains(ext) || ext == "pdf" {
            return true
        }

        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .image)
    }
}
