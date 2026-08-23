import OneView

enum DefaultFileAssociation: Hashable {
    case contentType(String)
    case filenameExtension(String)
}

enum DefaultFileAssociationPolicy {
    static let mediaContentTypeIdentifiers = SupportedFormatsCatalog.contentTypeIdentifiers(
        in: [.images, .pdf, .video]
    )
    static let textContentTypeIdentifiers = SupportedFormatsCatalog.contentTypeIdentifiers(
        in: [.text]
    )

    static let mediaExtensions = SupportedFormatsCatalog.extensions(
        in: [.images, .pdf, .video]
    )

    static let textExtensions = SupportedFormatsCatalog.extensions(in: [.text])

    static let allContentTypeIdentifiers = SupportedFormatsCatalog.allContentTypeIdentifiers

    static let allExtensions = SupportedFormatsCatalog.allExtensions

    static let defaultContentTypeIdentifiers =
        SupportedFormatsCatalog.defaultAssociationContentTypeIdentifiers

    static let defaultExtensions = SupportedFormatsCatalog.defaultAssociationExtensions

    static func associations(for category: FileCategory) -> Set<DefaultFileAssociation> {
        let formats = SupportedFormatsCatalog.shared.formats.filter {
            $0.category == category
        }
        let contentTypeIdentifiers = Set(formats.map(\.contentType))
            .intersection(defaultContentTypeIdentifiers)
        let extensions = Set(formats.lazy.filter(\.defaultAssociation).map(\.extension))

        return Set(contentTypeIdentifiers.map(DefaultFileAssociation.contentType))
            .union(extensions.map(DefaultFileAssociation.filenameExtension))
    }

    static let defaultAssociations = Set(
        FileCategory.allCases.flatMap { associations(for: $0) }
    )
}
