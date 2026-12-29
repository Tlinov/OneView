import Foundation

extension PresentationSourceRepository {
    /// A successful prefetch describes a past admission. Another window may
    /// have taken the source or replaced the two video targets in the meantime.
    func hasCachedSource(_ asset: ImageAsset, plan: PresentationPlan, fingerprint: String) -> Bool {
        guard let family = Family(plan) else { return false }
        let key = SourceKey(fingerprint: fingerprint, family: family, url: asset.url.standardizedFileURL)
        return cache[key] != nil
    }
}
