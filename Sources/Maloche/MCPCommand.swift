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

    /// Starts the app without activating it, only when this binary sits in its bundle and the app is not running; a
    /// running app would take the open as a reopen and show its dashboard.
    @Sendable static func launchInBackground() {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app" else { return }
        DispatchQueue.main.async {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: AppDelegate.bundleIdentifier)
            guard others.allSatisfy({ $0.processIdentifier == getpid() }) else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.addsToRecentItems = false
            NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
        }
    }
}
