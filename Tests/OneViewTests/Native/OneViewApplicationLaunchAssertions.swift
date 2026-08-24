import AppKit
import CoreGraphics
import Foundation
@testable import OneView
@testable import OneViewApplication
import OneViewTestSupport
import Testing

extension OneViewApplicationLaunchIntegrationTests {
    @MainActor
    func expectHostedImage(
        viewer: ViewerModel,
        window: NSWindow,
        assetURL: URL? = nil
    ) async throws {
        let expectedAssetURL = assetURL?.standardizedFileURL
        try await waitUntil {
            window.contentView?.layoutSubtreeIfNeeded()
            guard viewer.isReadyForLaunchTest,
                  viewer.pendingCandidate == nil,
                  let imageView = findLaunchImageView(in: window.contentView)
            else { return false }
            if let expectedAssetURL {
                guard viewer.readyAssetURLForLaunchTest == expectedAssetURL,
                      imageView.assetURL == expectedAssetURL
                else { return false }
            }
            return window.isVisible
                && imageView.displayedImage != nil
                && imageView.layer?.contents != nil
                && imageView.frame.width > 0
                && imageView.frame.height > 0
        }
        let imageView = try #require(findLaunchImageView(in: window.contentView))
        #expect(imageView.accessibilityIdentifier() == "viewer.presentation.raster")
    }

    @MainActor
    func waitUntil(
        timeout: Duration = .seconds(5),
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }
}
