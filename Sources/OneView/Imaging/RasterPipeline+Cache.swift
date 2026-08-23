import Foundation

extension RasterPipeline {
    func cachedDecode(satisfying requestedKey: DecodeKey) async -> RasterDecode? {
        if let exact = cache[requestedKey] {
            await resourceBudget.touch(exact.artifactID)
            return exact.value
        }
        guard var tiers = cachedTiers[requestedKey.sourceFrame] else { return nil }
        for tier in tiers.filter({ $0 > requestedKey.maxPixelSize }).sorted() {
            let key = DecodeKey(sourceFrame: requestedKey.sourceFrame, maxPixelSize: tier)
            if let decoded = cache[key] {
                await resourceBudget.touch(decoded.artifactID)
                return decoded.value
            }
            tiers.remove(tier)
        }
        if tiers.isEmpty {
            removeCacheIndex(for: requestedKey.sourceFrame)
        } else {
            cachedTiers[requestedKey.sourceFrame] = tiers
        }
        return nil
    }

    func removeCacheIndex(for sourceFrame: SourceFrameKey) {
        cachedTiers[sourceFrame] = nil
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
        guard var tiers = cachedTiers[key.sourceFrame] else { return }
        tiers.remove(key.maxPixelSize)
        if tiers.isEmpty {
            removeCacheIndex(for: key.sourceFrame)
        } else {
            cachedTiers[key.sourceFrame] = tiers
        }
    }
}
