import Foundation
@testable import OneView
import Testing

struct ReleasePerformanceBudgetsTests {
    @Test func bundledManifestOwnsTheApprovedReleaseThresholds() {
        let snapshot = ReleasePerformanceBudgets.shared
        let budgets = snapshot.manifest

        #expect(budgets.schemaVersion == 1)
        #expect(budgets.pdf.coldP95Milliseconds == 1000)
        #expect(budgets.pdf.ordinaryMaximumPages == 50)
        #expect(budgets.pdf.ordinaryMaximumSourceBytes == 25 * 1024 * 1024)
        #expect(budgets.pdf.coldSamples == 20)
        #expect(budgets.interaction.minimumEvents == 200)
        #expect(budgets.interaction.responseP95DisplayPeriods == 1)
        #expect(budgets.interaction.responseP99DisplayPeriods == 2)
        #expect(budgets.interaction.maximumAnchorErrorPhysicalPixels == 1)
        #expect(snapshot.contentHash.count == 64)
        #expect(budgets.raster.viewportPixelDimension == 3072)
        #expect(budgets.raster.detailPixelDimension == 12000)
        #expect(budgets.raster.coldP95Milliseconds == 1200)
        #expect(budgets.raster.detailP95Milliseconds == 1500)
        #expect(budgets.raster.cacheP95Milliseconds == 1)
        #expect(budgets.raster.viewportPeakResidentIncreaseBytes == 512 * 1024 * 1024)
        #expect(budgets.raster.detailPeakResidentIncreaseBytes == 768 * 1024 * 1024)
        #expect(budgets.folder.fileCount == 5000)
        #expect(budgets.folder.discoveryP95Milliseconds == 250)
        #expect(budgets.text.coldP95Milliseconds == 1500)
        #expect(budgets.text.warmSwitchP95Milliseconds == 100)
        #expect(budgets.text.warmInputP95Milliseconds == 16)
        #expect(budgets.text.warmViewportP95Milliseconds == 100)
        #expect(budgets.text.oneMiBInputP95Milliseconds == 33)
        #expect(budgets.text.eightMiBEditP95Milliseconds == 4)
        #expect(budgets.diagram.coldP95Milliseconds == 1200)
        #expect(budgets.diagram.warmP95Milliseconds == 100)
        #expect(budgets.diagram.cacheP95Milliseconds == 100)
        #expect(
            budgets.text.warmSwitchP95Milliseconds
                == budgets.nativePresentation.warmExactFrameP95Milliseconds
        )
        #expect(
            budgets.text.warmViewportP95Milliseconds
                == budgets.nativePresentation.warmExactFrameP95Milliseconds
        )
        #expect(
            budgets.diagram.warmP95Milliseconds
                == budgets.nativePresentation.warmExactFrameP95Milliseconds
        )
        #expect(
            budgets.diagram.cacheP95Milliseconds
                == budgets.nativePresentation.warmExactFrameP95Milliseconds
        )
        #expect(budgets.nativePresentation.samplesPerFamily == 20)
        #expect(budgets.nativePresentation.warmExactFrameP95Milliseconds == 100)
        #expect(budgets.mainThread.presentationCommitMaximumMilliseconds == 8)
        #expect(budgets.profile.maximumAnimationHitches == 0)
        #expect(budgets.profile.maximumPotentialHangs == 0)
        #expect(budgets.profile.peakResidentIncreaseBytes == 128 * 1024 * 1024)
        #expect(budgets.profile.finalResidentIncreaseBytes == 64 * 1024 * 1024)
        #expect(!budgets.profile.allowsMonotonicResidentGrowth)
        #expect(budgets.idle.pausedSVGMaximumCorePercent == 1)
        #expect(budgets.idle.pausedVideoMaximumCorePercent == 1)
    }

    @Test func futureSchemaAndNonPositiveDurationAreRejected() throws {
        let valid = ReleasePerformanceBudgets.shared.manifest
        let encoder = JSONEncoder()
        let future = ReleasePerformanceBudgetManifest(
            schemaVersion: 2,
            raster: valid.raster,
            folder: valid.folder,
            text: valid.text,
            diagram: valid.diagram,
            pdf: valid.pdf,
            interaction: valid.interaction,
            nativePresentation: valid.nativePresentation,
            mainThread: valid.mainThread,
            profile: valid.profile,
            idle: valid.idle
        )
        #expect(throws: ReleasePerformanceBudgetError.unsupportedSchema(2)) {
            try ReleasePerformanceBudgets.decode(encoder.encode(future))
        }

        let invalid = ReleasePerformanceBudgetManifest(
            schemaVersion: 1,
            raster: RasterReleasePerformanceBudget(
                viewportPixelDimension: valid.raster.viewportPixelDimension,
                detailPixelDimension: valid.raster.detailPixelDimension,
                coldP95Milliseconds: 0,
                detailP95Milliseconds: valid.raster.detailP95Milliseconds,
                cacheP95Milliseconds: valid.raster.cacheP95Milliseconds,
                viewportPeakResidentIncreaseBytes: valid.raster.viewportPeakResidentIncreaseBytes,
                detailPeakResidentIncreaseBytes: valid.raster.detailPeakResidentIncreaseBytes
            ),
            folder: valid.folder,
            text: valid.text,
            diagram: valid.diagram,
            pdf: valid.pdf,
            interaction: valid.interaction,
            nativePresentation: valid.nativePresentation,
            mainThread: valid.mainThread,
            profile: valid.profile,
            idle: valid.idle
        )
        #expect(throws: ReleasePerformanceBudgetError.invalidDuration) {
            try ReleasePerformanceBudgets.decode(encoder.encode(invalid))
        }
    }
}
