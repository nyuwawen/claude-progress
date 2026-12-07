import AppKit

@main
enum ClaudeProgressEntry {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.contains("--check") {
            exit(StateCheck.run(arguments: arguments))
        }
        if arguments.contains("--snapshot") {
            _ = NSApplication.shared
            NSApplication.shared.setActivationPolicy(.prohibited)
            exit(SnapshotRunner.run(arguments: arguments))
        }
        let app = NSApplication.shared
        let controller = AppController()
        app.delegate = controller
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(controller) {
            app.run()
        }
    }
}
