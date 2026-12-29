import CoreGraphics
import Foundation

extension SVGVectorSource {
    struct Frame {
        let width: Int
        let height: Int
        let backing: CGFloat
        let scale: CGFloat
    }

    /// Only independent fills can be split along pixel boundaries. Never
    /// duplicate a filter kernel, shape text twice or reparse a long contour.
    func parallelBackground(in frame: Frame) -> ArraySlice<Element> {
        guard frame.width * frame.height >= 512 * 1024, frame.height >= 256,
              shapes.first?.attributes["fill"]?.hasPrefix("url(#") == true else { return [] }
        let fills = shapes.prefix(8).prefix {
            $0.name != "text" && $0.attributes["filter"] == nil && $0.attributes["stroke"] == nil
                && ($0.attributes["d"]?.utf8.count ?? 0) <= 1024
        }
        return fills.count >= 2 ? fills : []
    }

    private struct Band {
        let top: Int
        let image: CGImage
        let remaining: Int
    }

    nonisolated(nonsending) func drawBackground(
        _ items: ArraySlice<Element>, in frame: Frame
    ) async throws -> (context: CGContext, remaining: Int)? {
        // Keep the dither pattern aligned across bands. Limit task count even
        // on a large display and use the exact same transform within each band.
        let count = min(6, max(2, frame.width * frame.height / (224 * 1024)))
        let rows = ((frame.height + 64 * count - 1) / (64 * count)) * 64
        return try await withThrowingTaskGroup(of: Band?.self) { group in
            for top in stride(from: 0, to: frame.height, by: rows) {
                group.addTask {
                    try Task.checkCancellation()
                    let bottom = min(top + rows, frame.height)
                    guard let context = Self.bitmap(frame.width, bottom - top, space: Self.sRGB) else { return nil }
                    prepare(context, in: frame, bottom: bottom)
                    // Each band charges the full, unclipped geometry, so all
                    // return the same balance for the remaining foreground.
                    var remaining = Self.workLimit
                    guard try draw(items, in: context, frame: frame, remaining: &remaining),
                          let image = context.makeImage() else { return nil }
                    return Band(top: top, image: image, remaining: remaining)
                }
            }
            guard let context = Self.bitmap(frame.width, frame.height, space: Self.sRGB) else { return nil }
            context.setBlendMode(.copy)
            var remaining = Self.workLimit
            for try await part in group {
                guard let part else {
                    group.cancelAll()
                    return nil
                }
                let rect = CGRect(
                    x: 0, y: frame.height - part.top - part.image.height, width: frame.width, height: part.image.height
                )
                context.draw(part.image, in: rect)
                remaining = part.remaining
            }
            context.setBlendMode(.normal)
            return (context, remaining)
        }
    }
}
