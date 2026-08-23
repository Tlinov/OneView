import Foundation

enum OneViewResourceBundle {
    static let shared: Bundle = {
        if let packaged = packagedBundle(in: .main) {
            return packaged
        }
        return .module
    }()

    static func packagedBundle(in applicationBundle: Bundle) -> Bundle? {
        let name = "OneView_OneView.bundle"
        let candidates = [
            applicationBundle.resourceURL?.appendingPathComponent(name, isDirectory: true),
            applicationBundle.bundleURL.appendingPathComponent(name, isDirectory: true),
        ].compactMap(\.self)

        for url in candidates {
            guard let bundle = Bundle(url: url), ownsRequiredResources(bundle) else {
                continue
            }
            return bundle
        }
        return nil
    }

    private static func ownsRequiredResources(_ bundle: Bundle) -> Bool {
        let root = bundle.bundleURL
        return FileManager.default.fileExists(
            atPath: root.appendingPathComponent("SupportedFormats.json").path
        ) && FileManager.default.fileExists(
            atPath: root.appendingPathComponent("ReleasePerformanceBudgets.json").path
        ) && FileManager.default.fileExists(
            atPath: root.appendingPathComponent("DocumentRenderer", isDirectory: true).path
        )
    }
}
