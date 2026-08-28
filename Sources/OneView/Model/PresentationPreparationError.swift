import Foundation

/// User-facing failures shared by source preparation and native presentation
/// engines. Family-specific owners choose the outcome; this type supplies one
/// localized vocabulary to every surface.
package enum PresentationPreparationError: LocalizedError, Equatable, PresentationDiagnosticCodeProviding {
    case unreadable
    case unsupported
    case renderingFailed
    case timedOut
    case passwordProtected
    case sourceChangedDuringPreparation
    case resourceLimitExceeded(actualBytes: Int, maximumBytes: Int)

    package var errorDescription: String? {
        switch self {
        case .unreadable:
            OneViewL10n.string("error.read_file")
        case .unsupported:
            OneViewL10n.string("error.unsupported_system_decoder")
        case .renderingFailed:
            OneViewL10n.string("error.prepare_image")
        case .timedOut:
            OneViewL10n.string("error.decoder_timeout")
        case .passwordProtected:
            OneViewL10n.string("error.pdf_password")
        case .sourceChangedDuringPreparation:
            OneViewL10n.string("error.file_changed_open")
        case let .resourceLimitExceeded(actualBytes, maximumBytes):
            OneViewL10n.string(
                "error.source_too_large",
                Int64(actualBytes),
                Int64(maximumBytes)
            )
        }
    }

    package var presentationDiagnosticCode: String {
        switch self {
        case .unreadable:
            "source_unreadable"
        case .unsupported:
            "unsupported_format"
        case .renderingFailed:
            "rendering_failed"
        case .timedOut:
            "presentation_timed_out"
        case .passwordProtected:
            "password_protected"
        case .sourceChangedDuringPreparation:
            "source_changed_during_preparation"
        case .resourceLimitExceeded:
            "resource_limit_exceeded"
        }
    }
}
