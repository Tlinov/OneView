import AppKit
import Foundation
import OneView

/// Drives the packaged application through an explicitly requested release
/// journey. Only source decoding is deterministic; `ViewerModel`,
/// `ViewerScreen`, native mounting, Settings, and Help remain production owners.
@MainActor
final class OneViewRuntimeVerification {
    static let launchArgument = "--verify-installed-runtime"

    private static let requestEnvironmentKey = "ONEVIEW_RUNTIME_VERIFICATION"
    private static let outputEnvironmentKey = "ONEVIEW_RUNTIME_VERIFICATION_OUTPUT"
    private static let networkEnvironmentKey = "ONEVIEW_RUNTIME_VERIFICATION_NETWORK_URL"
    private static let emptyViewerSize = ViewerPresentationGeometryController.emptyContentSize

    private let outputURL: URL
    private let networkProbeURL: URL
    private let fixtures: FixtureSet
    private let decoder: RuntimeVerificationRasterDecoder
    private var task: Task<Void, Never>?

    static func makeIfRequested(
        arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> OneViewRuntimeVerification? {
        let hasLaunchArgument = arguments.contains(launchArgument)
        let hasEnvironmentIntent = environment[requestEnvironmentKey] == "1"
        let outputPath = environment[outputEnvironmentKey]
        let hasOutput = outputPath?.isEmpty == false

        guard hasLaunchArgument || hasEnvironmentIntent || hasOutput else { return nil }
        guard hasLaunchArgument, hasEnvironmentIntent, let outputPath, !outputPath.isEmpty,
              arguments.count(where: { $0 == launchArgument }) == 1
        else {
            throw OneViewRuntimeVerificationError.incompleteLaunchIntent
        }
        return try OneViewRuntimeVerification(
            outputURL: URL(fileURLWithPath: outputPath),
            networkProbeURL: validatedNetworkProbeURL(
                environment[networkEnvironmentKey]
            )
        )
    }

    static func applicationArguments(removingLaunchIntentFrom arguments: [String]) -> [String] {
        arguments.filter { $0 != launchArgument }
    }

    private init(outputURL: URL, networkProbeURL: URL) throws {
        self.outputURL = outputURL.standardizedFileURL
        self.networkProbeURL = networkProbeURL
        fixtures = try FixtureSet.create(beside: self.outputURL)
        decoder = RuntimeVerificationRasterDecoder(fixtures: fixtures)
    }

    func makeViewer() -> ViewerModel {
        let pipeline = RasterPipeline(decoder: decoder)
        let svgURL = fixtures.svg.standardizedFileURL
        let resolver = PresentationResolver(resolutionOverride: { url in
            url.standardizedFileURL == svgURL ? .svg : .raster
        })
        let sourceRepository = PresentationSourceRepository.isolated()
        let catalogDiscovery = FolderCatalogDiscovery(buildCatalog: { selectedURL, _ in
            FolderCatalog(
                selectedURL: selectedURL,
                candidates: [.init(url: selectedURL, category: .images)],
                mode: .sameCategory,
                assignedExtensions: []
            )
        })
        return ViewerModel(
            pipeline: pipeline,
            presentationResolver: resolver,
            catalogDiscovery: catalogDiscovery,
            preferences: OneViewPreferences(defaults: nil),
            sourceRepository: sourceRepository
        )
    }

    func start(
        viewer: ViewerModel,
        viewerWindow: NSWindow,
        settingsController: OneViewSettingsWindowController,
        helpController: OneViewHelpWindowController
    ) {
        guard task == nil else { return }
        try? FileManager.default.removeItem(at: outputURL)
        try? FileManager.default.removeItem(
            at: URL(fileURLWithPath: outputURL.path + ".error")
        )

        task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let receipt = try await exerciseInstalledApplication(
                    viewer: viewer,
                    viewerWindow: viewerWindow,
                    settingsController: settingsController,
                    helpController: helpController
                )
                try write(receipt)
                settingsController.window?.orderOut(nil)
                helpController.window?.orderOut(nil)
            } catch {
                let failure = URL(fileURLWithPath: outputURL.path + ".error")
                try? Data(String(describing: error).utf8).write(to: failure, options: .atomic)
            }
        }
    }

    func waitUntil<Value>(
        description: String,
        operation: @escaping @MainActor () -> Value?
    ) async throws -> Value {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(8))
        repeat {
            for window in NSApp.windows {
                window.contentView?.layoutSubtreeIfNeeded()
                window.contentView?.displayIfNeeded()
            }
            if let value = operation() { return value }
            try await Task.sleep(for: .milliseconds(25))
        } while clock.now < deadline
        throw OneViewRuntimeVerificationError.timedOut(description)
    }
}

