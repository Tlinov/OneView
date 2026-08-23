import AppKit
import Observation
import OneView
import UniformTypeIdentifiers

struct DefaultApplicationRegistrationReceipt: Equatable {
    let contentTypeCount: Int
    let filenameExtensionCount: Int
}

enum DefaultApplicationAssociationCoverage: Equatable {
    case checking
    case otherApplication
    case partial(selected: Int, total: Int)
    case selected
}

struct DefaultApplicationCategoryState: Equatable {
    var coverage: DefaultApplicationAssociationCoverage = .checking
    var isAssigning = false
    var errorMessage: String?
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
@Observable
final class DefaultApplicationAssociationService {
    private(set) var categoryStates: [FileCategory: DefaultApplicationCategoryState]
    private(set) var activeCategory: FileCategory?

    private let applicationURL: URL
    private let workspace: any DefaultApplicationWorkspace
    private let fileManager: FileManager
    private let confirmationTimeout: Duration
    private let confirmationPollInterval: Duration

    init(
        applicationURL: URL = Bundle.main.bundleURL,
        workspace: any DefaultApplicationWorkspace = NSWorkspace.shared,
        fileManager: FileManager = .default,
        confirmationTimeout: Duration = .seconds(2),
        confirmationPollInterval: Duration = .milliseconds(50)
    ) {
        precondition(confirmationTimeout >= .zero)
        precondition(confirmationPollInterval >= .zero)
        self.applicationURL = applicationURL.standardizedFileURL
        self.workspace = workspace
        self.fileManager = fileManager
        self.confirmationTimeout = confirmationTimeout
        self.confirmationPollInterval = confirmationPollInterval
        categoryStates = Dictionary(
            uniqueKeysWithValues: FileCategory.allCases.map {
                ($0, DefaultApplicationCategoryState())
            }
        )
    }

    func assignedExtensions(for representativeURLs: [URL]) -> Set<String> {
        var assigned: Set<String> = []
        for url in representativeURLs {
            let ext = url.pathExtension.lowercased()
            guard !ext.isEmpty,
                  applicationURLsMatch(workspace.urlForApplication(toOpen: url), applicationURL)
            else { continue }
            assigned.insert(ext)
        }
        return assigned
    }

    func refreshAll() async {
        guard activeCategory == nil else { return }
        for category in FileCategory.allCases {
            await refresh(category)
        }
    }

    func assign(_ category: FileCategory) async {
        guard activeCategory == nil else { return }
        activeCategory = category
        update(category) {
            $0.isAssigning = true
            $0.errorMessage = nil
        }
        do {
            try validateApplication()
            let probeDirectory = try makeProbeDirectory()
            defer { try? fileManager.removeItem(at: probeDirectory) }
            for association in DefaultFileAssociationPolicy.associations(for: category).sortedForRegistration {
                try await assign(association, probeDirectory: probeDirectory)
            }
        } catch {
            update(category) { $0.errorMessage = error.localizedDescription }
        }
        await refresh(category, preservingError: true)
        update(category) { $0.isAssigning = false }
        activeCategory = nil
    }

    func makeDefault() async throws -> DefaultApplicationRegistrationReceipt {
        try validateApplication()
        let probeDirectory = try makeProbeDirectory()
        defer { try? fileManager.removeItem(at: probeDirectory) }
        for association in DefaultFileAssociationPolicy.defaultAssociations.sortedForRegistration {
            try await assign(association, probeDirectory: probeDirectory)
        }
        return DefaultApplicationRegistrationReceipt(
            contentTypeCount: DefaultFileAssociationPolicy.defaultContentTypeIdentifiers.count,
            filenameExtensionCount: DefaultFileAssociationPolicy.defaultExtensions.count
        )
    }

    private func refresh(_ category: FileCategory, preservingError: Bool = false) async {
        update(category) {
            $0.coverage = .checking
            if !preservingError { $0.errorMessage = nil }
        }
        do {
            try validateApplication()
            let probeDirectory = try makeProbeDirectory()
            defer { try? fileManager.removeItem(at: probeDirectory) }
            let associations = DefaultFileAssociationPolicy.associations(for: category)
            let selected = try associations.reduce(into: 0) { count, association in
                if try isSelected(association, probeDirectory: probeDirectory) {
                    count += 1
                }
            }
            update(category) {
                $0.coverage = switch selected {
                case 0: .otherApplication
                case associations.count: .selected
                default: .partial(selected: selected, total: associations.count)
                }
            }
        } catch {
            update(category) {
                $0.coverage = .otherApplication
                $0.errorMessage = error.localizedDescription
            }
        }
    }

