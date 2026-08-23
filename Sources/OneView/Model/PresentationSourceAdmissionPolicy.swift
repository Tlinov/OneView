import Foundation

enum PresentationSourceFamily {
    case svg
    case text
}

struct PresentationSourceAdmission: Equatable {
    let fileBytes: Int
    let estimatedWorkingBytes: Int
}

/// The single preflight policy for source-backed presentations that must hold
/// the complete document in memory before their native renderer can commit it.
struct PresentationSourceAdmissionPolicy {
    static let standard: PresentationSourceAdmissionPolicy = {
        let transientBytes = PresentationMemoryBudget.Limits.current.maximumTransientBytes
        return PresentationSourceAdmissionPolicy(
            maximumSVGBytes: min(64 * 1024 * 1024, transientBytes / 8),
            maximumTextBytes: min(128 * 1024 * 1024, transientBytes / 6)
        )
    }()

    let maximumSVGBytes: Int
    let maximumTextBytes: Int

    init(maximumSVGBytes: Int, maximumTextBytes: Int) {
        self.maximumSVGBytes = max(maximumSVGBytes, 1)
        self.maximumTextBytes = max(maximumTextBytes, 1)
    }

    func admit(_ url: URL, family: PresentationSourceFamily) throws -> PresentationSourceAdmission {
        try admit(
            fileBytes: StableFileContentReader.regularFileSize(url),
            family: family
        )
    }

    func admit(fileBytes: Int, family: PresentationSourceFamily) throws -> PresentationSourceAdmission {
        let maximumBytes = maximumBytes(for: family)
        let workingSetMultiplier = switch family {
        case .svg:
            8
        case .text:
            6
        }
        guard fileBytes >= 0, fileBytes <= maximumBytes else {
            throw PresentationPreparationError.resourceLimitExceeded(
                actualBytes: max(fileBytes, 0),
                maximumBytes: maximumBytes
            )
        }
        let (estimatedWorkingBytes, overflow) = fileBytes.multipliedReportingOverflow(
            by: workingSetMultiplier
        )
        guard !overflow else {
            throw PresentationPreparationError.resourceLimitExceeded(
                actualBytes: fileBytes,
                maximumBytes: maximumBytes
            )
        }
        return PresentationSourceAdmission(
            fileBytes: fileBytes,
            estimatedWorkingBytes: max(estimatedWorkingBytes, 1)
        )
    }

    func maximumBytes(for family: PresentationSourceFamily) -> Int {
        switch family {
        case .svg: maximumSVGBytes
        case .text: maximumTextBytes
        }
    }
}
