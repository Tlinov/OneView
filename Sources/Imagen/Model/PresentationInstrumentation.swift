import OSLog

enum PresentationInstrumentation {
    static let signposter = OSSignposter(
        subsystem: ImagenApplicationIdentity.bundleIdentifier,
        category: "Presentation"
    )
}
