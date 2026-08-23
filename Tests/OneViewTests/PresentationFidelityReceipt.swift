import Foundation
@testable import OneView

struct PresentationFidelityExecution: Codable, Equatable {
    let selector: String
    let discoveredTests: Int
    let durationMilliseconds: Double
    let outputSHA256: String
    let result: String

    func validate() throws {
        guard discoveredTests > 0,
              durationMilliseconds.isFinite,
              durationMilliseconds >= 0,
              outputSHA256.count == 64,
              outputSHA256.allSatisfy(\.isHexDigit),
              result == "passed"
        else { throw PresentationFidelityReceiptError.invalidExecution(selector) }
    }
}

struct PresentationFidelityExecutionLedger: Codable, Equatable {
    let schemaVersion: Int
    let corpusHash: String
    let commit: String
    let executions: [PresentationFidelityExecution]

    static func read(from url: URL) throws -> Self {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func validate(corpus: PresentationFidelityCorpus) throws {
        guard schemaVersion == 1,
              corpusHash == corpus.contentHash,
              BenchmarkSourceRevision.isRevision(commit),
              try commit.lowercased() == (BenchmarkSourceRevision.current)
        else { throw PresentationFidelityReceiptError.ledgerIdentity }
        let selectors = executions.map(\.selector)
        guard selectors == corpus.evidenceSelectors,
              Set(selectors).count == selectors.count
        else { throw PresentationFidelityReceiptError.selectorSet }
        try executions.forEach { try $0.validate() }
    }
}

struct PresentationFidelityReceipt: Codable, Equatable {
    struct Environment: Codable, Equatable {
        let generatedAt: String
        let hardwareModel: String
        let operatingSystem: String
    }

    let identity: ReleasePerformanceReceiptIdentity
    let corpusSchemaVersion: Int
    let corpusVersion: String
    let runnerVersion: Int
    let axisKeys: [String]
    let executions: [PresentationFidelityExecution]
    let environment: Environment

    init(
        corpus: PresentationFidelityCorpus,
        ledger: PresentationFidelityExecutionLedger,
        environment: Environment
    ) throws {
        try ledger.validate(corpus: corpus)
        identity = try .current(corpusHash: corpus.contentHash)
        corpusSchemaVersion = corpus.schemaVersion
        corpusVersion = corpus.corpusVersion
        runnerVersion = corpus.runnerVersion
        axisKeys = corpus.axisKeys
        executions = ledger.executions
        self.environment = environment
        try validate(corpus: corpus)
    }

    func validate(corpus: PresentationFidelityCorpus) throws {
        try corpus.validate()
        try identity.validate()
        guard identity.corpusHash == corpus.contentHash,
              corpusSchemaVersion == corpus.schemaVersion,
              corpusVersion == corpus.corpusVersion,
              runnerVersion == corpus.runnerVersion,
              axisKeys == corpus.axisKeys,
              executions.map(\.selector) == corpus.evidenceSelectors
        else { throw PresentationFidelityReceiptError.corpusIdentity }
        try executions.forEach { try $0.validate() }
    }

    func write(to url: URL, corpus: PresentationFidelityCorpus) throws {
        try validate(corpus: corpus)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

enum PresentationFidelityReceiptError: Error, Equatable {
    case ledgerIdentity
    case selectorSet
    case invalidExecution(String)
    case corpusIdentity
}
