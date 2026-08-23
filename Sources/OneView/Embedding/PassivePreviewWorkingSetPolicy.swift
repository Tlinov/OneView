import Foundation

/// Accounts only source bytes and output pixels that passive preparation can
/// estimate before it starts. Completed native engines are never retained or
/// assigned invented byte costs.
struct PassivePreviewWorkingSetPolicy {
    private let sourceAdmissionPolicy: PresentationSourceAdmissionPolicy
    private let videoMemoryPolicy: VideoPreparationMemoryPolicy
    private let outputMemoryPolicy: PassivePreviewOutputMemoryPolicy

    init(
        sourceAdmissionPolicy: PresentationSourceAdmissionPolicy = .standard,
        videoMemoryPolicy: VideoPreparationMemoryPolicy = .standard,
        outputMemoryPolicy: PassivePreviewOutputMemoryPolicy = .init()
    ) {
        self.sourceAdmissionPolicy = sourceAdmissionPolicy
        self.videoMemoryPolicy = videoMemoryPolicy
        self.outputMemoryPolicy = outputMemoryPolicy
    }

    func workingBytes(
        for fileURL: URL,
        plan: PresentationPlan,
        maximumPixelDimension: Int
    ) throws -> Int {
        let pixels = outputMemoryPolicy.workingBytes(
            maximumPixelDimension: maximumPixelDimension
        )
        let source = switch plan {
        case .svg:
            try sourceAdmissionPolicy.admit(fileURL, family: .svg).estimatedWorkingBytes
        case .video:
            videoMemoryPolicy.reservedWorkingBytes
        case .pdf, .systemPreview:
            0
        case .raster, .text:
            0
        }
        return addingWithoutOverflow(source, pixels)
    }

    func textRenderWorkingBytes(
        _ source: String,
        maximumPixelDimension: Int
    ) -> Int {
        let utf8Bytes = source.utf8.count
        let (utf16Bytes, overflow) = source.utf16.count.multipliedReportingOverflow(
            by: MemoryLayout<UInt16>.stride
        )
        let retainedSourceBytes = max(
            max(utf8Bytes, overflow ? Int.max : utf16Bytes),
            1
        )
        return addingWithoutOverflow(
            retainedSourceBytes,
            outputMemoryPolicy.workingBytes(
                maximumPixelDimension: maximumPixelDimension
            )
        )
    }

    private func addingWithoutOverflow(_ lhs: Int, _ rhs: Int) -> Int {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int.max : max(sum, 1)
    }
}
