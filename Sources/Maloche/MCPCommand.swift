import AppKit
import MalocheCore

/// `maloche mcp`: MCP over stdio for AI clients without the menu bar app; tool calls go to the app's socket.
enum MCPCommand {
    static func run() -> Never {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let forwarder = MCPForwarder(
            path: SocketPath.path(bundleIdentifier: AppDelegate.bundleIdentifier), timeout: 10,
            launch: launchInBackground)
        let server = MCPServer(version: version) { await forwarder.call($0) }
        Task.detached {
            await server.run(input: .standardInput, output: .standardOutput)
            exit(0)
        }
        dispatchMain()
    }

    /// Starts the app without activating it, only when this binary sits in its bundle.
    @Sendable static func launchInBackground() {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app" else { return }
        DispatchQueue.main.async {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.addsToRecentItems = false
            NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
        }
    }
}
