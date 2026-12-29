import Foundation

extension RasterPipeline {
    func cachedDecode(satisfying requestedKey: DecodeKey) async -> RasterDecode? {
        guard let decoded = entry(satisfying: requestedKey) else { return nil }
        await resourceBudget.touch(decoded.artifactID)
        return decoded.value
    }

    func hasCachedPreview(_ asset: ImageAsset, fingerprint: String) -> Bool {
        let frame = SourceFrameKey(
            sourcePath: asset.url.standardizedFileURL.path, sourceFingerprint: fingerprint, frameIndex: 0
        )
        return entry(satisfying: DecodeKey(
            sourceFrame: frame, maxPixelSize: ImageRenderPolicy.prefetchMaxPixelSize
        )) != nil
    }

    private func entry(satisfying requestedKey: DecodeKey) -> CachedDecode? {
        if let exact = cache[requestedKey] { return exact }
        let frame = requestedKey.sourceFrame
        guard let tiers = cachedTiers[frame],
              let tier = tiers.lazy.filter({ $0 > requestedKey.maxPixelSize }).min() ?? tiers.max(),
              let decoded = cache[DecodeKey(sourceFrame: frame, maxPixelSize: tier)],
              tier > requestedKey.maxPixelSize || decoded.value.isAtResolutionLimit
        else { return nil }
        return decoded
    }

    func decodeKey(asset: ImageAsset, frameIndex: Int, maxPixelSize: Int) -> DecodeKey {
        decodeKey(url: asset.url, frameIndex: frameIndex, maxPixelSize: maxPixelSize)
    }

    func decodeKey(url: URL, frameIndex: Int, maxPixelSize: Int) -> DecodeKey {
        let url = url.standardizedFileURL
        return DecodeKey(
            sourceFrame: SourceFrameKey(
                sourcePath: url.path,
                sourceFingerprint: FileContentFingerprint.make(for: url),
                frameIndex: frameIndex
            ),
            maxPixelSize: maxPixelSize
        )
    }

    func artifactID(
        for key: DecodeKey,
        admissionID: UUID
    ) -> PresentationMemoryBudget.ArtifactID {
        PresentationMemoryBudget.ArtifactID(
            owner: resourceOwnerID,
            key: "\(key.artifactKey)|\(admissionID.uuidString)"
        )
    }

    func evictFromBudget(_ key: DecodeKey, admissionID: UUID) {
        guard cache[key]?.admissionID == admissionID else { return }
        cache[key] = nil
        cachedTiers[key.sourceFrame]?.remove(key.maxPixelSize)
        if cachedTiers[key.sourceFrame]?.isEmpty == true {
            cachedTiers[key.sourceFrame] = nil
        }
    }
}
