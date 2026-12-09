import Foundation
import Testing

@testable import MalocheCore

/// A socket in a temporary folder, served and asked in this process.
@Suite struct SocketTests {
    private let folder: URL
    private let path: String

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "sock-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        path = folder.appending(path: "t.sock").path
    }

    private func echo() -> SocketServer {
        SocketServer(path: path) { line in Data("echo ".utf8) + line }
    }

    @Test func answersOneLinePerRequestOnASocketOnlyTheUserCanOpen() async throws {
        let server = echo()
        try server.start()
        defer { server.stop() }
        #expect(try await SocketClient.send(Data("hello".utf8), to: path, timeout: 5) == Data("echo hello".utf8))
        #expect(try await SocketClient.send(Data("again".utf8), to: path, timeout: 5) == Data("echo again".utf8))
        let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func aSocketLeftByACrashIsReplaced() async throws {
        let crashed = echo()
        try crashed.start()
        crashed.abandon()
        #expect(FileManager.default.fileExists(atPath: path))
        let server = echo()
        try server.start()
        defer { server.stop() }
        #expect(try await SocketClient.send(Data("hi".utf8), to: path, timeout: 5) == Data("echo hi".utf8))
    }

    @Test func aRunningServerIsLeftAlone() async throws {
        let server = echo()
        try server.start()
        defer { server.stop() }
        #expect(throws: SocketError.inUse) { try echo().start() }
        #expect(try await SocketClient.send(Data("hi".utf8), to: path, timeout: 5) == Data("echo hi".utf8))
    }

    @Test func withoutAServerTheClientFails() async {
        await #expect(throws: SocketError.self) { try await SocketClient.send(Data("hi".utf8), to: path, timeout: 1) }
    }

    @Test func theAppAnswersReadToolsThroughTheSocket() async throws {
        let database = try AppDatabase.inMemory()
        _ = try database.createActivity(name: "Writing")
        let server = SocketServer(path: path) { line in
            ReadCommands.answer(
                line: line, database: database, rounding: RoundingSettings(), allowed: true, calendar: Fixture.berlin)
        }
        try server.start()
        defer { server.stop() }
        let request = try JSONEncoder().encode(ToolRequest(tool: "list_activities", arguments: [:]))
        let result = try JSONDecoder().decode(
            ToolResult.self, from: await SocketClient.send(request, to: path, timeout: 5))
        #expect(!result.isError)
        #expect(result.text.contains("Writing"))
    }

    @Test func eachBuildHasItsOwnSocketNextToItsDatabase() {
        let support = URL(filePath: "/Users/someone/Library/Application Support", directoryHint: .isDirectory)
        let dev = SocketPath.path(bundleIdentifier: "io.github.antonztsv.maloche.dev", applicationSupport: support)
        let release = SocketPath.path(bundleIdentifier: "io.github.antonztsv.maloche", applicationSupport: support)
        #expect(dev == "/Users/someone/Library/Application Support/io.github.antonztsv.maloche.dev/maloche.sock")
        #expect(release == "/Users/someone/Library/Application Support/io.github.antonztsv.maloche/maloche.sock")
    }

    @Test func aHomeTooLongForASocketAddressFallsBackToTheUserTemporaryFolder() {
        let support = URL(filePath: "/Users/\(String(repeating: "x", count: 80))/Library/Application Support")
        let path = SocketPath.path(bundleIdentifier: "io.github.antonztsv.maloche.dev", applicationSupport: support)
        #expect(path.utf8.count < 104)
        #expect(path.hasSuffix("io.github.antonztsv.maloche.dev.sock"))
    }

    @Test func aSilentClientDoesNotHoldUpTheNextOne() async throws {
        let server = echo()
        try server.start()
        defer { server.stop() }
        let silent = try UnixSocket.make()
        defer { Darwin.close(silent) }
        #expect(UnixSocket.connect(silent, try UnixSocket.address(path)) == 0)
        #expect(try await SocketClient.send(Data("next".utf8), to: path, timeout: 2) == Data("echo next".utf8))
    }
}
