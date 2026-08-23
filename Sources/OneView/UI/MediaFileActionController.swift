import AppKit

protocol MediaFileManaging: AnyObject {
    func fileExists(atPath path: String) -> Bool
    func moveItem(at sourceURL: URL, to destinationURL: URL) throws
    func trashItem(at url: URL, resultingItemURL outResultingURL: AutoreleasingUnsafeMutablePointer<NSURL?>?) throws
}

extension FileManager: MediaFileManaging {}

protocol OneViewPasteboardWriting: AnyObject {
    @discardableResult
    func clearContents() -> Int
    @discardableResult
    func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool
    @discardableResult
    func setData(_ data: Data?, forType dataType: NSPasteboard.PasteboardType) -> Bool
    @discardableResult
    func setString(_ string: String, forType dataType: NSPasteboard.PasteboardType) -> Bool
}

extension NSPasteboard: OneViewPasteboardWriting {}

struct MediaFileApplication: Identifiable, Equatable {
    let url: URL
    let name: String

    var id: URL {
        url
    }
}

struct MediaFileOpenOptions {
    let applications: [MediaFileApplication]
    let preferredApplication: MediaFileApplication?
}

@MainActor
final class MediaFileActionController {
    static let shared = MediaFileActionController()

    static let cutPasteboardType = NSPasteboard.PasteboardType("com.oneview.file-operation")
    static let preferredDropEffectType = NSPasteboard.PasteboardType(
        "com.apple.pasteboard.preferred-drop-effect"
    )

    private let workspace: any ExternalReferenceWorkspace
    private let fileManager: any MediaFileManaging
    private let pasteboard: any OneViewPasteboardWriting

    init(
        workspace: any ExternalReferenceWorkspace = NSWorkspace.shared,
        fileManager: any MediaFileManaging = FileManager.default,
        pasteboard: any OneViewPasteboardWriting = NSPasteboard.general
    ) {
        self.workspace = workspace
        self.fileManager = fileManager
        self.pasteboard = pasteboard
    }

