import Foundation

/// The `mcpServers` entry that Copy Configuration puts on the pasteboard.
public enum MCPConfiguration {
    /// The dev build gets its own server name, so both builds can be set up side by side.
    public static func text(executable: String, bundleIdentifier: String) -> String {
        let name = bundleIdentifier.hasSuffix(".dev") ? "maloche-dev" : "maloche"
        let entry: [String: Any] = ["mcpServers": [name: ["command": executable, "args": ["mcp"]]]]
        let data =
            (try? JSONSerialization.data(
                withJSONObject: entry, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// A translocated app or one on a read-only volume such as the disk image runs from a path that goes away.
    public static func isStable(bundlePath: String, volumeIsReadOnly: Bool) -> Bool {
        !volumeIsReadOnly && !bundlePath.contains("/AppTranslocation/")
    }
}