private extension OneViewRuntimeVerification {
    func exerciseInstalledApplication(
        viewer: ViewerModel,
        viewerWindow: NSWindow,
        settingsController: OneViewSettingsWindowController,
        helpController: OneViewHelpWindowController
    ) async throws -> Receipt {
        let viewerStages = try await exerciseViewerJourney(
            viewer: viewer,
            window: viewerWindow
        )
        let svgSecurity = try await exerciseSVGJourney(
            fixtureURL: fixtures.svg,
            networkProbeURL: networkProbeURL,
            viewer: viewer,
            window: viewerWindow
        )
        let auxiliary = try await exerciseAuxiliaryWindows(
            settingsController: settingsController,
            helpController: helpController
        )
        guard let mainMenu = NSApp.mainMenu else {
            throw OneViewRuntimeVerificationError.missingInterface("main menu")
        }
        return Receipt(
            schemaVersion: 4,
            language: Self.activeLanguage(),
            menuTitles: Self.menuTitles(in: mainMenu),
            viewerStages: viewerStages,
            svgSecurity: svgSecurity,
            settingsTabs: auxiliary.settingsTabs,
            help: auxiliary.help
        )
    }

    func exerciseViewerJourney(
        viewer: ViewerModel,
        window: NSWindow
    ) async throws -> [ViewerStageEvidence] {
        viewer.open(fixtures.coldFailure)
        let coldLoading = try await waitForViewerStage(
            viewer: viewer,
            window: window,
            expectation: coldLoadingExpectation()
        )

        await decoder.releaseColdFailure()
        let localizedFailure = PresentationPreparationError.renderingFailed.localizedDescription
        let coldFailure = try await waitForViewerStage(
            viewer: viewer,
            window: window,
            expectation: coldFailureExpectation(message: localizedFailure)
        )

        viewer.open(fixtures.committed)
        let committed = try await waitForViewerStage(
            viewer: viewer,
            window: window,
            expectation: committedExpectation()
        )

        viewer.open(fixtures.hotFailure)
        let hotFailure = try await waitForViewerStage(
            viewer: viewer,
            window: window,
            expectation: hotFailureExpectation(
                message: localizedFailure,
                size: CGSize(
                    width: committed.viewerContentSize.width,
                    height: committed.viewerContentSize.height
                )
            )
        )
        return [coldLoading, coldFailure, committed, hotFailure]
    }

    func coldLoadingExpectation() -> ViewerStageExpectation {
        let loadingLabel = OneViewL10n.string(
            "viewer.loading",
            fixtures.coldFailure.lastPathComponent
        )
        return ViewerStageExpectation(
            name: .coldLoading,
            elementIdentifier: "viewer.coldLoading",
            model: ModelEvidence(
                state: "empty",
                visibleAsset: nil,
                pendingAsset: fixtures.coldFailure.lastPathComponent,
                replacementFailureAsset: nil,
                message: nil
            ),
            size: Self.emptyViewerSize,
            values: [loadingLabel]
        )
    }

    func coldFailureExpectation(message: String) -> ViewerStageExpectation {
        ViewerStageExpectation(
            name: .coldFailure,
            elementIdentifier: "viewer.coldFailure",
            model: ModelEvidence(
                state: "failed",
                visibleAsset: fixtures.coldFailure.lastPathComponent,
                pendingAsset: nil,
                replacementFailureAsset: nil,
                message: message
            ),
            size: Self.emptyViewerSize,
            values: [fixtures.coldFailure.lastPathComponent, message]
        )
    }

    func committedExpectation() -> ViewerStageExpectation {
        ViewerStageExpectation(
            name: .committed,
            elementIdentifier: "viewer.presentation.raster",
            model: ModelEvidence(
                state: "presented",
                visibleAsset: fixtures.committed.lastPathComponent,
                pendingAsset: nil,
                replacementFailureAsset: nil,
                message: nil
            ),
            size: nil,
            values: [fixtures.committed.lastPathComponent]
        )
    }

    func hotFailureExpectation(message: String, size: CGSize) -> ViewerStageExpectation {
        ViewerStageExpectation(
            name: .hotReplacementFailure,
            elementIdentifier: "viewer.hotReplacementFailure",
            model: ModelEvidence(
                state: "presented",
                visibleAsset: fixtures.committed.lastPathComponent,
                pendingAsset: nil,
                replacementFailureAsset: fixtures.hotFailure.lastPathComponent,
                message: message
            ),
            size: size,
            values: [fixtures.hotFailure.lastPathComponent, message]
        )
    }

