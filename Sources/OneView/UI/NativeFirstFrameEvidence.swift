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

        var changedBytes = 0
        var accumulatedDelta = 0
        for (current, previous) in zip(bytes, baseline.bytes) {
            let delta = abs(Int(current) - Int(previous))
            guard delta > 3 else { continue }
            changedBytes += 1
            accumulatedDelta += delta
        }
        return changedBytes >= max(bytes.count / 1024, 8)
            && accumulatedDelta >= 64
    }
}

/// Rejects an empty baseline and transient render states. Two identical,
/// changed display samples are the bounded public evidence available from
/// native engines that expose no first-frame callback.
struct StableNativeFramePolicy {
    let baseline: NativeFrameSample
    private var previous: NativeFrameSample?
    private var stableSamples = 0

    init(baseline: NativeFrameSample) {
        self.baseline = baseline
    }

    mutating func accepts(_ sample: NativeFrameSample) -> Bool {
        guard sample.isMeaningfullyDifferent(from: baseline) else {
            previous = nil
            stableSamples = 0
            return false
        }
        if sample == previous {
            stableSamples += 1
        } else {
            previous = sample
            stableSamples = 1
        }
        return stableSamples >= 2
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
