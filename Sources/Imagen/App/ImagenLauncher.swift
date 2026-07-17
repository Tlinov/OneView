import AppKit

@main
enum ImagenLauncher {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let delegate = ImagenApplicationDelegate()
        application.setActivationPolicy(.regular)
        application.delegate = delegate
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}
