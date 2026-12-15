import AppKit
import CoreGraphics
import Foundation
import OneView

extension OneViewRuntimeVerification {
    struct SingleAssetCatalog: FolderCatalogDiscovering {
        func discover(containing selectedURL: URL, behavior _: ViewerBehaviorSnapshot) async throws -> FolderCatalog {
            FolderCatalog(
                selectedURL: selectedURL,
                candidates: [.init(url: selectedURL, category: .images)],
                mode: .sameCategory,
                assignedExtensions: []
            )
        }
    }

    struct FixtureSet {
        let coldFailure: URL
        let committed: URL
        let hotFailure: URL
        let svg: URL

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
                hotFailure: directory.appendingPathComponent("runtime-hot-failure.png"),
                svg: directory.appendingPathComponent("runtime-interactive.svg")
            )
            try Data("cold-failure".utf8).write(to: fixtures.coldFailure, options: .atomic)
            try Data("committed".utf8).write(to: fixtures.committed, options: .atomic)
            try Data("hot-failure".utf8).write(to: fixtures.hotFailure, options: .atomic)
            try Data(
                """
                #runtime-target { fill: rgb(17, 101, 203); }
                """.utf8
            ).write(
                to: directory.appendingPathComponent("runtime-interactive.css"),
                options: .atomic
            )
            try Data(
                """
                <?xml version="1.0" encoding="UTF-8"?>
                <?xml-stylesheet type="text/css" href="runtime-interactive.css"?>
                <svg xmlns="http://www.w3.org/2000/svg" width="320" height="180" viewBox="0 0 320 180">
                  <rect id="runtime-target" width="320" height="180"/>
                  <script><![CDATA[
                    document.documentElement.setAttribute('data-script', 'executed');
                    document.getElementById('runtime-target').addEventListener('click', () => {
                      const count = Number(document.documentElement.getAttribute('data-clicks') || 0);
                      document.documentElement.setAttribute('data-clicks', String(count + 1));
                    });
                  ]]></script>
                </svg>
                """.utf8
            ).write(to: fixtures.svg, options: .atomic)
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
    case invalidNetworkProbe
    case missingInterface(String)
    case timedOut(String)

    var errorDescription: String? {
        switch self {
        case .incompleteLaunchIntent:
            "Installed-app verification requires its explicit argument and isolated receipt path."
        case .invalidNetworkProbe:
            "Installed-app verification requires its exact loopback network probe."
        case let .missingInterface(name):
            "Installed-app verification could not observe \(name)."
        case let .timedOut(stage):
            "Installed-app verification timed out at \(stage)."
        }
    }
}
