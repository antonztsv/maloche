import Foundation
import Testing

@testable import MalocheCore

/// The MCP side of `maloche mcp`, without the app: tool calls go to a closure or a test socket.
@Suite struct MCPServerTests {
    private let server = MCPServer(version: "1.2.3") { request in
        ToolResult(text: "called \(request.tool)", isError: request.tool == "summarize")
    }

    private func send(_ message: String, to server: MCPServer? = nil) async throws -> JSONValue? {
        guard let line = await (server ?? self.server).handle(Data(message.utf8)) else { return nil }
        #expect(!line.contains(UInt8(ascii: "\n")))
        return try JSONDecoder().decode(JSONValue.self, from: line)
    }

    private func request(_ id: Int, _ method: String, _ params: String = "{}") -> String {
        #"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":\#(params)}"#
    }

    @Test func initializeAnswersWithTheVersionTheClientAsksFor() async throws {
        let params = #"{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}"#
        let answer = try #require(try await send(request(1, "initialize", params)))
        #expect(answer["jsonrpc"] == "2.0")
        #expect(answer["id"] == .integer(1))
        let result = try #require(answer["result"])
        #expect(result["protocolVersion"] == "2025-06-18")
        #expect(result["capabilities"]?["tools"] == .object([:]))
        #expect(result["serverInfo"]?["name"] == "maloche")
        #expect(result["serverInfo"]?["version"] == "1.2.3")
        #expect(result["instructions"]?.string?.isEmpty == false)
    }

    @Test func initializeWithAnUnknownVersionGetsTheLatestOne() async throws {
        let params = #"{"protocolVersion":"2099-01-01","capabilities":{},"clientInfo":{"name":"t","version":"1"}}"#
        let answer = try #require(try await send(request(7, "initialize", params)))
        #expect(answer["result"]?["protocolVersion"] == .string(MCPServer.supportedVersions[0]))
        #expect(MCPServer.supportedVersions[0] == "2025-11-25")
    }

    @Test func pingAnswersWithAnEmptyResult() async throws {
        let answer = try #require(try await send(#"{"jsonrpc":"2.0","id":"a","method":"ping"}"#))
        #expect(answer["id"] == "a")
        #expect(answer["result"] == .object([:]))
    }

