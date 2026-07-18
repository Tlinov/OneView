enum DefaultFileAssociationPolicy {
    static let mediaContentTypeIdentifiers: Set<String> = [
        "com.adobe.pdf",
        "public.camera-raw-image",
        "public.image",
        "public.movie",
        "public.svg-image",
    ]

    static let textContentTypeIdentifiers: Set<String> = [
        "com.imagen.mermaid",
        "public.text",
    ]

    static let mediaExtensions = MediaFormatPolicy.explicitImageExtensions
        .union(MediaFormatPolicy.explicitVideoExtensions)
        .union(["pdf"])

    static let textExtensions = TextDocumentFormat.explicitFilenameExtensions

    static let allContentTypeIdentifiers = mediaContentTypeIdentifiers
        .union(textContentTypeIdentifiers)

    static let allExtensions = mediaExtensions.union(textExtensions)

    /// macOS couples the default handler for HTML files to the system web-browser role.
    /// Imagen still declares and opens HTML, but must never claim that role.
    static let defaultContentTypeIdentifiers = mediaContentTypeIdentifiers
        .union(["com.imagen.mermaid"])

    static let defaultExtensions = allExtensions.subtracting(["html"])
}
