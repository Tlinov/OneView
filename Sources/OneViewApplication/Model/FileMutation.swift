import Foundation
import OneView

/// The filesystem result together with the exact visible file that initiated it.
/// The target survives suspension and keeps the result bound to its initiating file.
struct FileMutationTarget {
    let asset: ImageAsset
    let browsingSessionID: UUID
    var entry: FileEntryIdentity?
    var pdfFingerprint: String?

    var sourceURL: URL {
        asset.url.standardizedFileURL
    }
}

enum FileMutation {
    case moved(FileMutationTarget, destinationURL: URL)
    case removed(FileMutationTarget)

    var target: FileMutationTarget {
        switch self {
        case let .moved(target, _), let .removed(target):
            target
        }
    }
}

/// The directory entry belongs to a mounted session. lstat identifies the link
/// itself, while the content fingerprint identifies the document it points to.
struct FileEntryIdentity: Equatable {
    private let device: dev_t
    private let inode: ino_t
    private let birthSeconds: Int
    private let birthNanos: Int
    private let modifiedSeconds: Int
    private let modifiedNanos: Int
    private let size: off_t
    let isLink: Bool

    init?(_ url: URL) {
        var value = stat()
        guard lstat(url.path, &value) == 0 else { return nil }
        device = value.st_dev
        inode = value.st_ino
        birthSeconds = value.st_birthtimespec.tv_sec
        birthNanos = value.st_birthtimespec.tv_nsec
        modifiedSeconds = value.st_mtimespec.tv_sec
        modifiedNanos = value.st_mtimespec.tv_nsec
        size = value.st_size
        isLink = value.st_mode & UInt16(S_IFMT) == UInt16(S_IFLNK)
    }

    @concurrent
    static func capture(_ url: URL) async -> Self? {
        Self(url)
    }
}

enum FileActionError: LocalizedError {
    case changed, unsaved
    var errorDescription: String? {
        switch self {
        case .changed: OneViewL10n.string("file.changed_before_action")
        case .unsaved: OneViewL10n.string("file.rename.save_failed")
        }
    }
}

extension ViewerModel {
    /// Check the mounted session again *inside* the coordinated operation.
    /// Only a proven replacement by a text save or a committed PDF refresh
    /// can rebind a regular file. Saving through a link never replaces the link.
    func verifyFileAction(_ target: FileMutationTarget) throws {
        let asset = target.asset
        guard target.browsingSessionID == browsingSessionID,
              let current = fileMutationTarget(for: asset),
              current.sourceURL == target.sourceURL,
              strandedDocument == nil,
              let expected = target.entry, current.entry == expected,
              current.pdfFingerprint == target.pdfFingerprint,
              let actual = FileEntryIdentity(target.sourceURL)
        else { throw FileActionError.changed }
        if case let .presented(_, .text(text)) = visibleFileState,
           text.document?.saveState != .saved { throw FileActionError.changed }
        if actual == expected { return }
        guard !actual.isLink, !expected.isLink, case let .presented(_, presentation) = visibleFileState
        else { throw FileActionError.changed }
        let fingerprint: String?
        switch presentation {
        case let .text(text):
            guard text.document?.url.standardizedFileURL == target.sourceURL else { throw FileActionError.changed }
            fingerprint = text.document?.sourceFingerprint
        case let .pdf(pdf):
            fingerprint = pdf.acceptedFileFingerprint
        default:
            throw FileActionError.changed
        }
        guard fingerprint == FileContentFingerprint.make(for: target.sourceURL) else { throw FileActionError.changed }
        acceptedEntries[asset.presentationSessionID] = actual
    }
}