    private func assign(
        _ association: DefaultFileAssociation,
        probeDirectory: URL
    ) async throws {
        switch association {
        case let .contentType(identifier):
            let contentType = UTType(identifier) ?? UTType(importedAs: identifier)
            try await workspace.requestDefaultApplication(
                at: applicationURL,
                toOpen: contentType
            )
            try await waitForExpectedHandler(
                association: identifier,
                lookup: { workspace.urlForApplication(toOpen: contentType) }
            )
        case let .filenameExtension(ext):
            let probeURL = try probeURL(for: ext, in: probeDirectory)
            try await workspace.requestDefaultApplication(
                at: applicationURL,
                toOpenContentTypeOfFileAt: probeURL
            )
            try await waitForExpectedHandler(
                association: ".\(ext)",
                lookup: { workspace.urlForApplication(toOpen: probeURL) }
            )
        }
    }

    private func isSelected(
        _ association: DefaultFileAssociation,
        probeDirectory: URL
    ) throws -> Bool {
        let actualURL: URL?
        switch association {
        case let .contentType(identifier):
            let contentType = UTType(identifier) ?? UTType(importedAs: identifier)
            actualURL = workspace.urlForApplication(toOpen: contentType)
        case let .filenameExtension(ext):
            actualURL = try workspace.urlForApplication(
                toOpen: probeURL(for: ext, in: probeDirectory)
            )
        }
        return applicationURLsMatch(actualURL, applicationURL)
    }

    private func validateApplication() throws {
        guard Bundle(url: applicationURL)?.bundleIdentifier
            == OneViewApplicationIdentity.bundleIdentifier
        else {
            throw DefaultApplicationAssociationError.invalidApplication(applicationURL)
        }
    }

    private func makeProbeDirectory() throws -> URL {
        let url = fileManager.temporaryDirectory
            .appendingPathComponent("OneView-Default-Associations-\(UUID().uuidString)")
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func probeURL(for ext: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("document").appendingPathExtension(ext)
        let exists = fileManager.fileExists(atPath: url.path)
        let isAvailable = exists || fileManager.createFile(atPath: url.path, contents: Data())
        guard isAvailable else {
            throw DefaultApplicationAssociationError.cannotCreateProbe(url)
        }
        return url
    }

    private func waitForExpectedHandler(
        association: String,
        lookup: () -> URL?
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: confirmationTimeout)
        var actualURL: URL?

        while true {
            try Task.checkCancellation()
            actualURL = lookup()
            if applicationURLsMatch(actualURL, applicationURL) { return }

            let now = clock.now
            guard now < deadline else { break }
            try await clock.sleep(
                until: min(now.advanced(by: confirmationPollInterval), deadline)
            )
        }

        if let actualURL {
            throw DefaultApplicationAssociationError.unexpectedDefaultHandler(
                association,
                actualURL
            )
        }
        throw DefaultApplicationAssociationError.missingDefaultHandler(association)
    }

    private func applicationURLsMatch(_ actualURL: URL?, _ expectedURL: URL) -> Bool {
        actualURL?.standardizedFileURL.resolvingSymlinksInPath()
            == expectedURL.standardizedFileURL.resolvingSymlinksInPath()
    }

    private func update(
        _ category: FileCategory,
        _ transform: (inout DefaultApplicationCategoryState) -> Void
    ) {
        var state = categoryStates[category] ?? DefaultApplicationCategoryState()
        transform(&state)
        categoryStates[category] = state
    }
}

private extension Set<DefaultFileAssociation> {
    var sortedForRegistration: [DefaultFileAssociation] {
        sorted { lhs, rhs in lhs.sortKey < rhs.sortKey }
    }
}

private extension DefaultFileAssociation {
    var sortKey: String {
        switch self {
        case let .contentType(identifier): "0:\(identifier)"
        case let .filenameExtension(ext): "1:\(ext)"
        }
    }
}

private enum DefaultApplicationAssociationError: LocalizedError {
    case invalidApplication(URL)
    case cannotCreateProbe(URL)
    case missingDefaultHandler(String)
    case unexpectedDefaultHandler(String, URL)

    var errorDescription: String? {
        switch self {
        case let .invalidApplication(url):
            OneViewL10n.string(
                "error.association.invalid_app",
                url.path,
                OneViewApplicationIdentity.bundleIdentifier
            )
        case let .cannotCreateProbe(url):
            OneViewL10n.string("error.association.temp_file", url.lastPathComponent)
        case let .missingDefaultHandler(association):
            OneViewL10n.string("error.association.no_handler", association)
        case let .unexpectedDefaultHandler(association, url):
            OneViewL10n.string("error.association.other_handler", association, url.path)
        }
    }
}
