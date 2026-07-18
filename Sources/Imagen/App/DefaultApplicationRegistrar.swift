import AppKit
import UniformTypeIdentifiers

struct DefaultApplicationRegistrationReceipt: Equatable {
    let contentTypeCount: Int
    let filenameExtensionCount: Int
}

@MainActor
protocol DefaultApplicationWorkspace {
    func setDefaultApplication(at applicationURL: URL, toOpen contentType: UTType) async throws
    func setDefaultApplication(
        at applicationURL: URL,
        toOpenContentTypeOfFileAt fileURL: URL
    ) async throws
    func urlForApplication(toOpen contentType: UTType) -> URL?
    func urlForApplication(toOpen url: URL) -> URL?
}

extension NSWorkspace: DefaultApplicationWorkspace {}

@MainActor
struct DefaultApplicationRegistrar {
    private let workspace: any DefaultApplicationWorkspace
    private let fileManager: FileManager

    init(
        workspace: any DefaultApplicationWorkspace = NSWorkspace.shared,
        fileManager: FileManager = .default
    ) {
        self.workspace = workspace
        self.fileManager = fileManager
    }

    func makeDefault(applicationURL: URL) async throws -> DefaultApplicationRegistrationReceipt {
        let applicationURL = applicationURL.standardizedFileURL
        guard Bundle(url: applicationURL)?.bundleIdentifier == "com.imagen.viewer" else {
            throw RegistrationError.invalidApplication(applicationURL)
        }

        for identifier in DefaultFileAssociationPolicy.defaultContentTypeIdentifiers.sorted() {
            let contentType = UTType(identifier) ?? UTType(importedAs: identifier)
            try await workspace.setDefaultApplication(at: applicationURL, toOpen: contentType)
            try requireImagen(
                workspace.urlForApplication(toOpen: contentType),
                expected: applicationURL,
                association: identifier
            )
        }

        let probeDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("Imagen-Default-Associations-\(UUID().uuidString)")
        try fileManager.createDirectory(at: probeDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: probeDirectory) }

        for ext in DefaultFileAssociationPolicy.defaultExtensions.sorted() {
            let probeURL = probeDirectory
                .appendingPathComponent("document")
                .appendingPathExtension(ext)
            guard fileManager.createFile(atPath: probeURL.path, contents: Data()) else {
                throw RegistrationError.cannotCreateProbe(probeURL)
            }
            try await workspace.setDefaultApplication(
                at: applicationURL,
                toOpenContentTypeOfFileAt: probeURL
            )
            try requireImagen(
                workspace.urlForApplication(toOpen: probeURL),
                expected: applicationURL,
                association: ".\(ext)"
            )
        }

        return DefaultApplicationRegistrationReceipt(
            contentTypeCount: DefaultFileAssociationPolicy.defaultContentTypeIdentifiers.count,
            filenameExtensionCount: DefaultFileAssociationPolicy.defaultExtensions.count
        )
    }

    private func requireImagen(
        _ actualURL: URL?,
        expected expectedURL: URL,
        association: String
    ) throws {
        guard let actualURL else {
            throw RegistrationError.missingDefaultHandler(association)
        }
        let actual = actualURL.standardizedFileURL.resolvingSymlinksInPath()
        let expected = expectedURL.standardizedFileURL.resolvingSymlinksInPath()
        guard actual == expected else {
            throw RegistrationError.unexpectedDefaultHandler(association, actualURL)
        }
    }
}

private enum RegistrationError: LocalizedError {
    case invalidApplication(URL)
    case cannotCreateProbe(URL)
    case missingDefaultHandler(String)
    case unexpectedDefaultHandler(String, URL)

    var errorDescription: String? {
        switch self {
        case let .invalidApplication(url):
            "В \(url.path) нет приложения Imagen с bundle identifier com.imagen.viewer."
        case let .cannotCreateProbe(url):
            "Не удалось создать временный файл \(url.lastPathComponent)."
        case let .missingDefaultHandler(association):
            "Launch Services не вернул обработчик для \(association)."
        case let .unexpectedDefaultHandler(association, url):
            "Для \(association) остался другой обработчик: \(url.path)."
        }
    }
}
