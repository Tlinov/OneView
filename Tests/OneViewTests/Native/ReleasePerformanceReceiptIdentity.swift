import CryptoKit
import Foundation
@testable import OneView

struct ReleasePerformanceReceiptIdentity: Codable, Equatable {
    let budgetSchemaVersion: Int
    let budgetHash: String
    let corpusHash: String
    let commit: String

    static func current(corpusHash: String) throws -> Self {
        guard isSHA256(corpusHash) else {
            throw ReleasePerformanceReceiptIdentityError.invalidCorpusHash
        }
        let budget = ReleasePerformanceBudgets.shared
        return try Self(
            budgetSchemaVersion: budget.manifest.schemaVersion,
            budgetHash: budget.contentHash,
            corpusHash: corpusHash,
            commit: BenchmarkSourceRevision.current
        )
    }

    func validate() throws {
        let budget = ReleasePerformanceBudgets.shared
        guard budgetSchemaVersion == budget.manifest.schemaVersion,
              budgetHash == budget.contentHash
        else {
            throw ReleasePerformanceReceiptIdentityError.budgetMismatch
        }
        guard Self.isSHA256(corpusHash) else {
            throw ReleasePerformanceReceiptIdentityError.invalidCorpusHash
        }
        guard BenchmarkSourceRevision.isRevision(commit) else {
            throw ReleasePerformanceReceiptIdentityError.invalidCommit
        }
        let currentCommit = try BenchmarkSourceRevision.current
        guard commit.lowercased() == currentCommit else {
            throw ReleasePerformanceReceiptIdentityError.commitMismatch(
                expected: currentCommit,
                actual: commit
            )
        }
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy(\.isHexDigit)
    }
}

enum ReleasePerformanceReceiptIdentityError: Error, Equatable {
    case budgetMismatch
    case invalidCorpusHash
    case invalidCommit
    case commitMismatch(expected: String, actual: String)
}

enum BenchmarkSourceRevision {
    private static let environmentKeys = [
        "ONEVIEW_FIDELITY_COMMIT",
        "ONEVIEW_BENCHMARK_COMMIT",
        "ONEVIEW_DIAGRAM_BENCHMARK_COMMIT",
        "ONEVIEW_TEXT_BENCHMARK_COMMIT",
        "ONEVIEW_NATIVE_PRESENTATION_BENCHMARK_COMMIT",
        "ONEVIEW_PRESENTATION_PARITY_COMMIT",
        "ONEVIEW_PRESENTATION_PROFILE_COMMIT",
        "GITHUB_SHA",
    ]

    static var current: String {
        get throws {
            for key in environmentKeys {
                if let value = ProcessInfo.processInfo.environment[key], isRevision(value) {
                    return value.lowercased()
                }
            }
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["rev-parse", "HEAD"]
            process.standardOutput = pipe
            process.standardError = Pipe()
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let value = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                ?? ""
            guard process.terminationStatus == 0, isRevision(value) else {
                throw ReleasePerformanceReceiptIdentityError.invalidCommit
            }
            return value.lowercased()
        }
    }

    static func isRevision(_ value: String) -> Bool {
        (value.count == 40 || value.count == 64) && value.allSatisfy(\.isHexDigit)
    }
}

enum BenchmarkCorpusIdentity {
    static func hash(_ components: [String]) -> String {
        let canonical = components.sorted().map { component in
            "\(component.utf8.count):\(component)"
        }.joined(separator: "\n")
        return SHA256.hash(data: Data(canonical.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    static func hash(files: [URL]) throws -> String {
        try hash(files.map { url in
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let contentHash = SHA256.hash(data: data)
                .map { String(format: "%02x", $0) }
                .joined()
            return "\(url.lastPathComponent)|\(data.count)|\(contentHash)"
        })
    }
}
