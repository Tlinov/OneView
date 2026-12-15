import Foundation
@testable import OneView
import Testing

struct PresentationParityReceiptTests {
    @Test func validReceiptPinsEveryFamilyAndBothLifecycleOwners() throws {
        let receipt = try makeReceipt()

        try receipt.validate()

        let data = try JSONEncoder().encode(receipt)
        let decoded = try JSONDecoder().decode(PresentationParityReceipt.self, from: data)
        #expect(decoded == receipt)
        #expect(decoded.schemaVersion == 1)
    }

    @Test func receiptRejectsMissingFamilyAndBrokenOutgoingRetention() throws {
        let receipt = try makeReceipt()
        let shortened = PresentationParityLaneReceipt(
            lane: .viewerModel,
            observations: Array(receipt.lanes[0].observations.dropLast()),
            maximumCommittedCount: 1,
            maximumPendingCount: 1
        )
        #expect(throws: PresentationParityReceiptError.families(lane: .viewerModel)) {
            try replacingLane(shortened, in: receipt).validate()
        }

        let original = receipt.lanes[0].observations[2]
        let broken = PresentationParityObservation(
            family: original.family,
            capabilities: original.capabilities,
            pendingSurfaceExpected: original.pendingSurfaceExpected,
            pendingSurfaceMountedInWindow: original.pendingSurfaceMountedInWindow,
            outgoingFamilyWhilePending: nil,
            outgoingExactVisibleWhilePending: original.outgoingExactVisibleWhilePending,
            outgoingExactVisibleBeforeCommit: original.outgoingExactVisibleBeforeCommit,
            committedCountWhilePending: original.committedCountWhilePending,
            pendingCountWhilePending: original.pendingCountWhilePending,
            committedCountAfterHandoff: original.committedCountAfterHandoff,
            pendingCountAfterHandoff: original.pendingCountAfterHandoff
        )
        var observations = receipt.lanes[0].observations
        observations[2] = broken
        let lane = PresentationParityLaneReceipt(
            lane: .viewerModel,
            observations: observations,
            maximumCommittedCount: 1,
            maximumPendingCount: 1
        )
        #expect(throws: PresentationParityReceiptError.lifecycle(
            lane: .viewerModel,
            family: .svg
        )) {
            try replacingLane(lane, in: receipt).validate()
        }
    }

    @Test func receiptRejectsCapabilitiesThatDifferBetweenOwners() throws {
        let receipt = try makeReceipt()
        let original = receipt.lanes[1].observations[2]
        let geometry = try #require(original.capabilities.geometry)
        let changedCapabilities = PresentationParityCapabilities(
            geometry: PresentationParityGeometry(
                kind: geometry.kind,
                width: geometry.width + 1,
                height: geometry.height
            ),
            zoom: original.capabilities.zoom,
            paginationCount: original.capabilities.paginationCount,
            playback: original.capabilities.playback,
            editing: original.capabilities.editing,
            interaction: original.capabilities.interaction,
            copyRepresentations: original.capabilities.copyRepresentations
        )
        var observations = receipt.lanes[1].observations
        observations[2] = PresentationParityObservation(
            family: original.family,
            capabilities: changedCapabilities,
            pendingSurfaceExpected: original.pendingSurfaceExpected,
            pendingSurfaceMountedInWindow: original.pendingSurfaceMountedInWindow,
            outgoingFamilyWhilePending: original.outgoingFamilyWhilePending,
            outgoingExactVisibleWhilePending: original.outgoingExactVisibleWhilePending,
            outgoingExactVisibleBeforeCommit: original.outgoingExactVisibleBeforeCommit,
            committedCountWhilePending: original.committedCountWhilePending,
            pendingCountWhilePending: original.pendingCountWhilePending,
            committedCountAfterHandoff: original.committedCountAfterHandoff,
            pendingCountAfterHandoff: original.pendingCountAfterHandoff
        )
        let lane = PresentationParityLaneReceipt(
            lane: .embeddedSession,
            observations: observations,
            maximumCommittedCount: 1,
            maximumPendingCount: 1
        )

        #expect(throws: PresentationParityReceiptError.capabilityMismatch) {
            try replacingLane(lane, in: receipt).validate()
        }
    }

    private func makeReceipt() throws -> PresentationParityReceipt {
        let observations = PresentationParityFamily.allCases.enumerated().map { index, family in
            PresentationParityObservation(
                family: family,
                capabilities: capabilities(for: family),
                pendingSurfaceExpected: family != .raster,
                pendingSurfaceMountedInWindow: family != .raster,
                outgoingFamilyWhilePending: index == 0
                    ? nil
                    : PresentationParityFamily.allCases[index - 1],
                outgoingExactVisibleWhilePending: index > 0,
                outgoingExactVisibleBeforeCommit: index > 0,
                committedCountWhilePending: index == 0 ? 0 : 1,
                pendingCountWhilePending: 1,
                committedCountAfterHandoff: 1,
                pendingCountAfterHandoff: 0
            )
        }
        return try PresentationParityReceipt(
            schemaVersion: 1,
            identity: .current(corpusHash: BenchmarkCorpusIdentity.hash(["six-family-parity"])),
            environment: PresentationParityEnvironment(
                generatedAt: "fixture",
                hardwareModel: "fixture",
                operatingSystem: "fixture"
            ),
            lanes: PresentationParityLane.allCases.map {
                PresentationParityLaneReceipt(
                    lane: $0,
                    observations: observations,
                    maximumCommittedCount: 1,
                    maximumPendingCount: 1
                )
            }
        )
    }

    private func replacingLane(
        _ lane: PresentationParityLaneReceipt,
        in receipt: PresentationParityReceipt
    ) -> PresentationParityReceipt {
        PresentationParityReceipt(
            schemaVersion: receipt.schemaVersion,
            identity: receipt.identity,
            environment: receipt.environment,
            lanes: receipt.lanes.map { $0.lane == lane.lane ? lane : $0 }
        )
    }

    private func capabilities(
        for family: PresentationParityFamily
    ) -> PresentationParityCapabilities {
        switch family {
        case .raster:
            PresentationParityCapabilities(
                geometry: .init(kind: .pixels, width: 1024, height: 768),
                zoom: "pixel", paginationCount: nil, playback: nil, editing: nil,
                interaction: "media", copyRepresentations: 9
            )
        case .pdf:
            PresentationParityCapabilities(
                geometry: .init(kind: .points, width: 640, height: 480),
                zoom: "vector", paginationCount: 2, playback: nil, editing: nil,
                interaction: "selectableDocument", copyRepresentations: 12
            )
        case .svg:
            PresentationParityCapabilities(
                geometry: .init(kind: .points, width: 640, height: 480),
                zoom: "vector", paginationCount: nil, playback: nil, editing: nil,
                interaction: "media", copyRepresentations: 10
            )
        case .video:
            PresentationParityCapabilities(
                geometry: .init(kind: .pixels, width: 64, height: 64),
                zoom: "pixel", paginationCount: nil, playback: "continuous", editing: nil,
                interaction: "media", copyRepresentations: 8
            )
        case .text:
            PresentationParityCapabilities(
                geometry: nil, zoom: "document", paginationCount: nil,
                playback: nil, editing: "source", interaction: "editableDocument",
                copyRepresentations: 12
            )
        case .systemPreview:
            PresentationParityCapabilities(
                geometry: .init(kind: .inferredPoints, width: 640, height: 480),
                zoom: "system", paginationCount: nil, playback: nil, editing: nil,
                interaction: "systemDocument", copyRepresentations: 8
            )
        }
    }
}
