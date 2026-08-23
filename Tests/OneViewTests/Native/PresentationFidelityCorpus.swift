import CryptoKit
import Foundation

struct PresentationFidelityCorpus: Codable, Equatable {
    struct Family: Codable, Equatable {
        let id: String
        let axes: [Axis]
    }

    struct Axis: Codable, Equatable {
        let id: String
        let fixture: String
        let evidenceSelector: String
        let expectedContract: String
    }

    struct BinaryFixture: Codable, Equatable {
        let file: String
        let sha256: String
        let sourceIdentity: String
        let generator: String
        let generatorVersion: Int
        let license: String
        let licenseReceipt: String
        let licenseReceiptSHA256: String
    }

    let schemaVersion: Int
    let corpusVersion: String
    let runnerVersion: Int
    let binaryFixtures: [BinaryFixture]
    let families: [Family]

    let contentHash: String
    let sourceURL: URL

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case corpusVersion
        case runnerVersion
        case binaryFixtures
        case families
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        corpusVersion = try container.decode(String.self, forKey: .corpusVersion)
        runnerVersion = try container.decode(Int.self, forKey: .runnerVersion)
        binaryFixtures = try container.decode([BinaryFixture].self, forKey: .binaryFixtures)
        families = try container.decode([Family].self, forKey: .families)
        contentHash = ""
        sourceURL = URL(fileURLWithPath: "/")
    }

    init(
        schemaVersion: Int,
        corpusVersion: String,
        runnerVersion: Int,
        binaryFixtures: [BinaryFixture],
        families: [Family],
        contentHash: String,
        sourceURL: URL
    ) {
        self.schemaVersion = schemaVersion
        self.corpusVersion = corpusVersion
        self.runnerVersion = runnerVersion
        self.binaryFixtures = binaryFixtures
        self.families = families
        self.contentHash = contentHash
        self.sourceURL = sourceURL
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(corpusVersion, forKey: .corpusVersion)
        try container.encode(runnerVersion, forKey: .runnerVersion)
        try container.encode(binaryFixtures, forKey: .binaryFixtures)
        try container.encode(families, forKey: .families)
    }

    static func load(
        from url: URL = defaultURL,
        fixtureURL: (String) -> URL? = bundledFixtureURL
    ) throws -> Self {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        try validateJSONShape(data)
        let decoded = try JSONDecoder().decode(Self.self, from: data)
        let corpus = Self(
            schemaVersion: decoded.schemaVersion,
            corpusVersion: decoded.corpusVersion,
            runnerVersion: decoded.runnerVersion,
            binaryFixtures: decoded.binaryFixtures,
            families: decoded.families,
            contentHash: SHA256.hash(data: data).hexString,
            sourceURL: url.standardizedFileURL
        )
        try corpus.validate(fixtureURL: fixtureURL)
        return corpus
    }

    var evidenceSelectors: [String] {
        Array(Set(families.flatMap { $0.axes.map(\.evidenceSelector) })).sorted()
    }

    var axisKeys: [String] {
        families.flatMap { family in family.axes.map { "\(family.id).\($0.id)" } }.sorted()
    }

    func validate(fixtureURL: (String) -> URL? = bundledFixtureURL) throws {
        try validateHeader()
        try validateFamilies(fixtureURL: fixtureURL)
        try validateBinaryFixtures(fixtureURL: fixtureURL)
    }

    private func validateHeader() throws {
        guard schemaVersion == 1 else {
            throw PresentationFidelityCorpusError.schemaVersion(schemaVersion)
        }
        guard runnerVersion == 1 else {
            throw PresentationFidelityCorpusError.runnerVersion(runnerVersion)
        }
        let versionParts = corpusVersion.split(separator: ".")
        guard versionParts.count == 3,
              versionParts.allSatisfy({ Int($0) != nil })
        else { throw PresentationFidelityCorpusError.corpusVersion(corpusVersion) }
        guard Self.isSHA256(contentHash) else {
            throw PresentationFidelityCorpusError.contentHash
        }
    }

    private func validateFamilies(fixtureURL: (String) -> URL?) throws {
        let familyIDs = families.map(\.id)
        guard Set(familyIDs) == Set(Self.requiredAxes.keys),
              Set(familyIDs).count == familyIDs.count
        else { throw PresentationFidelityCorpusError.familySet }

        for family in families {
            let axisIDs = family.axes.map(\.id)
            guard Set(axisIDs) == Self.requiredAxes[family.id],
                  Set(axisIDs).count == axisIDs.count
            else { throw PresentationFidelityCorpusError.axisSet(family.id) }
            for axis in family.axes {
                let key = "\(family.id).\(axis.id)"
                guard Self.isIdentifier(axis.id),
                      Self.isSelector(axis.evidenceSelector)
                else { throw PresentationFidelityCorpusError.selector(key) }
                guard axis.expectedContract.count >= 24,
                      axis.expectedContract.last == "."
                else { throw PresentationFidelityCorpusError.contract(key) }
                try Self.validateFixture(axis.fixture, key: key, fixtureURL: fixtureURL)
            }
        }
    }

    private func validateBinaryFixtures(fixtureURL: (String) -> URL?) throws {
        let referencedFixtures = Set(families.flatMap { family in
            family.axes.compactMap { Self.bundleFixtureName($0.fixture) }
        })
        let fixtureNames = binaryFixtures.map(\.file)
        guard Set(fixtureNames) == referencedFixtures,
              Set(fixtureNames).count == fixtureNames.count
        else { throw PresentationFidelityCorpusError.binaryFixtureSet }
        for fixture in binaryFixtures {
            guard Self.isFixtureIdentity(fixture.file),
                  Self.isSHA256(fixture.sha256),
                  fixture.sourceIdentity.count >= 24,
                  fixture.generator == "scripts/generate-presentation-fidelity-fixtures.sh",
                  fixture.generatorVersion == 1,
                  fixture.license == "CC0-1.0",
                  fixture.licenseReceipt == "Benchmarks/PresentationFidelityFixtures.LICENSE",
                  Self.isSHA256(fixture.licenseReceiptSHA256),
                  let licenseURL = repositoryFileURL(fixture.licenseReceipt),
                  let url = fixtureURL(fixture.file)
            else { throw PresentationFidelityCorpusError.binaryFixture(fixture.file) }
            let licenseData = try Data(contentsOf: licenseURL, options: .mappedIfSafe)
            guard SHA256.hash(data: licenseData).hexString == fixture.licenseReceiptSHA256 else {
                throw PresentationFidelityCorpusError.licenseReceipt(fixture.file)
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard SHA256.hash(data: data).hexString == fixture.sha256 else {
                throw PresentationFidelityCorpusError.fixtureHash(fixture.file)
            }
        }
    }

    static var defaultURL: URL {
        if let value = ProcessInfo.processInfo.environment["ONEVIEW_FIDELITY_CORPUS"] {
            return URL(fileURLWithPath: value)
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Benchmarks/PresentationFidelityCorpus.json")
    }

    private static let requiredAxes: [String: Set<String>] = [
        "raster": [
            "sdr", "display-p3", "hdr-gain-map", "pq", "hlg", "transparency",
            "exif-orientation", "display-scale-1x-2x", "large-100mp", "gif-timing",
            "apng-timing", "webp-timing", "avif-timing",
        ],
        "pdf": [
            "selectable-text", "vector-1600-percent", "links", "rotation", "annotations",
            "password-protection", "mixed-page-sizes",
        ],
        "svg": [
            "gradients", "filters", "masks", "text", "embedded-fonts", "css-animation",
            "smil", "relative-resources", "transparent-background", "scripted-svg",
            "viewbox-without-size", "nested-svg", "reference-1x-2x-4x",
        ],
        "video": [
            "sdr", "hdr", "variable-frame-rate", "rotation", "subtitles", "audio-sync",
            "first-frame-readiness",
        ],
        "text": [
            "utf8", "utf16", "cp1251", "markdown-widgets", "mermaid", "ime",
            "large-files", "external-mutation",
        ],
    ]

    private static func validateFixture(
        _ fixture: String,
        key: String,
        fixtureURL: (String) -> URL?
    ) throws {
        for prefix in ["generated:", "embedded:"] where fixture.hasPrefix(prefix) {
            let identity = String(fixture.dropFirst(prefix.count))
            guard isFixtureIdentity(identity) else {
                throw PresentationFidelityCorpusError.fixture(key)
            }
            return
        }
        guard fixture.hasPrefix("bundle:"),
              let separator = fixture.lastIndex(of: "#")
        else { throw PresentationFidelityCorpusError.fixture(key) }
        let nameStart = fixture.index(fixture.startIndex, offsetBy: "bundle:".count)
        let name = String(fixture[nameStart ..< separator])
        let hash = String(fixture[fixture.index(after: separator)...]).lowercased()
        guard isFixtureIdentity(name), isSHA256(hash), let url = fixtureURL(name) else {
            throw PresentationFidelityCorpusError.fixture(key)
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard SHA256.hash(data: data).hexString == hash else {
            throw PresentationFidelityCorpusError.fixtureHash(key)
        }
    }

    private static func bundleFixtureName(_ fixture: String) -> String? {
        guard fixture.hasPrefix("bundle:"), let separator = fixture.lastIndex(of: "#") else {
            return nil
        }
        let nameStart = fixture.index(fixture.startIndex, offsetBy: "bundle:".count)
        return String(fixture[nameStart ..< separator])
    }

    private static func validateJSONShape(_ data: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(root.keys) == [
                  "schemaVersion", "corpusVersion", "runnerVersion", "binaryFixtures", "families",
              ],
              let binaryFixtures = root["binaryFixtures"] as? [[String: Any]],
              let families = root["families"] as? [[String: Any]]
        else { throw PresentationFidelityCorpusError.shape }
        for fixture in binaryFixtures where Set(fixture.keys) != [
            "file", "sha256", "sourceIdentity", "generator", "generatorVersion", "license",
            "licenseReceipt", "licenseReceiptSHA256",
        ] {
            throw PresentationFidelityCorpusError.shape
        }
        for family in families {
            guard Set(family.keys) == ["id", "axes"],
                  let axes = family["axes"] as? [[String: Any]]
            else { throw PresentationFidelityCorpusError.shape }
            for axis in axes where Set(axis.keys) != [
                "id", "fixture", "evidenceSelector", "expectedContract",
            ] {
                throw PresentationFidelityCorpusError.shape
            }
        }
    }

    private static func bundledFixtureURL(_ name: String) -> URL? {
        Bundle.module.url(
            forResource: URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent,
            withExtension: URL(fileURLWithPath: name).pathExtension,
            subdirectory: "Fixtures"
        )
    }

    private func repositoryFileURL(_ path: String) -> URL? {
        let repositoryRoot = sourceURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = repositoryRoot
            .appendingPathComponent(path)
        return FileManager.default.isReadableFile(atPath: url.path) ? url : nil
    }

    private static func isIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { $0.isLowercase || $0.isNumber || $0 == "-" }
    }

    private static func isSelector(_ value: String) -> Bool {
        guard !value.isEmpty, value.contains("Tests") else { return false }
        return value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" }
    }

    private static func isFixtureIdentity(_ value: String) -> Bool {
        !value.isEmpty && !value.contains("..") && value.allSatisfy {
            $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." || $0 == "_"
        }
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy(\.isHexDigit)
    }
}

enum PresentationFidelityCorpusError: Error, Equatable {
    case shape
    case schemaVersion(Int)
    case runnerVersion(Int)
    case corpusVersion(String)
    case contentHash
    case familySet
    case axisSet(String)
    case selector(String)
    case contract(String)
    case fixture(String)
    case fixtureHash(String)
    case binaryFixtureSet
    case binaryFixture(String)
    case licenseReceipt(String)
}

private extension Digest {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
