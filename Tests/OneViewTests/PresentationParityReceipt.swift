import Foundation
@testable import OneView

enum PresentationParityFamily: String, CaseIterable, Codable {
    case raster
    case pdf
    case svg
    case video
    case text
    case systemPreview
}

enum PresentationParityLane: String, CaseIterable, Codable {
    case viewerModel
    case embeddedSession
}

enum PresentationParityGeometryKind: String, Codable {
    case pixels
    case points
    case inferredPoints
}

struct PresentationParityGeometry: Codable, Equatable {
    let kind: PresentationParityGeometryKind
    let width: Double
    let height: Double
}

struct PresentationParityCapabilities: Codable, Equatable {
    let geometry: PresentationParityGeometry?
    let zoom: String
    let paginationCount: Int?
    let playback: String?
    let editing: String?
    let interaction: String
    let copyRepresentations: Int
}

struct PresentationParityObservation: Codable, Equatable {
    let family: PresentationParityFamily
    let capabilities: PresentationParityCapabilities
    let pendingSurfaceExpected: Bool
    let pendingSurfaceMountedInWindow: Bool
    let outgoingFamilyWhilePending: PresentationParityFamily?
    let outgoingExactVisibleWhilePending: Bool
    let outgoingExactVisibleBeforeCommit: Bool
    let committedCountWhilePending: Int
    let pendingCountWhilePending: Int
    let committedCountAfterHandoff: Int
    let pendingCountAfterHandoff: Int
}

struct PresentationParityLaneReceipt: Codable, Equatable {
    let lane: PresentationParityLane
    let observations: [PresentationParityObservation]
    let maximumCommittedCount: Int
    let maximumPendingCount: Int
}

struct PresentationParityEnvironment: Codable, Equatable {
    let generatedAt: String
    let hardwareModel: String
    let operatingSystem: String
}

