import AppKit
import Foundation

/// A small deterministic sample of an already mounted native renderer. The
/// sample is evidence of pixels, not a retained preview artifact.
struct NativeFrameSample: Equatable {
    let pixelsWide: Int
    let pixelsHigh: Int
    let bytes: Data

    func isMeaningfullyDifferent(from baseline: Self) -> Bool {
        guard pixelsWide == baseline.pixelsWide,
              pixelsHigh == baseline.pixelsHigh,
              bytes.count == baseline.bytes.count
        else { return true }

        guard bytes != baseline.bytes else { return false }
        let minimum = max(bytes.count / 1024, 8)
        return bytes.withUnsafeBytes { (current: UnsafeRawBufferPointer) in
            baseline.bytes.withUnsafeBytes { (previous: UnsafeRawBufferPointer) in
                var changedBytes = 0
                var accumulatedDelta = 0
                for index in current.indices {
                    let delta = abs(Int(current[index]) - Int(previous[index]))
                    guard delta > 3 else { continue }
                    changedBytes += 1
                    accumulatedDelta += delta
                    if changedBytes >= minimum, accumulatedDelta >= 64 { return true }
                }
                return false
            }
        }
    }
}

/// Rejects an empty baseline and transient render states. Two identical,
/// changed display samples are the bounded public evidence available from
/// native engines that expose no first-frame callback.
struct StableNativeFramePolicy {
    let baseline: NativeFrameSample
    private var previous: NativeFrameSample?

    init(baseline: NativeFrameSample) {
        self.baseline = baseline
    }

    mutating func accepts(_ sample: NativeFrameSample) -> Bool {
        // Only a sample already proven different from the baseline can be retained.
        if sample == previous { return true }
        previous = sample.isMeaningfullyDifferent(from: baseline) ? sample : nil
        return false
    }
}

@MainActor
enum NativeViewFrameSampler {
    static func sample(_ view: NSView, dimension: Int = 64) -> NativeFrameSample? {
        guard view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let dimension = max(dimension, 1)
        guard let representation = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: dimension,
            pixelsHigh: dimension,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: dimension * 4,
            bitsPerPixel: 32
        ), let bitmapData = representation.bitmapData else { return nil }
        representation.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: representation)
        let byteCount = representation.bytesPerRow * representation.pixelsHigh
        return NativeFrameSample(
            pixelsWide: representation.pixelsWide,
            pixelsHigh: representation.pixelsHigh,
            bytes: Data(bytes: bitmapData, count: byteCount)
        )
    }
}
