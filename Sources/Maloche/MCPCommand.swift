import Foundation
import MalocheCore

/// `maloche mcp`: MCP over stdio for AI clients without the menu bar app; tool calls go to the app's socket.
enum MCPCommand {
    static func run() -> Never {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let forwarder = MCPForwarder(path: SocketPath.path(bundleIdentifier: AppDelegate.bundleIdentifier))
        let server = MCPServer(version: version) { await forwarder.call($0) }
        Task.detached {
            await server.run(input: .standardInput, output: .standardOutput)
            exit(0)
        }
        dispatchMain()
    }
}