    func openOptions(for asset: ImageAsset) -> MediaFileOpenOptions {
        var seenBundleIdentifiers = Set<String>()
        let applications = workspace.applicationURLs(for: asset.url)
            .filter { !Self.isOneView($0) }
            .compactMap { applicationURL -> MediaFileApplication? in
                let bundle = Bundle(url: applicationURL)
                let identity = bundle?.bundleIdentifier ?? applicationURL.standardizedFileURL.path
                guard seenBundleIdentifiers.insert(identity).inserted else { return nil }
                let name = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                    ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
                    ?? applicationURL.deletingPathExtension().lastPathComponent
                return MediaFileApplication(url: applicationURL, name: name)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let defaultURL = workspace.defaultApplicationURL(for: asset.url)?
            .standardizedFileURL
        let preferred = applications.first {
            $0.url.standardizedFileURL == defaultURL
        } ?? applications.first
        return MediaFileOpenOptions(
            applications: applications,
            preferredApplication: preferred
        )
    }

    @discardableResult
    func open(_ asset: ImageAsset, using options: MediaFileOpenOptions) -> Bool {
        guard let application = options.preferredApplication else { return false }
        open(asset, with: application)
        return true
    }

    func open(_ asset: ImageAsset, with application: MediaFileApplication) {
        workspace.openReference(asset.url, withApplicationAt: application.url)
    }

    func reveal(_ asset: ImageAsset) {
        workspace.revealReference(asset.url)
    }

    func copy(_ asset: ImageAsset) {
        write(asset.url, operation: nil)
    }

    func cut(_ asset: ImageAsset) {
        write(asset.url, operation: "cut")
        pasteboard.setData(
            Data([2, 0, 0, 0]),
            forType: Self.preferredDropEffectType
        )
    }

    func copyPath(_ asset: ImageAsset) {
        pasteboard.clearContents()
        pasteboard.setString(asset.url.path, forType: .string)
    }

    func requestRename(_ asset: ImageAsset, viewer: ViewerModel) {
        guard viewer.canManageFile(asset), let fileName = renamedFileName(for: asset) else { return }
        rename(asset, to: fileName, viewer: viewer)
    }

    func rename(_ asset: ImageAsset, to fileName: String, viewer: ViewerModel) {
        guard let destinationURL = Self.destinationURL(for: asset, fileName: fileName) else {
            presentError(
                title: OneViewL10n.string("file.rename.invalid_title"),
                message: OneViewL10n.string("file.rename.invalid_name")
            )
            return
        }
        guard destinationURL != asset.url.standardizedFileURL else { return }
        guard !fileManager.fileExists(atPath: destinationURL.path) else {
            presentError(
                title: OneViewL10n.string("file.rename.invalid_title"),
                message: OneViewL10n.string("file.rename.exists")
            )
            return
        }

        Task { [weak self, weak viewer] in
            guard let self, let viewer else { return }
            guard await viewer.prepareForFileMutation(asset) else {
                presentError(
                    title: OneViewL10n.string("file.rename.invalid_title"),
                    message: OneViewL10n.string("file.rename.save_failed")
                )
                return
            }
            do {
                try fileManager.moveItem(at: asset.url, to: destinationURL)
                viewer.acceptMovedFile(asset, to: destinationURL)
            } catch {
                presentError(
                    title: OneViewL10n.string("file.rename.invalid_title"),
                    message: error.localizedDescription
                )
            }
        }
    }

    func moveToTrash(_ asset: ImageAsset, viewer: ViewerModel) {
        guard viewer.canManageFile(asset) else { return }
        Task { [weak self, weak viewer] in
            guard let self, let viewer else { return }
            guard await viewer.prepareForFileMutation(asset) else {
                presentError(
                    title: OneViewL10n.string("file.trash.failed_title"),
                    message: OneViewL10n.string("file.rename.save_failed")
                )
                return
            }
            do {
                try fileManager.trashItem(at: asset.url, resultingItemURL: nil)
                viewer.acceptRemovedFile(asset)
            } catch {
                presentError(
                    title: OneViewL10n.string("file.trash.failed_title"),
                    message: error.localizedDescription
                )
            }
        }
    }

    static func destinationURL(for asset: ImageAsset, fileName: String) -> URL? {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed != ".",
              trimmed != "..",
              !trimmed.contains("/"),
              !trimmed.contains("\0")
        else { return nil }
        return asset.url.deletingLastPathComponent()
            .appendingPathComponent(trimmed, isDirectory: false)
            .standardizedFileURL
    }

    private func write(_ url: URL, operation: String?) {
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
        if let operation {
            pasteboard.setString(operation, forType: Self.cutPasteboardType)
        }
    }

    private func renamedFileName(for asset: ImageAsset) -> String? {
        let alert = NSAlert()
        alert.messageText = OneViewL10n.string("file.rename.title")
        alert.informativeText = OneViewL10n.string("file.rename.prompt")
        alert.alertStyle = .informational
        alert.addButton(withTitle: OneViewL10n.string("file.rename.action"))
        alert.addButton(withTitle: OneViewL10n.string("common.cancel"))

        let field = NSTextField(string: asset.name)
        field.frame.size = CGSize(width: 340, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        let extensionLength = asset.url.pathExtension.count
        let selectionLength = max((asset.name as NSString).length - extensionLength - (extensionLength > 0 ? 1 : 0), 0)
        DispatchQueue.main.async {
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: selectionLength)
        }

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    private func presentError(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: OneViewL10n.string("common.ok"))
        alert.runModal()
    }

    private static func isOneView(_ applicationURL: URL) -> Bool {
        Bundle(url: applicationURL)?.bundleIdentifier == OneViewApplicationIdentity.bundleIdentifier
    }
}
