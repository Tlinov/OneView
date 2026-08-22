import Foundation
@testable import OneView
import Testing

struct PresentationResourceBudgetTests {
    @Test func evictsPassiveArtifactsBeforeWarmNeighbors() async {
        let budget = PresentationResourceBudget(maximumBytes: 10)
        let recorder = ResourceEvictionRecorder()
        let owner = UUID()
        let passive = artifact(owner: owner, key: "passive")
        let neighbor = artifact(owner: owner, key: "neighbor")

        #expect(await budget.admit(passive, cost: 6, retention: .passive) {
            await recorder.record("passive")
        })
        #expect(await budget.admit(neighbor, cost: 6, retention: .neighbor) {
            await recorder.record("neighbor")
        })

        #expect(await recorder.values == ["passive"])
        #expect(await budget.snapshot() == .init(
            maximumBytes: 10,
            retainedBytes: 6,
            artifacts: 1,
            activeArtifacts: 0,
            pendingArtifacts: 0,
            neighborArtifacts: 1,
            passiveArtifacts: 0
        ))
    }

    @Test func leastRecentlyUsedArtifactLeavesFirstWithinOneRetentionClass() async {
        let budget = PresentationResourceBudget(maximumBytes: 8)
        let recorder = ResourceEvictionRecorder()
        let owner = UUID()
        let first = artifact(owner: owner, key: "first")
        let second = artifact(owner: owner, key: "second")
        let third = artifact(owner: owner, key: "third")

        _ = await budget.admit(first, cost: 4, retention: .neighbor) {
            await recorder.record("first")
        }
        _ = await budget.admit(second, cost: 4, retention: .neighbor) {
            await recorder.record("second")
        }
        await budget.touch(first)
        _ = await budget.admit(third, cost: 4, retention: .neighbor) {
            await recorder.record("third")
        }

        #expect(await recorder.values == ["second"])
    }

    @Test func activeAndPendingPresentationsSurviveBudgetPressure() async {
        let budget = PresentationResourceBudget(maximumBytes: 5)
        let recorder = ResourceEvictionRecorder()
        let owner = UUID()

        _ = await budget.admit(
            artifact(owner: owner, key: "active"),
            cost: 6,
            retention: .active
        ) {
            await recorder.record("active")
        }
        _ = await budget.admit(
            artifact(owner: owner, key: "pending"),
            cost: 6,
            retention: .pending
        ) {
            await recorder.record("pending")
        }
        let neighborSurvived = await budget.admit(
            artifact(owner: owner, key: "neighbor"),
            cost: 1,
            retention: .neighbor
        ) {
            await recorder.record("neighbor")
        }

        #expect(!neighborSurvived)
        #expect(await recorder.values == ["neighbor"])
        let snapshot = await budget.snapshot()
        #expect(snapshot.retainedBytes == 12)
        #expect(snapshot.activeArtifacts == 1)
        #expect(snapshot.pendingArtifacts == 1)
        #expect(snapshot.neighborArtifacts == 0)
    }

    @Test func oversizedUnprotectedArtifactRejectsItself() async {
        let budget = PresentationResourceBudget(maximumBytes: 5)
        let recorder = ResourceEvictionRecorder()
        let id = artifact(owner: UUID(), key: "oversized")

        let survived = await budget.admit(id, cost: 6, retention: .passive) {
            await recorder.record("oversized")
        }

        #expect(!survived)
        #expect(await recorder.values == ["oversized"])
        #expect(await budget.snapshot().artifacts == 0)
    }

    @Test func memoryPressureDropsEveryUnprotectedArtifactOnlyOnce() async {
        let budget = PresentationResourceBudget(maximumBytes: 100)
        let recorder = ResourceEvictionRecorder()
        let owner = UUID()
        for (key, retention) in [
            ("passive", PresentationResourceBudget.Retention.passive),
            ("neighbor", .neighbor),
            ("pending", .pending),
            ("active", .active),
        ] {
            _ = await budget.admit(
                artifact(owner: owner, key: key),
                cost: 10,
                retention: retention
            ) {
                await recorder.record(key)
            }
        }

        await budget.handleMemoryPressure()
        await budget.handleMemoryPressure()

        #expect(await recorder.values == ["passive", "neighbor"])
        let snapshot = await budget.snapshot()
        #expect(snapshot.artifacts == 2)
        #expect(snapshot.activeArtifacts == 1)
        #expect(snapshot.pendingArtifacts == 1)
    }

    @Test func retiringAnOwnerRemovesOnlyItsLedgerWithoutEvictionWork() async {
        let budget = PresentationResourceBudget(maximumBytes: 100)
        let recorder = ResourceEvictionRecorder()
        let retiredOwner = UUID()
        let livingOwner = UUID()
        _ = await budget.admit(
            artifact(owner: retiredOwner, key: "retired"),
            cost: 10,
            retention: .neighbor
        ) {
            await recorder.record("retired")
        }
        _ = await budget.admit(
            artifact(owner: livingOwner, key: "living"),
            cost: 10,
            retention: .neighbor
        ) {
            await recorder.record("living")
        }

        await budget.retireOwner(retiredOwner)

        #expect(await recorder.values.isEmpty)
        #expect(await budget.snapshot().artifacts == 1)
        #expect(await budget.snapshot().retainedBytes == 10)
    }

    private func artifact(
        owner: UUID,
        key: String
    ) -> PresentationResourceBudget.ArtifactID {
        PresentationResourceBudget.ArtifactID(owner: owner, key: key)
    }
}

private actor ResourceEvictionRecorder {
    private(set) var values: [String] = []

    func record(_ value: String) {
        values.append(value)
    }
}