struct PresentationParityReceipt: Codable, Equatable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let identity: ReleasePerformanceReceiptIdentity
    let environment: PresentationParityEnvironment
    let lanes: [PresentationParityLaneReceipt]

    func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw PresentationParityReceiptError.schemaVersion
        }
        try identity.validate()
        guard lanes.map(\.lane) == PresentationParityLane.allCases else {
            throw PresentationParityReceiptError.lanes
        }
        for lane in lanes {
            try validate(lane)
        }
        guard lanes[0].observations.map(\.capabilities)
            == lanes[1].observations.map(\.capabilities)
        else {
            throw PresentationParityReceiptError.capabilityMismatch
        }
    }

    func write(to url: URL) throws {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

enum PresentationParityReceiptError: Error, Equatable {
    case schemaVersion
    case lanes
    case families(lane: PresentationParityLane)
    case lifecycle(lane: PresentationParityLane, family: PresentationParityFamily)
    case capabilities(lane: PresentationParityLane, family: PresentationParityFamily)
    case capabilityMismatch
}

extension PresentationParityCapabilities {
    @MainActor
    init(_ capabilities: PresentationCapabilities) {
        geometry = capabilities.geometry.map(PresentationParityGeometry.init)
        zoom = Self.name(of: capabilities.zoom)
        paginationCount = capabilities.pagination?.count
        playback = Self.name(of: capabilities.playback)
        editing = Self.name(of: capabilities.editing)
        interaction = Self.name(of: capabilities.interaction)
        copyRepresentations = capabilities.copyRepresentations.rawValue
    }
}

private extension PresentationParityCapabilities {
    static func name(of zoom: PresentationZoomCapability) -> String {
        switch zoom {
        case .none: "none"
        case .pixel: "pixel"
        case .vector: "vector"
        case .document: "document"
        case .system: "system"
        }
    }

    static func name(of playback: PresentationPlaybackCapability?) -> String? {
        switch playback {
        case let .discreteFrames(count): "discreteFrames:\(count)"
        case .authored: "authored"
        case .continuous: "continuous"
        case nil: nil
        }
    }

    static func name(of editing: PresentationEditingCapability?) -> String? {
        switch editing {
        case .source: "source"
        case nil: nil
        }
    }

    static func name(of interaction: PresentationInteractionCapability) -> String {
        switch interaction {
        case .media: "media"
        case .interactiveDocument: "interactiveDocument"
        case .selectableDocument: "selectableDocument"
        case .editableDocument: "editableDocument"
        case .systemDocument: "systemDocument"
        }
    }
}

private extension PresentationParityReceipt {
    func validate(_ lane: PresentationParityLaneReceipt) throws {
        guard lane.observations.map(\.family) == PresentationParityFamily.allCases,
              lane.maximumCommittedCount == 1,
              lane.maximumPendingCount == 1
        else {
            throw PresentationParityReceiptError.families(lane: lane.lane)
        }
        for (index, observation) in lane.observations.enumerated() {
            let previousFamily = index == 0 ? nil : lane.observations[index - 1].family
            let expectedCommittedCount = index == 0 ? 0 : 1
            let expectsOutgoingExact = index > 0
            guard observation.pendingSurfaceExpected == (observation.family != .raster),
                  observation.pendingSurfaceMountedInWindow
                  == observation.pendingSurfaceExpected,
                  observation.outgoingFamilyWhilePending == previousFamily,
                  observation.outgoingExactVisibleWhilePending == expectsOutgoingExact,
                  observation.outgoingExactVisibleBeforeCommit == expectsOutgoingExact,
                  observation.committedCountWhilePending == expectedCommittedCount,
                  observation.pendingCountWhilePending == 1,
                  observation.committedCountAfterHandoff == 1,
                  observation.pendingCountAfterHandoff == 0
            else {
                throw PresentationParityReceiptError.lifecycle(
                    lane: lane.lane,
                    family: observation.family
                )
            }
            guard observation.capabilities.matchesNaturalContract(of: observation.family) else {
                throw PresentationParityReceiptError.capabilities(
                    lane: lane.lane,
                    family: observation.family
                )
            }
        }
    }
}

private extension PresentationParityGeometry {
    init(_ geometry: ImageSourceGeometry) {
        switch geometry {
        case let .pixels(size):
            self.init(kind: .pixels, width: size.width, height: size.height)
        case let .points(size):
            self.init(kind: .points, width: size.width, height: size.height)
        case let .inferredPoints(size):
            self.init(kind: .inferredPoints, width: size.width, height: size.height)
        }
    }
}

private extension PresentationParityCapabilities {
    func matchesNaturalContract(of family: PresentationParityFamily) -> Bool {
        guard geometry.map({ $0.width > 0 && $0.height > 0 }) ?? (family == .text) else {
            return false
        }
        return switch family {
        case .raster:
            geometry?.kind == .pixels
                && zoom == "pixel"
                && paginationCount == nil
                && playback == nil
                && editing == nil
                && interaction == "media"
                && copyRepresentations == PresentationCopyRepresentations.bitmap.union(.file).rawValue
        case .pdf:
            geometry?.kind == .points
                && zoom == "vector"
                && paginationCount == 2
                && playback == nil
                && editing == nil
                && interaction == "selectableDocument"
                && copyRepresentations == PresentationCopyRepresentations.text.union(.file).rawValue
        case .svg:
            geometry?.kind == .points
                && zoom == "vector"
                && paginationCount == nil
                && playback == nil
                && editing == nil
                && interaction == "media"
                && copyRepresentations == PresentationCopyRepresentations.svgSource.union(.file).rawValue
        case .video:
            geometry?.kind == .pixels
                && zoom == "none"
                && paginationCount == nil
                && playback == "continuous"
                && editing == nil
                && interaction == "media"
                && copyRepresentations == PresentationCopyRepresentations.file.rawValue
        case .text:
            geometry == nil
                && zoom == "document"
                && paginationCount == nil
                && playback == nil
                && editing == "source"
                && interaction == "editableDocument"
                && copyRepresentations == PresentationCopyRepresentations.text.union(.file).rawValue
        case .systemPreview:
            geometry != nil
                && zoom == "system"
                && paginationCount == nil
                && playback == nil
                && editing == nil
                && interaction == "systemDocument"
                && copyRepresentations == PresentationCopyRepresentations.file.rawValue
        }
    }
}
