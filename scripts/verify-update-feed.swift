#!/usr/bin/env swift

import CryptoKit
import Foundation

private final class AppcastParser: NSObject, XMLParserDelegate {
    struct Item {
        let version: String
        let shortVersion: String
        let enclosure: [String: String]
        let releaseNotes: [String: String]?
    }

    var currentElement = ""
    var text = ""
    var items: [Item] = []
    private var version: String?
    private var shortVersion: String?
    private var enclosure: [String: String]?
    private var releaseNotes: [String: String]?
    private var pendingReleaseNotesAttributes: [String: String]?

    func parser(_: XMLParser, didStartElement elementName: String, namespaceURI _: String?, qualifiedName _: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName
        text = ""
        if elementName == "item" {
            version = nil
            shortVersion = nil
            enclosure = nil
            releaseNotes = nil
        }
        if elementName == "enclosure" { enclosure = attributeDict }
        if elementName == "sparkle:releaseNotesLink" || elementName == "releaseNotesLink" {
            pendingReleaseNotesAttributes = attributeDict
        }
    }

    func parser(_: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_: XMLParser, didEndElement elementName: String, namespaceURI _: String?, qualifiedName _: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if elementName == "sparkle:version" || elementName == "version" { version = value }
        if elementName == "sparkle:shortVersionString" || elementName == "shortVersionString" {
            shortVersion = value
        }
        if elementName == "sparkle:releaseNotesLink" || elementName == "releaseNotesLink" {
            var attributes = pendingReleaseNotesAttributes ?? [:]
            attributes["url"] = value
            releaseNotes = attributes
            pendingReleaseNotesAttributes = nil
        }
        if elementName == "item", let version, let shortVersion, let enclosure {
            items.append(Item(
                version: version,
                shortVersion: shortVersion,
                enclosure: enclosure,
                releaseNotes: releaseNotes
            ))
        }
        currentElement = ""
        text = ""
    }
}

private enum VerificationError: LocalizedError {
    case usage
    case invalidFeed(String)
    case selfTestAcceptedInvalidUpdate(String)

    var errorDescription: String? {
        switch self {
        case .usage:
            "usage: verify-update-feed.swift APPCAST ARCHIVE CANDIDATE_APP [--predecessor APP] [--release-notes FILE]"
        case let .invalidFeed(reason):
            "Invalid Sparkle update: \(reason)"
        case let .selfTestAcceptedInvalidUpdate(label):
            "Sparkle verifier accepted an invalid update: \(label)"
        }
    }
}

private func expectVerificationFailure(
    _ label: String,
    operation: () throws -> Void
) throws {
    do {
        try operation()
    } catch {
        return
    }
    throw VerificationError.selfTestAcceptedInvalidUpdate(label)
}

private func plist(at app: URL) throws -> [String: Any] {
    let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
    guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
        throw VerificationError.invalidFeed("app Info.plist is unreadable")
    }
    return plist
}

