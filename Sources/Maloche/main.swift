import AppKit

// before any AppKit setup, the MCP process shows no menu bar icon and no Dock icon
if CommandLine.arguments.dropFirst().first == "mcp" {
    MCPCommand.run()
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.mainMenu = MainMenu.make()
app.run()
