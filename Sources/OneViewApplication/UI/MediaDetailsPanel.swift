import Foundation
import OneView
import SwiftUI

struct MediaDetailsPanel: View {
    let asset: ImageAsset
    let presentation: PreparedPresentation

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(OneViewL10n.string("details.title"))
                .font(.headline)

            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 9) {
                ForEach(details, id: \.label) { detail in
                    GridRow {
                        Text(detail.label)
                            .foregroundStyle(.secondary)
                        Text(detail.value)
                            .monospacedDigit()
                            .gridColumnAlignment(.trailing)
                    }
                }
            }
            .font(.system(size: 12, weight: .medium))
        }
        .padding(16)
        .frame(minWidth: 250)
    }

    private var details: [Detail] {
        var details: [Detail]
        switch presentation {
        case let .raster(raster):
            let decoded = raster.decode
            details = [
                Detail(
                    label: OneViewL10n.string("details.format"),
                    value: decoded.image.contentHeadroom > 1
                        ? "\(decoded.formatName) · HDR"
                        : decoded.formatName
                ),
                Detail(
                    label: geometryLabel(decoded.sourceGeometry),
                    value: sizeLabel(decoded.sourceGeometry.size)
                ),
            ]
            if let pagination = presentation.capabilities.pagination {
                details.append(Detail(
                    label: OneViewL10n.string("details.pages"),
                    value: "\(pagination.count)"
                ))
            } else if case let .discreteFrames(count)? = presentation.capabilities.playback {
                details.append(Detail(
                    label: OneViewL10n.string("details.frames"),
                    value: "\(count)"
                ))
            }
        case let .pdf(pdf):
            details = [
                Detail(label: OneViewL10n.string("details.format"), value: "PDF"),
                Detail(
                    label: geometryLabel(pdf.sourceGeometry),
                    value: sizeLabel(pdf.sourceGeometry.size)
                ),
                Detail(label: OneViewL10n.string("details.pages"), value: "\(pdf.pageCount)"),
            ]
        case let .svg(svg):
            details = [
                Detail(label: OneViewL10n.string("details.format"), value: "SVG"),
                Detail(
                    label: geometryLabel(svg.source.sourceGeometry),
                    value: sizeLabel(svg.source.sourceGeometry.size)
                ),
            ]
            if presentation.capabilities.playback == .authored {
                details.append(Detail(
                    label: OneViewL10n.string("details.animation"),
                    value: OneViewL10n.string("details.authored")
                ))
            }
        case let .video(playback):
            details = [
                Detail(
                    label: OneViewL10n.string("details.format"),
                    value: asset.url.pathExtension.uppercased()
                ),
                Detail(
                    label: OneViewL10n.string("details.resolution"),
                    value: sizeLabel(playback.pixelSize)
                ),
                Detail(
                    label: OneViewL10n.string("details.duration"),
                    value: durationLabel(playback.duration)
                ),
            ]
        case let .text(presentation):
            guard let document = presentation.document else {
                details = []
                break
            }
            details = [
                Detail(
                    label: OneViewL10n.string("details.format"),
                    value: document.format.displayName
                ),
                Detail(
                    label: OneViewL10n.string("details.lines"),
                    value: "\(document.source.lineCount)"
                ),
                Detail(
                    label: OneViewL10n.string("details.characters"),
                    value: "\(document.source.count)"
                ),
            ]
        case let .systemPreview(systemPreview):
            details = [
                Detail(
                    label: OneViewL10n.string("details.format"),
                    value: asset.url.pathExtension.uppercased()
                ),
                Detail(
                    label: geometryLabel(systemPreview.sourceGeometry),
                    value: sizeLabel(systemPreview.sourceGeometry.size)
                ),
            ]
        }
        if let size = currentFileSize {
            details.append(Detail(
                label: OneViewL10n.string("details.size"),
                value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
            ))
        }
        return details
    }

    private var currentFileSize: Int64? {
        (try? asset.url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
    }

    private func geometryLabel(_ geometry: ImageSourceGeometry) -> String {
        switch geometry {
        case .pixels:
            OneViewL10n.string("details.resolution")
        case .points:
            OneViewL10n.string("details.page_size")
        case .inferredPoints:
            OneViewL10n.string("details.preview_size")
        }
    }

    private func sizeLabel(_ size: CGSize) -> String {
        "\(Int(size.width)) × \(Int(size.height))"
    }

    private func durationLabel(_ duration: TimeInterval) -> String {
        let seconds = max(Int(duration.rounded()), 0)
        let hours = seconds / 3600
        let minutes = seconds % 3600 / 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds % 60)
        }
        return String(format: "%d:%02d", minutes, seconds % 60)
    }
}

private extension String {
    var lineCount: Int {
        isEmpty ? 0 : split(separator: "\n", omittingEmptySubsequences: false).count
    }
}

private struct Detail {
    let label: String
    let value: String
}
