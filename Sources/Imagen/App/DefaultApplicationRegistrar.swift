import AppKit
import UniformTypeIdentifiers

struct DefaultApplicationRegistrationReceipt: Equatable {
    let contentTypeCount: Int
    let filenameExtensionCount: Int
}

@MainActor
protocol DefaultApplicationWorkspace {
    func requestDefaultApplication(
        at applicationURL: URL,
        toOpen contentType: UTType
    ) async throws
    func requestDefaultApplication(
        at applicationURL: URL,
        toOpenContentTypeOfFileAt fileURL: URL
    ) async throws
    func urlForApplication(toOpen contentType: UTType) -> URL?
    func urlForApplication(toOpen url: URL) -> URL?
}

extension NSWorkspace: DefaultApplicationWorkspace {
    func requestDefaultApplication(
        at applicationURL: URL,
        toOpen contentType: UTType
    ) async throws {
        try await setDefaultApplication(at: applicationURL, toOpen: contentType)
    }

    func requestDefaultApplication(
        at applicationURL: URL,
        toOpenContentTypeOfFileAt fileURL: URL
    ) async throws {
        try await setDefaultApplication(
            at: applicationURL,
            toOpenContentTypeOfFileAt: fileURL
        )
    }
}

@MainActor
struct DefaultApplicationRegistrar {
    private let workspace: any DefaultApplicationWorkspace
    private let fileManager: FileManager
    private let confirmationTimeout: Duration
    private let confirmationPollInterval: Duration

    init(
        workspace: any DefaultApplicationWorkspace = NSWorkspace.shared,
        fileManager: FileManager = .default,
        confirmationTimeout: Duration = .seconds(2),
        confirmationPollInterval: Duration = .milliseconds(50)
    ) {
        precondition(confirmationTimeout >= .zero)
        precondition(confirmationPollInterval >= .zero)
        self.workspace = workspace
        self.fileManager = fileManager
        self.confirmationTimeout = confirmationTimeout
        self.confirmationPollInterval = confirmationPollInterval
    }

    func makeDefault(applicationURL: URL) async throws -> DefaultApplicationRegistrationReceipt {
        let applicationURL = applicationURL.standardizedFileURL
        guard Bundle(url: applicationURL)?.bundleIdentifier == ImagenApplicationIdentity.bundleIdentifier else {
            throw RegistrationError.invalidApplication(applicationURL)
        }

        for identifier in DefaultFileAssociationPolicy.defaultContentTypeIdentifiers.sorted() {
            let contentType = UTType(identifier) ?? UTType(importedAs: identifier)
            try await workspace.requestDefaultApplication(
                at: applicationURL,
                toOpen: contentType
            )
            try await waitForExpectedHandler(
                expected: applicationURL,
                association: identifier,
                lookup: { workspace.urlForApplication(toOpen: contentType) }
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
            try await workspace.requestDefaultApplication(
                at: applicationURL,
                toOpenContentTypeOfFileAt: probeURL
            )
            try await waitForExpectedHandler(
                expected: applicationURL,
                association: ".\(ext)",
                lookup: { workspace.urlForApplication(toOpen: probeURL) }
            )
        }

        return DefaultApplicationRegistrationReceipt(
            contentTypeCount: DefaultFileAssociationPolicy.defaultContentTypeIdentifiers.count,
            filenameExtensionCount: DefaultFileAssociationPolicy.defaultExtensions.count
        )
    }

    private func waitForExpectedHandler(
        expected expectedURL: URL,
        association: String,
        lookup: () -> URL?
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: confirmationTimeout)
        var actualURL: URL?

        while true {
            try Task.checkCancellation()
            actualURL = lookup()
            if applicationURLsMatch(actualURL, expectedURL) {
                return
            }

            let now = clock.now
            guard now < deadline else { break }
            let nextPoll = min(now.advanced(by: confirmationPollInterval), deadline)
            try await clock.sleep(until: nextPoll)
        }

        if let actualURL {
            throw RegistrationError.unexpectedDefaultHandler(association, actualURL)
        }
        throw RegistrationError.missingDefaultHandler(association)
    }

    private func applicationURLsMatch(_ actualURL: URL?, _ expectedURL: URL) -> Bool {
        actualURL?.standardizedFileURL.resolvingSymlinksInPath()
            == expectedURL.standardizedFileURL.resolvingSymlinksInPath()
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
            "В \(url.path) нет приложения Imagen с bundle identifier "
                + ImagenApplicationIdentity.bundleIdentifier + "."
        case let .cannotCreateProbe(url):
            "Не удалось создать временный файл \(url.lastPathComponent)."
        case let .missingDefaultHandler(association):
            "Launch Services не вернул обработчик для \(association)."
        case let .unexpectedDefaultHandler(association, url):
            "Для \(association) остался другой обработчик: \(url.path)."
        }
    }
}
