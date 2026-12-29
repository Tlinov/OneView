import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum RasterBandFormat {
    case photoshopRGB
    case tiffRGB
    case tiffGray

    init?(identifier: String?, properties: [CFString: Any]?) {
        guard identifier == "com.adobe.photoshop-image" || identifier == UTType.tiff.identifier,
              let properties, properties[kCGImagePropertyHasAlpha] as? Bool != true,
              let model = properties[kCGImagePropertyColorModel] as? String else { return nil }
        let rgb = model == kCGImagePropertyColorModelRGB as String
        if identifier == UTType.tiff.identifier {
            guard let tags = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
                  tags[kCGImagePropertyTIFFCompression] as? Int == 5,
                  rgb || model == kCGImagePropertyColorModelGray as String else { return nil }
            self = rgb ? .tiffRGB : .tiffGray
        } else {
            guard rgb else { return nil }
            self = .photoshopRGB
        }
    }
}

/// Parallel decoding is useful only when several independent blocks fit.
/// ImageIO owns the color profile and supplies the ordinary path
/// for every layout we cannot reproduce at the requested resolution.
struct RasterBandPlan {
    let format: RasterBandFormat
    let width: Int
    let height: Int
    let pixelBytes: Int
    let sample: Int
    let rowsPerBand: Int
    let outputWidth: Int
    let outputHeight: Int
    let workers: Int
    let decodeWorkers: Int
    let renderCount: Int
    let workingBytes: Int

    var sampledWidth: Int {
        width / sample
    }

    var sampledHeight: Int {
        height / sample
    }

    var inputBitmap: UInt32 {
        pixelBytes == 1 ? 0 : CGImageAlphaInfo.noneSkipLast.rawValue
    }

    var outputBitmap: UInt32 {
        pixelBytes == 1 ? 0 : CGImageAlphaInfo.noneSkipFirst.rawValue
    }

    init?(metadata: ImageIOSourceMetadata, edge: Int, maximumWorkingBytes: Int) {
        guard let format = metadata.bandFormat,
              let width = Int(exactly: metadata.pixelSize.width),
              let height = Int(exactly: metadata.pixelSize.height),
              (1 ... 65535).contains(width), (1 ... 65535).contains(height),
              edge > 0 else { return nil }
        pixelBytes = format == .tiffGray ? 1 : 4
        self.format = format
        self.width = width
        self.height = height
        let longest = max(width, height)
        guard edge <= longest else { return nil }

        // Match ImageIO's reduction before the final high-quality draw.
        // TIFF keeps the larger level at exact power-of-two boundaries.
        let ratio = (longest - (format == .photoshopRGB ? 0 : 1)) / edge
        // A capped reduction changes the filter across the *entire* image.
        // Leave deeper pyramids to ImageIO, including nonintegral block edges.
        guard ratio < 64 else { return nil }
        sample = 1 << (Int.bitWidth - 1 - max(1, ratio).leadingZeroBitCount)
        guard width.isMultiple(of: sample), height.isMultiple(of: sample) else { return nil }
        outputWidth = Int((Double(width * edge) / Double(longest)).rounded(.toNearestOrEven))
        outputHeight = Int((Double(height * edge) / Double(longest)).rounded(.toNearestOrEven))
        guard outputWidth > 0, outputHeight > 0 else { return nil }

        // ImageIO accounts for the padded reduced RGBA stride when dividing
        // Photoshop into blocks. For 3444 pixels at 2x, 1722 becomes 1724,
        // so each block spans 1216 original rows. A cut at 1218 leaves a seam.
        let blockPixels = format == .photoshopRGB ? 4 * 1024 * 1024 : 1024 * 1024
        let paddedWidth = (width / sample + 3) / 4 * 4 * sample
        let blockWidth = format == .photoshopRGB ? paddedWidth : width
        rowsPerBand = ((blockPixels / blockWidth + sample - 1) / sample) * sample
        guard height * width >= 8 * 1024 * 1024 else { return nil }
        let blockCount = (height + rowsPerBand - 1) / rowsPerBand
        let processors = ProcessInfo.processInfo.activeProcessorCount
        workers = min(6, max(1, processors / 2), blockCount)
        guard workers > 1 else { return nil }

        // The intermediate bitmap survives both phases. Compressed windows
        // are released before any of the output contexts are allocated.
        let intermediate = ((width / sample * pixelBytes + 15) / 16 * 16) * (height / sample)
        let block = rowsPerBand * width * pixelBytes
        let scratch = (format == .photoshopRGB ? block : 2 * block) + 2 * block / (sample * sample)
        decodeWorkers = min(workers, max(1, (64 * 1024 * 1024) / scratch))
        let rowBytes = ((outputWidth * pixelBytes + 63) / 64) * 64
        let output = rowBytes * outputHeight
        let rows = max(1, min(3 * 1024 * 1024, output / workers / 2) / rowBytes)
        renderCount = min(outputHeight, max(workers, (outputHeight + rows - 1) / rows))
        let rendering = output + workers * rowBytes * ((outputHeight + renderCount - 1) / renderCount + 16) * 2
        workingBytes = intermediate + max(decodeWorkers * scratch, rendering) + 8 * 1024 * 1024
        guard workingBytes <= maximumWorkingBytes else { return nil }
    }
}
