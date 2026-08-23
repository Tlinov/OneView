#!/usr/bin/env swift

import AppKit
import Foundation

private enum ReplacerError: LocalizedError {
    case usage
    case applicationStillRunning(String)

    var errorDescription: String? {
        switch self {
        case .usage:
            "usage: atomic-app-replacer.swift terminate BUNDLE_ID | replace STAGING DESTINATION BACKUP_NAME | restore BACKUP DESTINATION | --self-test"
        case let .applicationStillRunning(identifier):
            "Application \(identifier) did not finish before installation."
        }
    }
}

private func terminate(bundleIdentifier: String) throws {
    let applications = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
    applications.forEach { _ = $0.terminate() }
    let deadline = Date().addingTimeInterval(8)
    while Date() < deadline,
          NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
          .contains(where: { !$0.isTerminated })
    {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty else {
        throw ReplacerError.applicationStillRunning(bundleIdentifier)
    }
}

private func replace(staging: URL, destination: URL, backupName: String) throws -> URL? {
    let fileManager = FileManager.default
    if fileManager.fileExists(atPath: destination.path) {
        _ = try fileManager.replaceItemAt(
            destination,
            withItemAt: staging,
            backupItemName: backupName,
            options: .withoutDeletingBackupItem
        )
        let backup = destination.deletingLastPathComponent()
            .appendingPathComponent(backupName, isDirectory: true)
        guard fileManager.fileExists(atPath: backup.path) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return backup
    }
    try fileManager.moveItem(at: staging, to: destination)
    return nil
}

private func restore(backup: URL, destination: URL) throws {
    let fileManager = FileManager.default
    if fileManager.fileExists(atPath: destination.path) {
        _ = try fileManager.replaceItemAt(destination, withItemAt: backup)
    } else {
        try fileManager.moveItem(at: backup, to: destination)
    }
}

private func selfTest() throws {
    let fileManager = FileManager.default
    let root = fileManager.temporaryDirectory
        .appendingPathComponent("oneview-atomic-replacer-\(UUID().uuidString)", isDirectory: true)
    defer { try? fileManager.removeItem(at: root) }
    try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
    let destination = root.appendingPathComponent("OneView.app", isDirectory: true)
    let staging = root.appendingPathComponent("OneView.app.installing", isDirectory: true)
    try createFixtureApp(at: destination, marker: "old")
    try createFixtureApp(at: staging, marker: "new")

    let backup = try replace(staging: staging, destination: destination, backupName: "OneView.backup")
    guard let backup else { throw CocoaError(.fileWriteUnknown) }
    guard try String(contentsOf: destination.appendingPathComponent("marker"), encoding: .utf8) == "new",
          try String(contentsOf: backup.appendingPathComponent("marker"), encoding: .utf8) == "old"
    else { throw CocoaError(.fileWriteUnknown) }
    try restore(backup: backup, destination: destination)
    guard try String(contentsOf: destination.appendingPathComponent("marker"), encoding: .utf8) == "old" else {
        throw CocoaError(.fileWriteUnknown)
    }

    let successfulStaging = root.appendingPathComponent("OneView.success.app", isDirectory: true)
    try createFixtureApp(at: successfulStaging, marker: "verified")
    let successfulBackup = try replace(
        staging: successfulStaging,
        destination: destination,
        backupName: "OneView.success.backup"
    )
    guard let successfulBackup,
          try String(contentsOf: destination.appendingPathComponent("marker"), encoding: .utf8) == "verified"
    else { throw CocoaError(.fileWriteUnknown) }
    try fileManager.removeItem(at: successfulBackup)
    guard !fileManager.fileExists(atPath: successfulBackup.path) else {
        throw CocoaError(.fileWriteUnknown)
    }
    print("Atomic app replacement self-test passed")
}

private func createFixtureApp(at url: URL, marker: String) throws {
    let contents = url.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let plist: [String: Any] = [
        "CFBundleIdentifier": "com.oneview.fixture",
        "CFBundlePackageType": "APPL",
        "CFBundleVersion": "1",
    ]
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
    try Data(marker.utf8).write(to: url.appendingPathComponent("marker"))
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments == ["--self-test"] {
        try selfTest()
    } else if arguments.count == 2, arguments[0] == "terminate" {
        try terminate(bundleIdentifier: arguments[1])
    } else if arguments.count == 4, arguments[0] == "replace" {
        let backup = try replace(
            staging: URL(fileURLWithPath: arguments[1]),
            destination: URL(fileURLWithPath: arguments[2]),
            backupName: arguments[3]
        )
        if let backup { print(backup.path) }
    } else if arguments.count == 3, arguments[0] == "restore" {
        try restore(
            backup: URL(fileURLWithPath: arguments[1]),
            destination: URL(fileURLWithPath: arguments[2])
        )
    } else {
        throw ReplacerError.usage
    }
} catch {
    let diagnostic = error as NSError
    FileHandle.standardError.write(Data(
        "\(diagnostic.localizedDescription) [\(diagnostic.domain):\(diagnostic.code)]\n".utf8
    ))
    exit(EXIT_FAILURE)
}
