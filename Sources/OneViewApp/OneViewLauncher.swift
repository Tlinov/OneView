import OneViewApplication

@main
enum OneViewLauncher {
    static func main() async {
        await OneViewApplication.run(updates: OneViewUpdateCoordinator())
    }
}
