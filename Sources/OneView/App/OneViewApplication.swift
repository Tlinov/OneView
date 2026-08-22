import AppKit

package enum OneViewApplication {
    @MainActor
    package static func run() async {
        if CommandLine.arguments.dropFirst() == ["--make-default"] {
            await makeDefault()
            return
        }

        let application = NSApplication.shared
        let delegate = OneViewApplicationDelegate()
        application.setActivationPolicy(.regular)
        application.delegate = delegate
        withExtendedLifetime(delegate) {
            application.run()
        }
    }

    @MainActor
    private static func makeDefault() async {
        do {
            let receipt = try await DefaultApplicationAssociationService().makeDefault()
            print(
                "OneView назначен по умолчанию для \(receipt.contentTypeCount) типов "
                    + "и \(receipt.filenameExtensionCount) расширений."
            )
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            Foundation.exit(EXIT_FAILURE)
        }
    }
}
