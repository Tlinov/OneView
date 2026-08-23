import AppKit

package enum OneViewApplication {
    @MainActor
    package static func run(
        updates: any OneViewUpdateChecking = UnavailableUpdateChecker.shared
    ) async {
        if CommandLine.arguments.dropFirst() == ["--make-default"] {
            await makeDefault()
            return
        }

        let traceConfiguration: PresentationTraceLaunchConfiguration?
        do {
            traceConfiguration = try PresentationTraceLaunchConfiguration.parse(
                arguments: Array(CommandLine.arguments.dropFirst())
            )
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            Foundation.exit(EX_USAGE)
        }

        let traceChannel = traceConfiguration.flatMap {
            PresentationTraceNavigationChannel(namespace: $0.namespace)
        }

        let application = NSApplication.shared
        let delegate = OneViewApplicationDelegate(
            updates: updates,
            presentationTraceChannel: traceChannel
        )
        do {
            try traceChannel?.start(viewer: delegate.viewer)
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            Foundation.exit(EX_UNAVAILABLE)
        }
        application.setActivationPolicy(.regular)
        application.delegate = delegate
        if let traceConfiguration {
            delegate.application(application, open: traceConfiguration.files)
        }
        withExtendedLifetime(delegate) {
            application.run()
        }
        traceChannel?.stop()
    }

    @MainActor
    private static func makeDefault() async {
        do {
            let receipt = try await DefaultApplicationAssociationService().makeDefault()
            print(OneViewL10n.string(
                "status.default_assignment",
                Int64(receipt.contentTypeCount),
                Int64(receipt.filenameExtensionCount)
            ))
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            Foundation.exit(EXIT_FAILURE)
        }
    }
}
