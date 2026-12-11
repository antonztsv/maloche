import Foundation
import Testing

@testable import MalocheCore

@Suite struct MCPConfigurationTests {
    private func servers(_ text: String) throws -> [String: [String: Any]] {
        let json = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        return try #require(json["mcpServers"] as? [String: [String: Any]])
    }

    @Test func theEntryStartsTheBinaryOfThisAppWithMcp() throws {
        let text = MCPConfiguration.text(
            executable: "/Applications/maloche.app/Contents/MacOS/Maloche",
            bundleIdentifier: "io.github.antonztsv.maloche")
        let servers = try servers(text)
        #expect(Array(servers.keys) == ["maloche"])
        #expect(servers["maloche"]?["command"] as? String == "/Applications/maloche.app/Contents/MacOS/Maloche")
        #expect(servers["maloche"]?["args"] as? [String] == ["mcp"])
        #expect(!text.contains("\\/"))
    }

    @Test func theDevBuildHasItsOwnEntry() throws {
        let path = "/Users/someone/code/maloche/build/maloche Dev.app/Contents/MacOS/Maloche"
        let servers = try servers(
            MCPConfiguration.text(executable: path, bundleIdentifier: "io.github.antonztsv.maloche.dev"))
        #expect(Array(servers.keys) == ["maloche-dev"])
        #expect(servers["maloche-dev"]?["command"] as? String == path)
    }

    @Test(
        arguments: [
            ("/Applications/maloche.app", false, true),
            ("/Users/someone/code/maloche/build/maloche Dev.app", false, true),
            (
                "/private/var/folders/ab/cd/T/AppTranslocation/0A1B2C3D-0000-0000-0000-000000000000/d/maloche.app",
                false,
                false
            ),
            ("/Volumes/maloche/maloche.app", true, false),
        ] as [(String, Bool, Bool)])
    func onlyAnAppThatStaysWhereItIsCanBeCopied(bundle: String, readOnly: Bool, stable: Bool) {
        #expect(MCPConfiguration.isStable(bundlePath: bundle, volumeIsReadOnly: readOnly) == stable)
    }
}