private func verifiedAppcastContent(
    _ appcastData: Data,
    publicKey: Curve25519.Signing.PublicKey
) throws -> Data {
    let prefix = Data("<!-- sparkle-signatures:\n".utf8)
    let suffix = Data("-->".utf8)
    guard let prefixRange = appcastData.range(of: prefix, options: .backwards),
          let suffixRange = appcastData.range(
              of: suffix,
              in: prefixRange.upperBound ..< appcastData.endIndex
          ),
          let signingBlock = String(
              data: appcastData[prefixRange.upperBound ..< suffixRange.lowerBound],
              encoding: .utf8
          )
    else { throw VerificationError.invalidFeed("appcast signature is missing") }

    var encodedSignature: String?
    var declaredLength: Int?
    for line in signingBlock.split(whereSeparator: \.isNewline) {
        let value = String(line)
        if value.hasPrefix("edSignature:") {
            encodedSignature = String(value.dropFirst("edSignature:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else if value.hasPrefix("length:") {
            declaredLength = Int(String(value.dropFirst("length:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
    let content = Data(appcastData[..<prefixRange.lowerBound])
    guard declaredLength == content.count,
          let encodedSignature,
          let signature = Data(base64Encoded: encodedSignature),
          publicKey.isValidSignature(signature, for: content)
    else { throw VerificationError.invalidFeed("appcast EdDSA signature is invalid") }
    return content
}

private struct VerificationInputs {
    let appcast: URL
    let archive: URL
    let candidate: URL
    let predecessor: URL?
    let releaseNotes: URL?

    init(arguments: [String]) throws {
        guard arguments.count >= 3 else { throw VerificationError.usage }
        appcast = URL(fileURLWithPath: arguments[0])
        archive = URL(fileURLWithPath: arguments[1])
        candidate = URL(fileURLWithPath: arguments[2])
        var predecessor: URL?
        var releaseNotes: URL?
        var index = 3
        while index < arguments.count {
            guard index + 1 < arguments.count else { throw VerificationError.usage }
            let value = URL(fileURLWithPath: arguments[index + 1])
            switch arguments[index] {
            case "--predecessor":
                guard predecessor == nil else { throw VerificationError.usage }
                predecessor = value
            case "--release-notes":
                guard releaseNotes == nil else { throw VerificationError.usage }
                releaseNotes = value
            default:
                throw VerificationError.usage
            }
            index += 2
        }
        self.predecessor = predecessor
        self.releaseNotes = releaseNotes
    }
}

private func verify(arguments: [String]) throws {
    let inputs = try VerificationInputs(arguments: arguments)
    let candidate = try plist(at: inputs.candidate)
    guard let encodedPublicKey = candidate["SUPublicEDKey"] as? String,
          let publicKeyData = Data(base64Encoded: encodedPublicKey)
    else { throw VerificationError.invalidFeed("EdDSA public key is missing") }
    let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: publicKeyData)
    let rawAppcastData = try Data(contentsOf: inputs.appcast, options: .mappedIfSafe)
    let requiresSignedFeed = candidate["SURequireSignedFeed"] as? Bool == true
    let appcastData = if requiresSignedFeed {
        try verifiedAppcastContent(rawAppcastData, publicKey: publicKey)
    } else {
        rawAppcastData
    }
    let parserDelegate = AppcastParser()
    let parser = XMLParser(data: appcastData)
    parser.delegate = parserDelegate
    guard parser.parse() else {
        throw VerificationError.invalidFeed(parser.parserError?.localizedDescription ?? "appcast has no enclosure")
    }

    let build = candidate["CFBundleVersion"] as? String
    let shortVersion = candidate["CFBundleShortVersionString"] as? String
    guard let item = parserDelegate.items.first(where: { $0.version == build }),
          item.shortVersion == shortVersion
    else {
        throw VerificationError.invalidFeed("feed version does not match the candidate bundle")
    }
    let enclosure = item.enclosure
    guard let url = enclosure["url"], URL(string: url)?.scheme == "https" else {
        throw VerificationError.invalidFeed("enclosure URL is not HTTPS")
    }
    let archiveData = try Data(contentsOf: inputs.archive, options: .mappedIfSafe)
    guard Int(enclosure["length"] ?? "") == archiveData.count else {
        throw VerificationError.invalidFeed("enclosure length does not match the archive")
    }
    guard let encodedSignature = enclosure["sparkle:edSignature"] ?? enclosure["edSignature"],
          let signature = Data(base64Encoded: encodedSignature),
          !publicKeyData.isEmpty
    else { throw VerificationError.invalidFeed("EdDSA material is missing") }
    guard publicKey.isValidSignature(signature, for: archiveData) else {
        throw VerificationError.invalidFeed("archive EdDSA signature is invalid")
    }

    if requiresSignedFeed {
        guard candidate["SUVerifyUpdateBeforeExtraction"] as? Bool == true else {
            throw VerificationError.invalidFeed("signed feed requires pre-extraction verification")
        }
        guard let releaseNotesURL = inputs.releaseNotes,
              let releaseNotes = item.releaseNotes,
              let releaseNotesLink = releaseNotes["url"],
              URL(string: releaseNotesLink)?.scheme == "https",
              let encodedNotesSignature = releaseNotes["sparkle:edSignature"]
              ?? releaseNotes["edSignature"],
              let notesSignature = Data(base64Encoded: encodedNotesSignature),
              let expectedNotesLength = Int(
                  releaseNotes["sparkle:length"] ?? releaseNotes["length"] ?? ""
              )
        else { throw VerificationError.invalidFeed("signed release notes are missing") }
        let notesData = try Data(contentsOf: releaseNotesURL, options: .mappedIfSafe)
        guard notesData.count == expectedNotesLength,
              publicKey.isValidSignature(notesSignature, for: notesData)
        else { throw VerificationError.invalidFeed("release notes EdDSA signature is invalid") }
    }

    if let predecessorURL = inputs.predecessor {
        let predecessor = try plist(at: predecessorURL)
        guard predecessor["CFBundleIdentifier"] as? String == candidate["CFBundleIdentifier"] as? String,
              let predecessorBuild = Int(predecessor["CFBundleVersion"] as? String ?? ""),
              let candidateBuild = Int(build ?? ""),
              predecessorBuild < candidateBuild
        else { throw VerificationError.invalidFeed("candidate is not an upgrade from the predecessor") }
    }
    print("Sparkle feed and EdDSA update artifacts verified")
}

private func writeFixtureApp(
    _ url: URL,
    version: String,
    build: String,
    publicKey: Data,
    requiresSignedFeed: Bool = false
) throws {
    let contents = url.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    var info: [String: Any] = [
        "CFBundleIdentifier": "com.oneview.fixture",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
        "SUPublicEDKey": publicKey.base64EncodedString(),
    ]
    if requiresSignedFeed {
        info["SURequireSignedFeed"] = true
        info["SUVerifyUpdateBeforeExtraction"] = true
    }
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"), options: .atomic)
}

private func selfTest() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("oneview-update-feed-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let archive = root.appendingPathComponent("OneView.zip")
    let archiveData = Data("signed OneView archive".utf8)
    try archiveData.write(to: archive)
    let privateKey = Curve25519.Signing.PrivateKey()
    let signature = try privateKey.signature(for: archiveData).base64EncodedString()
    let notes = root.appendingPathComponent("release-notes.md")
    let notesData = Data("OneView fixture release notes".utf8)
    try notesData.write(to: notes)
    let notesSignature = try privateKey.signature(for: notesData).base64EncodedString()
    let candidate = root.appendingPathComponent("candidate.app", isDirectory: true)
    let predecessor = root.appendingPathComponent("predecessor.app", isDirectory: true)
    try writeFixtureApp(
        candidate,
        version: "1.0.0",
        build: "2",
        publicKey: privateKey.publicKey.rawRepresentation,
        requiresSignedFeed: true
    )
    try writeFixtureApp(predecessor, version: "0.9.0", build: "1", publicKey: privateKey.publicKey.rawRepresentation)
    let appcast = root.appendingPathComponent("appcast.xml")
    let xml = """
    <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
    <channel><item><sparkle:version>2</sparkle:version><sparkle:shortVersionString>1.0.0</sparkle:shortVersionString>
    <sparkle:releaseNotesLink sparkle:length="\(notesData.count)" sparkle:edSignature="\(notesSignature)">https://example.test/release-notes.md</sparkle:releaseNotesLink>
    <enclosure url="https://example.test/OneView.zip" length="\(archiveData.count)" sparkle:edSignature="\(signature)" />
    </item></channel></rss>
    """
    let appcastContent = Data(xml.utf8)
    let appcastSignature = try privateKey.signature(for: appcastContent)
        .base64EncodedString()
    let signingBlock = """
    <!-- sparkle-signatures:
    edSignature: \(appcastSignature)
    length: \(appcastContent.count)
    -->

    """
    var signedAppcast = appcastContent
    signedAppcast.append(Data(signingBlock.utf8))
    try signedAppcast.write(to: appcast)
    let arguments = [
        appcast.path,
        archive.path,
        candidate.path,
        "--predecessor",
        predecessor.path,
        "--release-notes",
        notes.path,
    ]
    try verify(arguments: arguments)

    var corruptedAppcast = signedAppcast
    corruptedAppcast[corruptedAppcast.startIndex] ^= 1
    try corruptedAppcast.write(to: appcast)
    try expectVerificationFailure("corrupted appcast") {
        try verify(arguments: arguments)
    }
    try signedAppcast.write(to: appcast)

    try Data("corrupted notes".utf8).write(to: notes)
    try expectVerificationFailure("corrupted release notes") {
        try verify(arguments: arguments)
    }
    try notesData.write(to: notes)

    try Data("corrupted".utf8).write(to: archive)
    try expectVerificationFailure("corrupted archive") {
        try verify(arguments: arguments)
    }

    try archiveData.write(to: archive)
    let foreignKey = Curve25519.Signing.PrivateKey()
    try writeFixtureApp(
        candidate,
        version: "1.0.0",
        build: "2",
        publicKey: foreignKey.publicKey.rawRepresentation,
        requiresSignedFeed: true
    )
    try expectVerificationFailure("foreign EdDSA key") {
        try verify(arguments: arguments)
    }

    try writeFixtureApp(
        candidate,
        version: "1.0.0",
        build: "2",
        publicKey: privateKey.publicKey.rawRepresentation,
        requiresSignedFeed: true
    )
    try writeFixtureApp(
        predecessor,
        version: "1.1.0",
        build: "3",
        publicKey: privateKey.publicKey.rawRepresentation
    )
    try expectVerificationFailure("downgrade") {
        try verify(arguments: arguments)
    }

    print("Sparkle update verifier self-test passed")
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments == ["--self-test"] {
        try selfTest()
    } else {
        try verify(arguments: arguments)
    }
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(EXIT_FAILURE)
}
