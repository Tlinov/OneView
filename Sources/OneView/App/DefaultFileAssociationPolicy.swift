enum DefaultFileAssociation: Hashable {
    case contentType(String)
    case filenameExtension(String)
}

enum DefaultFileAssociationPolicy {
    static let mediaContentTypeIdentifiers: Set<String> = [
        "com.adobe.pdf",
        "public.camera-raw-image",
        "public.image",
        "public.movie",
        "public.svg-image",
    ]

    static let textContentTypeIdentifiers: Set<String> = [
        "com.oneview.mermaid",
        "public.text",
    ]

    static let mediaExtensions = MediaFormatPolicy.explicitImageExtensions
        .union(MediaFormatPolicy.explicitVideoExtensions)

    static let textExtensions = TextDocumentFormat.explicitFilenameExtensions

    static let allContentTypeIdentifiers = mediaContentTypeIdentifiers
        .union(textContentTypeIdentifiers)

    static let allExtensions = mediaExtensions.union(textExtensions)

    /// macOS couples the default handler for HTML files to the system web-browser role.
    /// OneView still declares and opens HTML, but must never claim that role.
    static let defaultContentTypeIdentifiers = mediaContentTypeIdentifiers
        .union(["com.oneview.mermaid"])

    static let defaultExtensions = allExtensions.subtracting(["html"])

    static func associations(for category: FileCategory) -> Set<DefaultFileAssociation> {
        let contentTypeIdentifiers: Set<String>
        let extensions: Set<String>

        switch category {
        case .images:
            contentTypeIdentifiers = [
                "public.camera-raw-image",
                "public.image",
                "public.svg-image",
            ]
            extensions = MediaFormatPolicy.explicitImageExtensions.subtracting(["pdf"])
        case .pdf:
            contentTypeIdentifiers = ["com.adobe.pdf"]
            extensions = ["pdf"]
        case .video:
            contentTypeIdentifiers = ["public.movie"]
            extensions = MediaFormatPolicy.explicitVideoExtensions
        case .text:
            contentTypeIdentifiers = ["com.oneview.mermaid"]
            extensions = TextDocumentFormat.explicitFilenameExtensions.subtracting(["html"])
        }

        return Set(contentTypeIdentifiers.map(DefaultFileAssociation.contentType))
            .union(extensions.map(DefaultFileAssociation.filenameExtension))
    }

    static let defaultAssociations = Set(
        FileCategory.allCases.flatMap { associations(for: $0) }
    )
}