    @Test func toolsListNamesTheThreeReadOnlyToolsWithTheirArguments() async throws {
        let answer = try #require(try await send(request(2, "tools/list")))
        guard case .array(let tools) = answer["result"]?["tools"] else {
            Issue.record("no tools in \(answer)")
            return
        }
        #expect(tools.map { $0["name"] } == ["list_activities", "list_entries", "summarize"])
        #expect(tools.allSatisfy { $0["annotations"]?["readOnlyHint"] == .bool(true) })
        #expect(tools.allSatisfy { $0["inputSchema"]?["type"] == "object" })
        #expect(tools[1]["inputSchema"]?["required"] == .array(["from", "to"]))
        #expect(tools[2]["inputSchema"]?["required"] == .array(["from", "to", "group_by"]))
        #expect(
            tools[2]["inputSchema"]?["properties"]?["group_by"]?["enum"]
                == .array(["day", "activity", "project", "customer"]))
    }

    @Test func toolsCallHandsTheCallToTheAppAndReturnsItsText() async throws {
        let call = #"{"name":"list_entries","arguments":{"from":"2026-11-09","to":"2026-11-10"}}"#
        let answer = try #require(try await send(request(3, "tools/call", call)))
        #expect(answer["result"]?["content"] == .array([.object(["type": "text", "text": "called list_entries"])]))
        #expect(answer["result"]?["isError"] == .bool(false))
        let failing = try #require(try await send(request(4, "tools/call", #"{"name":"summarize","arguments":{}}"#)))
        #expect(failing["result"]?["isError"] == .bool(true))
    }

    @Test func anUnknownToolIsAProtocolError() async throws {
        let answer = try #require(try await send(request(5, "tools/call", #"{"name":"delete_entries"}"#)))
        #expect(answer["error"]?["code"] == .integer(-32602))
        #expect(answer["result"] == nil)
    }

    @Test func notificationsGetNoAnswer() async throws {
        #expect(try await send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect(
            try await send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#) == nil)
    }

    @Test func unknownMethodsAndBrokenLinesAreErrors() async throws {
        let discover = try #require(try await send(request(6, "server/discover")))
        #expect(discover["error"]?["code"] == .integer(-32601))
        #expect(try await send(request(8, "resources/list"))?["error"]?["code"] == .integer(-32601))
        let broken = try #require(try await send("{not json"))
        #expect(broken["error"]?["code"] == .integer(-32700))
        #expect(broken["id"] == .null)
        let noMethod = try #require(try await send(#"{"jsonrpc":"2.0","id":9}"#))
        #expect(noMethod["error"]?["code"] == .integer(-32600))
    }

    @Test func aSessionOverPipesReachesTheAppThroughItsSocket() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mcp-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appending(path: "t.sock").path
        let database = try AppDatabase.inMemory()
        _ = try database.createActivity(name: "Writing")
        let app = SocketServer(path: path) { line in
            ReadCommands.answer(
                line: line, database: database, rounding: RoundingSettings(), allowed: true, calendar: Fixture.berlin)
        }
        try app.start()
        defer { app.stop() }
        let forwarder = MCPForwarder(path: path)
        let server = MCPServer(version: "1") { await forwarder.call($0) }

        let input = Pipe()
        let output = Pipe()
        let session = Task { await server.run(input: input.fileHandleForReading, output: output.fileHandleForWriting) }
        let lines = [
            request(
                1, "initialize",
                #"{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"t","version":"1"}}"#),
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            request(2, "tools/list"),
            request(3, "tools/call", #"{"name":"list_activities","arguments":{}}"#),
        ]
        input.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
        try input.fileHandleForWriting.close()
        await session.value
        try output.fileHandleForWriting.close()
        let answers = try String(decoding: output.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
            .split(separator: "\n")
            .map { try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
        #expect(Set(answers.compactMap { $0["id"] }) == [.integer(1), .integer(2), .integer(3)])
        let call = try #require(answers.first { $0["id"] == .integer(3) })
        guard case .array(let content) = call["result"]?["content"], let text = content.first?["text"]?.string else {
            Issue.record("no text in \(call)")
            return
        }
        #expect(text.contains("Writing"))
    }

    @Test func withoutTheAppTheHintComesAtOnceAndNothingIsStarted() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "none-\(UUID().uuidString.prefix(8)).sock")
            .path
        let forwarder = MCPForwarder(path: path)
        let started = Date.now
        let result = await forwarder.call(ToolRequest(tool: "list_activities", arguments: [:]))
        #expect(Date.now.timeIntervalSince(started) < 2)
        #expect(result.isError)
        #expect(result.text == "maloche isn’t running. Start it and ask again.")
    }

    @Test func aRunningAppThatAnswersSlowlyGivesAShortError() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mcp-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appending(path: "t.sock").path
        let app = SocketServer(path: path) { _ in
            Thread.sleep(forTimeInterval: 2)
            return Data()
        }
        try app.start()
        defer { app.stop() }
        let forwarder = MCPForwarder(path: path, answerTimeout: 0.3)
        let result = await forwarder.call(ToolRequest(tool: "list_activities", arguments: [:]))
        #expect(result.isError)
        #expect(result.text == "maloche didn’t answer in time. Ask again.")
    }

    @Test func aBatchGetsABatchOfAnswers() async throws {
        let batch =
            "[\(request(1, "ping")),{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"},\(request(2, "tools/list"))]"
        guard case .array(let answers) = try await send(batch) else {
            Issue.record("no batch answer")
            return
        }
        #expect(answers.map { $0["id"] } == [.integer(1), .integer(2)])
        #expect(try await send("[]")?["error"]?["code"] == .integer(-32600))
    }

    @Test func lineSeparatorsInsideStringsStayInOneMessage() async throws {
        let input = Pipe()
        let output = Pipe()
        let session = Task { await server.run(input: input.fileHandleForReading, output: output.fileHandleForWriting) }
        let call = request(1, "tools/call", "{\"name\":\"list_entries\",\"arguments\":{\"from\":\"a\u{2028}b\\r\"}}")
        input.fileHandleForWriting.write(Data((call + "\n").utf8))
        try input.fileHandleForWriting.close()
        await session.value
        try output.fileHandleForWriting.close()
        let lines = String(decoding: try output.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
            .split(separator: "\n")
        #expect(lines.count == 1)
        #expect(try JSONDecoder().decode(JSONValue.self, from: Data(lines[0].utf8))["id"] == .integer(1))
    }

    @Test func theRangeLimitReadsLikeTheCodeCountsIt() async throws {
        let answer = try #require(try await send(request(2, "tools/list")))
        guard case .array(let tools) = answer["result"]?["tools"] else {
            Issue.record("no tools")
            return
        }
        let to = tools[1]["inputSchema"]?["properties"]?["to"]?["description"]?.string ?? ""
        #expect(!to.contains("after from"))
        #expect(to.contains("At most 366 days in all"))
    }

    @Test func aLastMessageWithoutNewlineIsAnswered() async throws {
        let input = Pipe()
        let output = Pipe()
        let session = Task { await server.run(input: input.fileHandleForReading, output: output.fileHandleForWriting) }
        input.fileHandleForWriting.write(Data(request(1, "ping").utf8))
        try input.fileHandleForWriting.close()
        await session.value
        try output.fileHandleForWriting.close()
        let text = String(decoding: try output.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        #expect(text.contains(#""id":1"#))
    }
}
