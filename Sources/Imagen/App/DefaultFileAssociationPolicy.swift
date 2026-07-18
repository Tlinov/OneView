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
}
