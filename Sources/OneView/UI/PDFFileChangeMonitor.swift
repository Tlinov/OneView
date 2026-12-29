import Darwin
import Dispatch
import Foundation

/// Zero-polling kernel (`EVFILT_VNODE`) observer for an open PDF file and its
/// parent directory. Watching both descriptors catches in-place streaming writes
/// (`pdflatex`, `xelatex`) as well as temp-file atomic `rename()` replacements
/// (`latexmk`, `tectonic`, `typst`) with zero idle CPU wakeups.
@MainActor
final class PDFFileChangeMonitor {
    private var targetURL: URL
    private let settleDelay: Duration
    private let onCandidateChange: @MainActor () -> Void

    private var fileSource: DispatchSourceFileSystemObject?
    private var directorySource: DispatchSourceFileSystemObject?
    private var watchedFileIdentity: WatchedNodeIdentity?
    private var watchedDirectoryURL: URL?
    private var settleDeadline: ContinuousClock.Instant?
    private var settleTask: Task<Void, Never>?
    private var isInvalidated = false

    init(
        url: URL,
        settleDelay: Duration = .milliseconds(120),
        onCandidateChange: @escaping @MainActor () -> Void
    ) {
        targetURL = url.standardizedFileURL
        self.settleDelay = settleDelay
        self.onCandidateChange = onCandidateChange
        installDirectoryWatchIfNeeded()
        rebindFileWatchIfNeeded()
    }

    func retarget(to url: URL) {
        guard !isInvalidated else { return }
        let standardized = url.standardizedFileURL
        guard standardized != targetURL else { return }
        targetURL = standardized
        installDirectoryWatchIfNeeded()
        rebindFileWatchIfNeeded()
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        settleDeadline = nil
        settleTask?.cancel()
        settleTask = nil
        cancelFileWatch()
        cancelDirectoryWatch()
    }

    private func installDirectoryWatchIfNeeded() {
        let directoryURL = targetURL.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL
        guard watchedDirectoryURL != directoryURL || directorySource == nil else { return }
        cancelDirectoryWatch()

        let descriptor = Darwin.open(directoryURL.path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        watchedDirectoryURL = directoryURL

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .delete, .revoke],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.handleDirectoryEvent()
            }
        }
        source.setCancelHandler {
            Darwin.close(descriptor)
        }
        directorySource = source
        source.resume()
    }

    private func rebindFileWatchIfNeeded() {
        let resolvedPath = targetURL.resolvingSymlinksInPath().path
        let currentIdentity = WatchedNodeIdentity.read(path: resolvedPath)
        if currentIdentity == watchedFileIdentity, fileSource != nil {
            return
        }
        cancelFileWatch()
        guard currentIdentity != nil else { return }

        let descriptor = Darwin.open(resolvedPath, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        watchedFileIdentity = WatchedNodeIdentity.read(fileDescriptor: descriptor)

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .extend, .attrib, .delete, .rename, .revoke],
            queue: .main
        )
        source.setEventHandler { [weak self, weak source] in
            let flags = source?.data ?? []
            MainActor.assumeIsolated {
                self?.handleFileEvent(flags)
            }
        }
        source.setCancelHandler {
            Darwin.close(descriptor)
        }
        fileSource = source
        source.resume()
    }

    private func handleDirectoryEvent() {
        guard !isInvalidated else { return }
        let previous = watchedFileIdentity
        rebindFileWatchIfNeeded()
        // Directory writes include every sibling. Only a change of the
        // watched node matters here. In-place writes arrive on fileSource.
        guard watchedFileIdentity != previous else { return }
        scheduleSettleNotification()
    }

    private func handleFileEvent(_ flags: DispatchSource.FileSystemEvent) {
        guard !isInvalidated else { return }
        if !flags.isDisjoint(with: [.delete, .rename, .revoke]) {
            cancelFileWatch()
            rebindFileWatchIfNeeded()
        }
        scheduleSettleNotification()
    }

    private func scheduleSettleNotification() {
        let now = ContinuousClock.now
        settleDeadline = now.advanced(by: settleDelay)
        guard settleTask == nil else { return }
        let latest = now.advanced(by: settleDelay * 4)
        settleTask = Task { @MainActor [weak self] in
            while let self, !isInvalidated, let quiet = settleDeadline {
                let deadline = min(quiet, latest)
                if ContinuousClock.now >= deadline { break }
                do {
                    try await Task.sleep(until: deadline, clock: .continuous)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
            }
            guard let self, !Task.isCancelled, !isInvalidated else { return }
            settleDeadline = nil
            settleTask = nil
            rebindFileWatchIfNeeded()
            onCandidateChange()
        }
    }

    private func cancelFileWatch() {
        watchedFileIdentity = nil
        fileSource?.cancel()
        fileSource = nil
    }

    private func cancelDirectoryWatch() {
        watchedDirectoryURL = nil
        directorySource?.cancel()
        directorySource = nil
    }
}

private struct WatchedNodeIdentity: Equatable {
    let device: UInt64
    let inode: UInt64

    static func read(path: String) -> Self? {
        var value = stat()
        guard stat(path, &value) == 0 else { return nil }
        return Self(device: UInt64(value.st_dev), inode: UInt64(value.st_ino))
    }

    static func read(fileDescriptor: Int32) -> Self? {
        var value = stat()
        guard Darwin.fstat(fileDescriptor, &value) == 0 else { return nil }
        return Self(device: UInt64(value.st_dev), inode: UInt64(value.st_ino))
    }
}
