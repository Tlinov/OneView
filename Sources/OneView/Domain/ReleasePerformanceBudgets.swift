import CryptoKit
import Foundation

struct ReleasePerformanceBudgetSnapshot: Equatable {
    let manifest: ReleasePerformanceBudgetManifest
    let contentHash: String
}

struct ReleasePerformanceBudgetManifest: Codable, Equatable {
    let schemaVersion: Int
    let raster: RasterReleasePerformanceBudget
    let folder: FolderReleasePerformanceBudget
    let text: TextReleasePerformanceBudget
    let diagram: DiagramReleasePerformanceBudget
    let pdf: PDFReleasePerformanceBudget
    let interaction: InteractionReleasePerformanceBudget
    let nativePresentation: NativePresentationReleaseBudget
    let mainThread: MainThreadReleasePerformanceBudget
    let profile: ProfileReleasePerformanceBudget
    let idle: IdleReleasePerformanceBudget
}

struct RasterReleasePerformanceBudget: Codable, Equatable {
    let viewportPixelDimension: Int
    let detailPixelDimension: Int
    let coldP95Milliseconds: Double
    let detailP95Milliseconds: Double
    let cacheP95Milliseconds: Double
    let viewportPeakResidentIncreaseBytes: UInt64
    let detailPeakResidentIncreaseBytes: UInt64
}

struct FolderReleasePerformanceBudget: Codable, Equatable {
    let fileCount: Int
    let discoveryP95Milliseconds: Double
}

struct TextReleasePerformanceBudget: Codable, Equatable {
    let coldP95Milliseconds: Double
    let warmSwitchP95Milliseconds: Double
    let warmInputP95Milliseconds: Double
    let warmViewportP95Milliseconds: Double
    let oneMiBInputP95Milliseconds: Double
    let eightMiBEditP95Milliseconds: Double
}

struct DiagramReleasePerformanceBudget: Codable, Equatable {
    let coldP95Milliseconds: Double
    let warmP95Milliseconds: Double
    let cacheP95Milliseconds: Double
}

struct PDFReleasePerformanceBudget: Codable, Equatable {
    let ordinaryMaximumPages: Int
    let ordinaryMaximumSourceBytes: Int
    let coldSamples: Int
    let coldP95Milliseconds: Double
}

struct InteractionReleasePerformanceBudget: Codable, Equatable {
    let minimumEvents: Int
    let responseP95DisplayPeriods: Double
    let responseP99DisplayPeriods: Double
    let maximumAnchorErrorPhysicalPixels: Double
    let coldLoadingMaximumMilliseconds: Double
    let replacementLoadingDelayMilliseconds: Double
}

struct NativePresentationReleaseBudget: Codable, Equatable {
    let samplesPerFamily: Int
    let warmExactFrameP95Milliseconds: Double
}

struct MainThreadReleasePerformanceBudget: Codable, Equatable {
    let presentationCommitMaximumMilliseconds: Double
}

struct ProfileReleasePerformanceBudget: Codable, Equatable {
    let maximumAnimationHitches: Int
    let maximumPotentialHangs: Int
    let peakResidentIncreaseBytes: UInt64
    let finalResidentIncreaseBytes: UInt64
    let allowsMonotonicResidentGrowth: Bool
}

struct IdleReleasePerformanceBudget: Codable, Equatable {
    let pausedSVGMaximumCorePercent: Double
    let pausedVideoMaximumCorePercent: Double
}

enum ReleasePerformanceBudgets {
    static let currentSchemaVersion = 1

    static let shared: ReleasePerformanceBudgetSnapshot = {
        do {
            return try load(from: resourceURL())
        } catch {
            preconditionFailure("OneView release performance budgets are unavailable: \(error)")
        }
    }()

    static func load(from url: URL) throws -> ReleasePerformanceBudgetSnapshot {
        try decode(Data(contentsOf: url, options: .mappedIfSafe))
    }

    static func decode(_ data: Data) throws -> ReleasePerformanceBudgetSnapshot {
        let manifest = try JSONDecoder().decode(ReleasePerformanceBudgetManifest.self, from: data)
        try validate(manifest)
        return ReleasePerformanceBudgetSnapshot(
            manifest: manifest,
            contentHash: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        )
    }

    private static func resourceURL() throws -> URL {
        let package = OneViewResourceBundle.resourceRootURL.appendingPathComponent(
            "ReleasePerformanceBudgets.json"
        )
        if FileManager.default.fileExists(atPath: package.path) {
            return package
        }
        throw CocoaError(.fileNoSuchFile)
    }

    private static func validate(_ manifest: ReleasePerformanceBudgetManifest) throws {
        guard manifest.schemaVersion == currentSchemaVersion else {
            throw ReleasePerformanceBudgetError.unsupportedSchema(manifest.schemaVersion)
        }

        let durations = [
            manifest.pdf.coldP95Milliseconds,
            manifest.raster.coldP95Milliseconds,
            manifest.raster.detailP95Milliseconds,
            manifest.raster.cacheP95Milliseconds,
            manifest.folder.discoveryP95Milliseconds,
            manifest.text.coldP95Milliseconds,
            manifest.text.warmSwitchP95Milliseconds,
            manifest.text.warmInputP95Milliseconds,
            manifest.text.warmViewportP95Milliseconds,
            manifest.text.oneMiBInputP95Milliseconds,
            manifest.text.eightMiBEditP95Milliseconds,
            manifest.diagram.coldP95Milliseconds,
            manifest.diagram.warmP95Milliseconds,
            manifest.diagram.cacheP95Milliseconds,
            manifest.nativePresentation.warmExactFrameP95Milliseconds,
            manifest.mainThread.presentationCommitMaximumMilliseconds,
        ]
        guard durations.allSatisfy({ $0.isFinite && $0 > 0 }) else {
            throw ReleasePerformanceBudgetError.invalidDuration
        }
        guard manifest.pdf.ordinaryMaximumPages > 0,
              manifest.pdf.ordinaryMaximumSourceBytes > 0,
              manifest.pdf.coldSamples >= 20,
              manifest.interaction.minimumEvents >= 200,
              manifest.interaction.responseP95DisplayPeriods == 1,
              manifest.interaction.responseP99DisplayPeriods == 2,
              manifest.interaction.maximumAnchorErrorPhysicalPixels == 1,
              manifest.interaction.coldLoadingMaximumMilliseconds == 100,
              manifest.interaction.replacementLoadingDelayMilliseconds == 150,
              manifest.raster.viewportPixelDimension > 0,
              manifest.raster.detailPixelDimension
              > manifest.raster.viewportPixelDimension,
              manifest.raster.viewportPeakResidentIncreaseBytes > 0,
              manifest.raster.detailPeakResidentIncreaseBytes
              >= manifest.raster.viewportPeakResidentIncreaseBytes,
              manifest.folder.fileCount > 0,
              manifest.nativePresentation.samplesPerFamily > 0,
              manifest.profile.maximumAnimationHitches >= 0,
              manifest.profile.maximumPotentialHangs >= 0,
              manifest.profile.peakResidentIncreaseBytes > 0,
              manifest.profile.finalResidentIncreaseBytes > 0,
              manifest.profile.finalResidentIncreaseBytes
              <= manifest.profile.peakResidentIncreaseBytes,
              manifest.idle.pausedSVGMaximumCorePercent > 0,
              manifest.idle.pausedVideoMaximumCorePercent > 0
        else {
            throw ReleasePerformanceBudgetError.invalidValue
        }
    }
}

enum ReleasePerformanceBudgetError: Error, Equatable {
    case unsupportedSchema(Int)
    case invalidDuration
    case invalidValue
}
