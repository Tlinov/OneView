import Foundation
import SwiftUI

struct MediaDetailsPanel: View {
    let asset: ImageAsset
    let presentation: PreparedPresentation

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Свойства")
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
                    label: "Формат",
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
                    label: "Страницы",
                    value: "\(pagination.count)"
                ))
            } else if case let .discreteFrames(count)? = presentation.capabilities.playback {
                details.append(Detail(
                    label: "Кадры",
                    value: "\(count)"
                ))
            }
        case let .pdf(pdf):
            details = [
                Detail(label: "Формат", value: "PDF"),
                Detail(
                    label: geometryLabel(pdf.sourceGeometry),
                    value: sizeLabel(pdf.sourceGeometry.size)
                ),
                Detail(label: "Страницы", value: "\(pdf.pageCount)"),
            ]
        case let .svg(svg):
            details = [
                Detail(label: "Формат", value: "SVG"),
                Detail(
                    label: geometryLabel(svg.document.sourceGeometry),
                    value: sizeLabel(svg.document.sourceGeometry.size)
                ),
            ]
            if presentation.capabilities.playback == .authored {
                details.append(Detail(label: "Анимация", value: "Авторская"))
            }
        case let .video(playback):
            details = [
                Detail(label: "Формат", value: asset.url.pathExtension.uppercased()),
                Detail(label: "Разрешение", value: sizeLabel(playback.pixelSize)),
                Detail(label: "Длительность", value: durationLabel(playback.duration)),
            ]
        case let .text(document):
            details = [
                Detail(label: "Формат", value: document.format.displayName),
                Detail(label: "Строки", value: "\(document.source.lineCount)"),
                Detail(label: "Символы", value: "\(document.source.count)"),
            ]
        case let .systemPreview(systemPreview):
            details = [
                Detail(label: "Формат", value: asset.url.pathExtension.uppercased()),
                Detail(
                    label: geometryLabel(systemPreview.sourceGeometry),
                    value: sizeLabel(systemPreview.sourceGeometry.size)
                ),
            ]
        }
        if let size = currentFileSize {
            details.append(Detail(
                label: "Размер",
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
            "Разрешение"
        case .points:
            "Размер страницы"
        case .inferredPoints:
            "Размер превью"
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
