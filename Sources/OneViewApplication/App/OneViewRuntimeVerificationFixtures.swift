import AppKit
import CoreGraphics
import Foundation
import OneView

extension OneViewRuntimeVerification {
    struct FixtureSet {
        let coldFailure: URL
        let committed: URL
        let hotFailure: URL

        static func create(beside outputURL: URL) throws -> FixtureSet {
            let directory = outputURL.deletingLastPathComponent()
                .appendingPathComponent("OneViewRuntimeFixtures", isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            let fixtures = FixtureSet(
                coldFailure: directory.appendingPathComponent("runtime-cold-failure.png"),
                committed: directory.appendingPathComponent("runtime-committed.png"),
                hotFailure: directory.appendingPathComponent("runtime-hot-failure.png")
            )
            try Data("cold-failure".utf8).write(to: fixtures.coldFailure, options: .atomic)
            try Data("committed".utf8).write(to: fixtures.committed, options: .atomic)
            try Data("hot-failure".utf8).write(to: fixtures.hotFailure, options: .atomic)
            return fixtures
        }
    }
}

actor RuntimeVerificationRasterDecoder: RasterDecoder {
    private let fixtures: OneViewRuntimeVerification.FixtureSet
    private var coldFailureReleased = false
    private var coldFailureWaiters: [CheckedContinuation<Void, Never>] = []

    init(fixtures: OneViewRuntimeVerification.FixtureSet) {
        self.fixtures = fixtures
    }

    func decode(
        _ url: URL,
        frameIndex: Int,
        maxPixelSize _: Int
    ) async throws -> RasterDecode {
        let url = url.standardizedFileURL
        if url == fixtures.coldFailure.standardizedFileURL {
            await waitForColdFailureRelease()
            try Task.checkCancellation()
            throw PresentationPreparationError.renderingFailed
        }
        if url == fixtures.hotFailure.standardizedFileURL {
            throw PresentationPreparationError.renderingFailed
        }
        guard url == fixtures.committed.standardizedFileURL else {
            throw PresentationPreparationError.unsupported
        }
        return try RasterDecode(
            image: Self.makeImage(),
            sourceGeometry: .points(CGSize(width: 640, height: 360)),
            formatName: "RUNTIME-VERIFICATION",
            frameIndex: frameIndex,
            frameCount: 1,
            frameDuration: nil,
            temporalModel: .still
        )
    }

    func releaseColdFailure() {
        coldFailureReleased = true
        let waiters = coldFailureWaiters
        coldFailureWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    private func waitForColdFailureRelease() async {
        guard !coldFailureReleased else { return }
        await withCheckedContinuation { continuation in
            coldFailureWaiters.append(continuation)
        }
    }

    private static func makeImage() throws -> CGImage {
        guard let context = CGContext(
            data: nil,
            width: 640,
            height: 360,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw PresentationPreparationError.renderingFailed }
        context.setFillColor(NSColor.systemTeal.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
        guard let image = context.makeImage() else {
            throw PresentationPreparationError.renderingFailed
        }
        return image
    }
}

enum OneViewRuntimeVerificationError: LocalizedError {
    case incompleteLaunchIntent
    case missingInterface(String)
    case timedOut(String)

    var errorDescription: String? {
        switch self {
        case .incompleteLaunchIntent:
            "Installed-app verification requires its explicit argument and isolated receipt path."
        case let .missingInterface(name):
            "Installed-app verification could not observe \(name)."
        case let .timedOut(stage):
            "Installed-app verification timed out at \(stage)."
        }
    }
}
