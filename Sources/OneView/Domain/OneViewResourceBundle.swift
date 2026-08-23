import Foundation

enum OneViewResourceBundle {
    static let shared: Bundle = {
        if let packaged = packagedBundle(in: .main) {
            return packaged
        }
        return .module
    }()

    static let resourceRootURL: URL = {
        guard let root = resourceRoot(in: shared) else {
            preconditionFailure("OneView resource bundle has no complete resource root")
        }
        return root
    }()

    static func packagedBundle(in applicationBundle: Bundle) -> Bundle? {
        let name = "OneView_OneView.bundle"
        let candidates = [
            applicationBundle.resourceURL?.appendingPathComponent(name, isDirectory: true),
            applicationBundle.bundleURL.appendingPathComponent(name, isDirectory: true),
        ].compactMap(\.self)

        for url in candidates {
            guard let bundle = Bundle(url: url), resourceRoot(in: bundle) != nil else {
                continue
            }
            return bundle
        }
        return nil
    }

    static func resourceRoot(in bundle: Bundle) -> URL? {
        var visited: Set<URL> = []
        for candidate in [bundle.bundleURL, bundle.resourceURL].compactMap(\.self) {
            let root = candidate.standardizedFileURL
            guard visited.insert(root).inserted else { continue }
            if ownsRequiredResources(at: root) { return root }
        }
        return nil
    }

    private static func ownsRequiredResources(at root: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: root.appendingPathComponent("SupportedFormats.json").path
        ) && FileManager.default.fileExists(
            atPath: root.appendingPathComponent("ReleasePerformanceBudgets.json").path
        ) && FileManager.default.fileExists(
            atPath: root.appendingPathComponent("DocumentRenderer", isDirectory: true).path
        )
    }
}