    func exerciseAuxiliaryWindows(
        settingsController: OneViewSettingsWindowController,
        helpController: OneViewHelpWindowController
    ) async throws -> AuxiliaryEvidence {
        settingsController.present(tab: .viewing)
        let viewingSettings = try await waitForAuxiliaryInterface(
            window: settingsController.window,
            elementIdentifier: "settings.tab.viewing.content",
            expectedSize: OneViewSettingsView.contentSize,
            requiredValues: [OneViewL10n.string("settings.tab.viewing")],
            isSelected: { settingsController.selectedTab == .viewing }
        )

        settingsController.present(tab: .files)
        let fileSettings = try await waitForAuxiliaryInterface(
            window: settingsController.window,
            elementIdentifier: "settings.tab.files.content",
            expectedSize: OneViewSettingsView.contentSize,
            requiredValues: [OneViewL10n.string("settings.tab.files")],
            isSelected: { settingsController.selectedTab == .files }
        )

        helpController.present()
        let help = try await waitForAuxiliaryInterface(
            window: helpController.window,
            elementIdentifier: "help.content",
            expectedSize: OneViewHelpView.contentSize,
            requiredValues: [OneViewL10n.string("help.tagline")] + OneViewHelpView.topics.flatMap {
                [OneViewL10n.string($0.titleKey), OneViewL10n.string($0.bodyKey)]
            },
            isSelected: { true }
        )
        return AuxiliaryEvidence(
            settingsTabs: [
                SettingsTabEvidence(name: "viewing", interface: viewingSettings),
                SettingsTabEvidence(name: "files", interface: fileSettings),
            ],
            help: help
        )
    }

    func waitForViewerStage(
        viewer: ViewerModel,
        window: NSWindow,
        expectation: ViewerStageExpectation
    ) async throws -> ViewerStageEvidence {
        do {
            let expectedSize: CGSize
            if let size = expectation.size {
                expectedSize = size
            } else {
                _ = try await waitUntil(description: expectation.name.rawValue) {
                    self.matchingViewerStage(
                        viewer: viewer,
                        window: window,
                        expectation: expectation,
                        expectedSize: nil
                    )
                }
                expectedSize = try await waitForStableSize(of: window)
            }
            return try await waitUntil(description: expectation.name.rawValue) {
                self.matchingViewerStage(
                    viewer: viewer,
                    window: window,
                    expectation: expectation,
                    expectedSize: expectedSize
                )
            }
        } catch {
            let model = Self.modelEvidence(for: viewer)
            let size = Self.size(window)
            let element = Self.accessibilityElement(
                identifier: expectation.elementIdentifier,
                in: window
            )
            throw OneViewRuntimeVerificationError.timedOut(
                "\(expectation.name.rawValue); model=\(model); size=\(size); element=\(String(describing: element))"
            )
        }
    }

    func matchingViewerStage(
        viewer: ViewerModel,
        window: NSWindow,
        expectation: ViewerStageExpectation,
        expectedSize: CGSize?
    ) -> ViewerStageEvidence? {
        let model = Self.modelEvidence(for: viewer)
        let size = Self.size(window)
        guard model == expectation.model,
              expectedSize.map(size.isApproximatelyEqual) ?? true,
              let windowElement = Self.accessibilityElement(
                  identifier: "viewer.window",
                  in: window
              ),
              let element = Self.accessibilityElement(
                  identifier: expectation.elementIdentifier,
                  in: window
              ),
              expectation.values.allSatisfy(element.treeValues.contains)
        else { return nil }
        return ViewerStageEvidence(
            name: expectation.name.rawValue,
            model: model,
            viewerContentSize: Size(size),
            windowAccessibility: windowElement,
            accessibility: element
        )
    }

    func waitForStableSize(of window: NSWindow) async throws -> CGSize {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        var candidate = Self.size(window)
        var stableSince = clock.now
        repeat {
            try await Task.sleep(for: .milliseconds(25))
            let current = Self.size(window)
            if current.isApproximatelyEqual(to: candidate) {
                if stableSince.duration(to: clock.now) >= .milliseconds(250) { return current }
            } else {
                candidate = current
                stableSince = clock.now
            }
        } while clock.now < deadline
        throw OneViewRuntimeVerificationError.timedOut("stable viewer geometry")
    }

    func waitForAuxiliaryInterface(
        window: NSWindow?,
        elementIdentifier: String,
        expectedSize: CGSize,
        requiredValues: [String],
        isSelected: @escaping @MainActor () -> Bool
    ) async throws -> InterfaceEvidence {
        try await waitUntil(description: elementIdentifier) {
            guard let window else { return nil }
            let windowIdentifier = window.accessibilityIdentifier()
            guard window.isVisible, isSelected(), !windowIdentifier.isEmpty,
                  Self.size(window).isApproximatelyEqual(to: expectedSize),
                  let windowElement = Self.accessibilityElement(
                      identifier: windowIdentifier,
                      in: window
                  ),
                  let element = Self.accessibilityElement(
                      identifier: elementIdentifier,
                      in: window
                  ),
                  requiredValues.allSatisfy(element.treeValues.contains)
            else { return nil }
            return InterfaceEvidence(
                contentSize: Size(Self.size(window)),
                windowAccessibility: windowElement,
                accessibility: element
            )
        }
    }

    func write(_ receipt: Receipt) throws {
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(receipt)
        data.append(0x0A)
        try data.write(to: outputURL, options: .atomic)
    }
}
