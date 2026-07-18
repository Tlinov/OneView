import AppKit

@main
enum ImagenLauncher {
    @MainActor
    static func main() async {
        if CommandLine.arguments.dropFirst() == ["--make-default"] {
            await makeDefault()
            return
        }

        let application = NSApplication.shared
        let delegate = ImagenApplicationDelegate()
        application.setActivationPolicy(.regular)
        application.delegate = delegate
        withExtendedLifetime(delegate) {
            application.run()
        }
    }

    @MainActor
    private static func makeDefault() async {
        do {
            let receipt = try await DefaultApplicationRegistrar().makeDefault(
                applicationURL: Bundle.main.bundleURL
            )
            print(
                "Imagen назначен по умолчанию для \(receipt.contentTypeCount) типов "
                    + "и \(receipt.filenameExtensionCount) расширений."
            )
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            Foundation.exit(EXIT_FAILURE)
        }
    }
}
